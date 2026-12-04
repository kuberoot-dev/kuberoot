package upgrade

import (
	"archive/tar"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/kuberoot-dev/kuberoot/pkg/bootdisk"
	"github.com/kuberoot-dev/kuberoot/pkg/installer"
	"github.com/kuberoot-dev/kuberoot/pkg/release"
)

const downloadDir = "/var/lib/kuberoot/upgrade"

// ReleaseKeys holds the public keys release bundles must be signed with,
// built into the image.
const ReleaseKeys = "/usr/share/kuberoot/release.pub"

// Fetch downloads a release bundle (a tar of vmlinuz.efi, initrd.cpio,
// rootfs.squashfs, VERSION and, for some kernels, kernel.args) and its signature, url + ".sig". Nothing is
// unpacked before the signature checks out against the image's release keys.
//
// A site may be online only for short windows. When the link drops, Fetch
// waits and asks for the rest of the bundle instead of starting over, and the
// part already received stays on the state partition across reboots, so a
// later Upgrade for the same URL continues it too. Only an answer that cannot
// change by waiting, such as 404, ends it; retrying, if not nil, hears about
// every other failure before the next attempt.
func Fetch(ctx context.Context, url, sum string, report func(done, total int64), retrying func(err error, done int64, wait time.Duration)) (bootdisk.Artifacts, error) {
	a := bootdisk.Artifacts{Dir: downloadDir, Arch: archName(), ConsoleArg: installer.CurrentBootArgs()}
	bundle := filepath.Join(downloadDir, "bundle.tar")
	if err := clearExcept(downloadDir, filepath.Base(partPath(bundle)), filepath.Base(partMeta(bundle))); err != nil {
		return a, err
	}
	trusted, err := os.ReadFile(ReleaseKeys)
	if err != nil {
		return a, fmt.Errorf("release keys: %w", err)
	}
	if err := downloadRetrying(ctx, url, bundle, report, retrying); err != nil {
		return a, err
	}
	// A bundle that fails the checks below is not worth resuming.
	defer os.Remove(bundle)
	var signature string
	if err := retry(ctx, func() error {
		signature, err = fetchText(ctx, url+".sig")
		return err
	}, func(err error, wait time.Duration) {
		if retrying != nil {
			retrying(fmt.Errorf("bundle signature: %w", err), -1, wait)
		}
	}); err != nil {
		return a, fmt.Errorf("bundle signature: %w", err)
	}
	digest, err := release.FileSum(bundle)
	if err != nil {
		return a, err
	}
	if err := release.Verify(digest, signature, trusted); err != nil {
		return a, fmt.Errorf("bundle signature: %w", err)
	}
	if sum != "" && !strings.EqualFold(hex.EncodeToString(digest), sum) {
		return a, fmt.Errorf("bundle checksum mismatch")
	}
	if err := unpack(bundle); err != nil {
		return a, err
	}
	version, _ := os.ReadFile(filepath.Join(downloadDir, "VERSION"))
	a.Version = strings.TrimSpace(string(version))
	return a, nil
}

// clearExcept empties dir, creating it if needed, but keeps the named files.
func clearExcept(dir string, keep ...string) error {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if !slices.Contains(keep, e.Name()) {
			if err := os.RemoveAll(filepath.Join(dir, e.Name())); err != nil {
				return err
			}
		}
	}
	return nil
}

// client gives up on a server that does not answer; a body that stops
// arriving is cut off by the idle timer in Download instead of a total
// timeout, so a slow but steady link can take as long as it needs.
var client = &http.Client{Transport: &http.Transport{
	ResponseHeaderTimeout: time.Minute, IdleConnTimeout: time.Minute, TLSHandshakeTimeout: time.Minute,
}}

// idleTimeout is how long a download may receive nothing before the
// connection is treated as lost.
var idleTimeout = time.Minute

// Backoff between attempts, from first to longest.
var retryFirst, retryLongest = 5 * time.Second, time.Minute

