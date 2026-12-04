package upgrade

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"testing"
	"time"
)

func payload(n int) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte(i * 7)
	}
	return b
}

// server serves content with an ETag and honours Range and If-Range. The
// first cutAfter bytes of the first response are sent, then the connection
// is dropped, as when a site's link goes down mid-transfer.
type server struct {
	mu       sync.Mutex
	content  []byte
	etag     string
	cutAfter int
	ranges   []string
	calls    int
}

func (s *server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	s.calls++
	call, content, etag, cut := s.calls, s.content, s.etag, s.cutAfter
	s.ranges = append(s.ranges, r.Header.Get("Range"))
	s.mu.Unlock()
	w.Header().Set("ETag", etag)
	if call == 1 && cut > 0 {
		w.Header().Set("Content-Length", strconv.Itoa(len(content)))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(content[:cut])
		w.(http.Flusher).Flush()
		conn, _, err := w.(http.Hijacker).Hijack()
		if err == nil {
			_ = conn.Close()
		}
		return
	}
	http.ServeContent(w, r, "bundle.tar", time.Time{}, bytes.NewReader(content))
}

func TestDownloadResumesAfterDroppedLink(t *testing.T) {
	content := payload(1 << 20)
	s := &server{content: content, etag: `"v1"`, cutAfter: 300_000}
	ts := httptest.NewServer(s)
	defer ts.Close()
	path := filepath.Join(t.TempDir(), "bundle.tar")

	if err := Download(context.Background(), ts.URL+"/b", path, nil); err == nil {
		t.Fatal("the first attempt should break with the link")
	}
	kept := partSize(path)
	if kept == 0 {
		t.Fatal("nothing kept from the broken attempt")
	}
	var lastDone, lastTotal int64
	if err := Download(context.Background(), ts.URL+"/b", path, func(done, total int64) { lastDone, lastTotal = done, total }); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(path)
	if !bytes.Equal(got, content) {
		t.Fatalf("resumed file differs: %d bytes", len(got))
	}
	if want := "bytes=" + strconv.FormatInt(kept, 10) + "-"; s.ranges[1] != want {
		t.Fatalf("second request Range = %q, want %q", s.ranges[1], want)
	}
	if lastDone != int64(len(content)) || lastTotal != int64(len(content)) {
		t.Fatalf("progress ended at %d of %d", lastDone, lastTotal)
	}
	if _, err := os.Stat(partPath(path)); !os.IsNotExist(err) {
		t.Fatal("part left behind after success")
	}
}

func TestDownloadStartsOverWhenFileChanged(t *testing.T) {
	s := &server{content: payload(200_000), etag: `"v1"`, cutAfter: 50_000}
	ts := httptest.NewServer(s)
	defer ts.Close()
	path := filepath.Join(t.TempDir(), "bundle.tar")
	_ = Download(context.Background(), ts.URL+"/b", path, nil)

	s.mu.Lock()
	s.content, s.etag = bytes.Repeat([]byte("n"), 120_000), `"v2"`
	s.mu.Unlock()
	if err := Download(context.Background(), ts.URL+"/b", path, nil); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(path)
	if !bytes.Equal(got, bytes.Repeat([]byte("n"), 120_000)) {
		t.Fatal("If-Range did not make the server send the new file whole")
	}
}

func TestDownloadDiscardsPartOfAnotherURL(t *testing.T) {
	s := &server{content: payload(100_000), etag: `"v1"`, cutAfter: 40_000}
	ts := httptest.NewServer(s)
	defer ts.Close()
	path := filepath.Join(t.TempDir(), "bundle.tar")
	_ = Download(context.Background(), ts.URL+"/old", path, nil)
	if err := Download(context.Background(), ts.URL+"/new", path, nil); err != nil {
		t.Fatal(err)
	}
	if s.ranges[1] != "" {
		t.Fatalf("a part of /old was continued from /new: Range %q", s.ranges[1])
	}
	got, _ := os.ReadFile(path)
	if !bytes.Equal(got, payload(100_000)) {
		t.Fatal("wrong content")
	}
}

