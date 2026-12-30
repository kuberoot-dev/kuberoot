package provision

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"math/rand/v2"
	"net"
	"sync"
	"sync/atomic"
	"time"
)

// Relay passes connections on to the machines that are ready. kubectl can't
// forward a port to a Service without a selector, and the machines' pods have
// given their address away, so somebody without a load balancer reaches the
// cluster through a port of the provisioner's pod.
type Relay struct{ addresses atomic.Pointer[[]string] }

func (r *Relay) set(addresses []string) { r.addresses.Store(&addresses) }

// Serve accepts connections until ctx ends.
func (r *Relay) Serve(ctx context.Context, l net.Listener, port int32) error {
	defer context.AfterFunc(ctx, func() { _ = l.Close() })()
	for {
		c, err := l.Accept()
		if ctx.Err() != nil {
			return nil
		}
		if err != nil {
			return err
		}
		go func() {
			if err := r.pass(ctx, c, port); err != nil {
				log.Printf("relay: port %d: %v", port, err)
			}
		}()
	}
}

func (r *Relay) pass(ctx context.Context, client net.Conn, port int32) error {
	defer func() { _ = client.Close() }()
	machine, err := r.dial(ctx, port)
	if err != nil {
		return err
	}
	defer func() { _ = machine.Close() }()
	defer context.AfterFunc(ctx, func() { _ = client.Close(); _ = machine.Close() })()
	var wg sync.WaitGroup
	for _, way := range [][2]net.Conn{{client, machine}, {machine, client}} {
		wg.Go(func() {
			// How a connection ends concerns its two sides, not the relay.
			_, _ = io.Copy(way[1], way[0])
			if half, ok := way[1].(interface{ CloseWrite() error }); ok {
				_ = half.CloseWrite()
			}
		})
	}
	wg.Wait()
	return nil
}

// dial tries the ready machines in a random order.
func (r *Relay) dial(ctx context.Context, port int32) (net.Conn, error) {
	var addresses []string
	if p := r.addresses.Load(); p != nil {
		addresses = *p
	}
	err := errors.New("no machine is ready")
	for _, i := range rand.Perm(len(addresses)) {
		var c net.Conn
		d := net.Dialer{Timeout: 3 * time.Second}
		if c, err = d.DialContext(ctx, "tcp", net.JoinHostPort(addresses[i], fmt.Sprint(port))); err == nil {
			return c, nil
		}
	}
	return nil, err
}