// StatusError is a response that waiting will not change.
type StatusError struct {
	URL    string
	Status string
	Code   int
}

func (e *StatusError) Error() string { return fmt.Sprintf("download %s: %s", e.URL, e.Status) }

// permanent reports whether err cannot go away by waiting: a client error
// other than a timeout or rate limit.
func permanent(err error) bool {
	var se *StatusError
	if errors.As(err, &se) {
		return se.Code >= 400 && se.Code < 500 && se.Code != http.StatusRequestTimeout && se.Code != http.StatusTooManyRequests
	}
	return false
}

// retry runs fn until it succeeds, fails permanently or ctx ends, waiting a
// little longer after each failure.
func retry(ctx context.Context, fn func() error, waiting func(err error, wait time.Duration)) error {
	wait := retryFirst
	for {
		err := fn()
		if err == nil || permanent(err) {
			return err
		}
		if ctx.Err() != nil {
			return err
		}
		if waiting != nil {
			waiting(err, wait)
		}
		select {
		case <-ctx.Done():
			return err
		case <-time.After(wait):
		}
		wait = min(2*wait, retryLongest)
	}
}

func downloadRetrying(ctx context.Context, url, path string, report func(done, total int64), retrying func(err error, done int64, wait time.Duration)) error {
	return retry(ctx, func() error { return Download(ctx, url, path, report) }, func(err error, wait time.Duration) {
		if retrying != nil {
			retrying(err, partSize(path), wait)
		}
	})
}

// partPath holds the bytes received so far; partMeta says where they came
// from, so that only the same file is continued.
func partPath(path string) string { return path + ".part" }
func partMeta(path string) string { return path + ".part.json" }

type partInfo struct {
	URL string `json:"url"`
	// Validator is the ETag, or failing that Last-Modified, of the response
	// the part came from; If-Range makes the server send the whole file again
	// if it has changed since.
	Validator string `json:"validator,omitempty"`
}

func partSize(path string) int64 {
	st, err := os.Stat(partPath(path))
	if err != nil {
		return 0
	}
	return st.Size()
}

// Download fetches url into path, reporting progress. It continues a part
// left by an earlier attempt at the same url with a range request, and
// leaves what it received for the next attempt when the transfer breaks.
func Download(ctx context.Context, url, path string, report func(done, total int64)) error {
	part, meta := partPath(path), partMeta(path)
	var info partInfo
	if raw, err := os.ReadFile(meta); err != nil || json.Unmarshal(raw, &info) != nil || info.URL != url {
		// A part of some other file, or of unknown origin, is not continued.
		info = partInfo{URL: url}
		_ = os.Remove(part)
	}
	offset := partSize(path)

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	if offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", offset))
		if info.Validator != "" {
			req.Header.Set("If-Range", info.Validator)
		}
	}
	idle := time.AfterFunc(idleTimeout, cancel)
	defer idle.Stop()
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	flags := os.O_WRONLY | os.O_CREATE
	var total int64 = -1
	switch {
	case resp.StatusCode == http.StatusPartialContent && offset > 0:
		start, size, ok := contentRange(resp.Header.Get("Content-Range"))
		if !ok || start != offset {
			// Not the rest of what we have: start over on the next attempt.
			_ = os.Remove(part)
			return fmt.Errorf("download %s: the server sent bytes from %d, not %d", url, start, offset)
		}
		flags |= os.O_APPEND
		total = size
	case resp.StatusCode == http.StatusRequestedRangeNotSatisfiable && offset > 0:
		if _, size, ok := contentRange(resp.Header.Get("Content-Range")); ok && size == offset {
			return finishPart(part, meta, path) // everything had arrived already
		}
		_ = os.Remove(part)
		return fmt.Errorf("download %s: the part kept from before no longer fits the file", url)
	case resp.StatusCode == http.StatusOK:
		flags |= os.O_TRUNC
		offset = 0
		if resp.ContentLength >= 0 {
			total = resp.ContentLength
		}
	default:
		return &StatusError{URL: url, Status: resp.Status, Code: resp.StatusCode}
	}
	if v := resp.Header.Get("ETag"); v != "" && !strings.HasPrefix(v, "W/") {
		info.Validator = v
	} else if v := resp.Header.Get("Last-Modified"); v != "" {
		info.Validator = v
	} else if resp.StatusCode == http.StatusOK {
		info.Validator = ""
	}
	raw, _ := json.Marshal(info)
	if err := os.WriteFile(meta, raw, 0o600); err != nil {
		return err
	}
	f, err := os.OpenFile(part, flags, 0o600)
	if err != nil {
		return err
	}
	body := &countingReader{r: resp.Body, done: offset, total: total, report: report, onRead: func() { idle.Reset(idleTimeout) }}
	_, copyErr := io.Copy(f, body)
	// Keep what arrived for the next attempt, even if the copy broke off.
	syncErr := f.Sync()
	closeErr := f.Close()
	if copyErr != nil {
		if ctx.Err() != nil && errors.Is(copyErr, context.Canceled) {
			return fmt.Errorf("download %s: nothing received for %s", url, idleTimeout)
		}
		return copyErr
	}
	if syncErr != nil {
		return syncErr
	}
	if closeErr != nil {
		return closeErr
	}
	if total >= 0 && body.done != total {
		return fmt.Errorf("download %s: got %d of %d bytes", url, body.done, total)
	}
	return finishPart(part, meta, path)
}