func TestDownloadGivesUpOnSilentLink(t *testing.T) {
	old := idleTimeout
	idleTimeout = 200 * time.Millisecond
	defer func() { idleTimeout = old }()
	release := make(chan struct{})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "1000")
		_, _ = w.Write(make([]byte, 100))
		w.(http.Flusher).Flush()
		select { // the link goes quiet: no bytes, no close
		case <-release:
		case <-r.Context().Done():
		}
	}))
	defer ts.Close()
	defer close(release)
	path := filepath.Join(t.TempDir(), "bundle.tar")
	start := time.Now()
	err := Download(context.Background(), ts.URL, path, nil)
	if err == nil || time.Since(start) > 5*time.Second {
		t.Fatalf("silent link: err %v after %s", err, time.Since(start))
	}
	if partSize(path) != 100 {
		t.Fatalf("kept %d bytes, want the 100 received", partSize(path))
	}
}

func TestRetryStopsOnPermanentAnswer(t *testing.T) {
	ts := httptest.NewServer(http.NotFoundHandler())
	defer ts.Close()
	calls := 0
	err := downloadRetrying(context.Background(), ts.URL, filepath.Join(t.TempDir(), "b"), nil, func(error, int64, time.Duration) { calls++ })
	var se *StatusError
	if !errors.As(err, &se) || se.Code != http.StatusNotFound || calls != 0 {
		t.Fatalf("404: err %v after %d retries", err, calls)
	}
}

func TestRetryWaitsOutLinkLoss(t *testing.T) {
	oldFirst, oldLongest := retryFirst, retryLongest
	retryFirst, retryLongest = 10*time.Millisecond, 20*time.Millisecond
	defer func() { retryFirst, retryLongest = oldFirst, oldLongest }()
	content := payload(500_000)
	var mu sync.Mutex
	up := 0
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		up++
		n := up
		mu.Unlock()
		if n <= 2 { // the link is down: the connection drops before any answer
			conn, _, _ := w.(http.Hijacker).Hijack()
			_ = conn.Close()
			return
		}
		w.Header().Set("ETag", `"v1"`)
		http.ServeContent(w, r, "b", time.Time{}, bytes.NewReader(content))
	}))
	defer ts.Close()
	path := filepath.Join(t.TempDir(), "b")
	var waits int
	if err := downloadRetrying(context.Background(), ts.URL, path, nil, func(error, int64, time.Duration) { waits++ }); err != nil {
		t.Fatal(err)
	}
	if waits != 2 {
		t.Fatalf("waited %d times, want 2", waits)
	}
	got, _ := os.ReadFile(path)
	if !bytes.Equal(got, content) {
		t.Fatal("wrong content")
	}
}

func TestContentRange(t *testing.T) {
	for _, c := range []struct {
		in          string
		start, size int64
		ok          bool
	}{
		{"bytes 100-199/1000", 100, 1000, true},
		{"bytes */1000", 0, 1000, true},
		{"items 1-2/3", 0, 0, false},
		{"bytes 1-2", 0, 0, false},
	} {
		start, size, ok := contentRange(c.in)
		if start != c.start || size != c.size || ok != c.ok {
			t.Errorf("%q: %d %d %v", c.in, start, size, ok)
		}
	}
}

func TestClearExceptKeepsPart(t *testing.T) {
	dir := t.TempDir()
	for _, n := range []string{"bundle.tar.part", "bundle.tar.part.json", "rootfs.squashfs", "VERSION"} {
		_ = os.WriteFile(filepath.Join(dir, n), []byte("x"), 0o600)
	}
	if err := clearExcept(dir, "bundle.tar.part", "bundle.tar.part.json"); err != nil {
		t.Fatal(err)
	}
	entries, _ := os.ReadDir(dir)
	if len(entries) != 2 {
		t.Fatalf("left %d entries", len(entries))
	}
}
