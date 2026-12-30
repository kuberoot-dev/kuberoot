package provision

import (
	"context"
	"io"
	"net"
	"testing"
	"time"
)

// machine answers everything it is sent in one piece, then hangs up.
func machine(t *testing.T) int32 {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			b, _ := io.ReadAll(c)
			_, _ = c.Write(append([]byte("machine: "), b...))
			_ = c.Close()
		}
	}()
	return int32(l.Addr().(*net.TCPAddr).Port)
}

func TestRelay(t *testing.T) {
	ctx, stop := context.WithCancel(context.Background())
	port := machine(t)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	r, done := &Relay{}, make(chan error, 1)
	go func() { done <- r.Serve(ctx, l, port) }()

	ask := func() string {
		c, err := net.Dial("tcp", l.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		_ = c.SetDeadline(time.Now().Add(20 * time.Second))
		_, _ = c.Write([]byte("hello"))
		_ = c.(*net.TCPConn).CloseWrite()
		b, _ := io.ReadAll(c)
		return string(b)
	}
	if got := ask(); got != "" {
		t.Errorf("without a machine the answer was %q", got)
	}
	// Nothing listens at the second address: the first one answers for it.
	r.set([]string{"127.0.0.1", "127.0.0.2"})
	for range 8 {
		if got := ask(); got != "machine: hello" {
			t.Errorf("the machine's answer was %q", got)
		}
	}
	stop()
	if err := <-done; err != nil {
		t.Error(err)
	}
}