func finishPart(part, meta, path string) error {
	if err := os.Rename(part, path); err != nil {
		return err
	}
	_ = os.Remove(meta)
	return nil
}

// contentRange parses "bytes first-last/size" or "bytes */size".
func contentRange(v string) (start, size int64, ok bool) {
	rest, found := strings.CutPrefix(v, "bytes ")
	if !found {
		return 0, 0, false
	}
	span, sizeText, found := strings.Cut(rest, "/")
	if !found {
		return 0, 0, false
	}
	size, err := strconv.ParseInt(sizeText, 10, 64)
	if err != nil {
		return 0, 0, false
	}
	if span == "*" {
		return 0, size, true
	}
	first, _, found := strings.Cut(span, "-")
	if !found {
		return 0, 0, false
	}
	start, err = strconv.ParseInt(first, 10, 64)
	return start, size, err == nil
}

func fetchText(ctx context.Context, url string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return "", err
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", &StatusError{URL: url, Status: resp.Status, Code: resp.StatusCode}
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4096))
	return string(raw), err
}

// unpack extracts the bundle's known files, by base name only.
func unpack(bundle string) error {
	f, err := os.Open(bundle)
	if err != nil {
		return err
	}
	defer f.Close()
	tr := tar.NewReader(f)
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return fmt.Errorf("read bundle: %w", err)
		}
		name := filepath.Base(h.Name)
		switch name {
		case "vmlinuz.efi", "initrd.cpio", "rootfs.squashfs", "VERSION", bootdisk.KernelArgsFile:
		default:
			continue
		}
		out, err := os.Create(filepath.Join(downloadDir, name))
		if err != nil {
			return err
		}
		_, err = io.Copy(out, tr)
		out.Close()
		if err != nil {
			return err
		}
	}
	for _, f := range []string{"vmlinuz.efi", "initrd.cpio", "rootfs.squashfs", "VERSION"} {
		if _, err := os.Stat(filepath.Join(downloadDir, f)); err != nil {
			return fmt.Errorf("bundle has no %s", f)
		}
	}
	return nil
}

type countingReader struct {
	r      io.Reader
	done   int64
	total  int64
	report func(done, total int64)
	onRead func()
}

func (c *countingReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	if n > 0 && c.onRead != nil {
		c.onRead()
	}
	c.done += int64(n)
	if c.report != nil {
		c.report(c.done, c.total)
	}
	return n, err
}
