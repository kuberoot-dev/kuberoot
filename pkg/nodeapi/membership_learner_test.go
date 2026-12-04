package nodeapi

import (
	"context"
	"errors"
	"testing"
	"time"

	"go.etcd.io/etcd/api/v3/v3rpc/rpctypes"
	clientv3 "go.etcd.io/etcd/client/v3"
)

type unhealthyFor struct{ left int }

func (u *unhealthyFor) MemberAddAsLearner(context.Context, []string) (*clientv3.MemberAddResponse, error) {
	if u.left > 0 {
		u.left--
		return nil, rpctypes.ErrUnhealthy
	}
	return &clientv3.MemberAddResponse{}, nil
}

func TestAddLearnerWaitsForAHealthyStore(t *testing.T) {
	store := &unhealthyFor{left: 2}
	if _, err := addLearner(context.Background(), store, "https://10.0.0.3:2380"); err != nil {
		t.Fatal(err)
	}
	if store.left != 0 {
		t.Fatalf("gave up with %d refusals left", store.left)
	}
}

func TestAddLearnerStopsAtTheDeadline(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancel()
	_, err := addLearner(ctx, &unhealthyFor{left: 1 << 30}, "https://10.0.0.3:2380")
	if !errors.Is(err, rpctypes.ErrUnhealthy) {
		t.Fatalf("an unhealthy store ended with %v", err)
	}
}
