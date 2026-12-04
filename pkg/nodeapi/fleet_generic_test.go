package nodeapi

import (
	"context"
	"testing"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

// On a generic control plane the Node resource does not exist: the fleet has
// no other members, and asking again on every request only filled the log.
func TestFleetMembersWithoutNodeResource(t *testing.T) {
	client := fake.NewClientset()
	lists := 0
	client.PrependReactor("list", "nodes", func(k8stesting.Action) (bool, runtime.Object, error) {
		lists++
		return true, nil, apierrors.NewNotFound(schema.GroupResource{Resource: "nodes"}, "")
	})
	f := &fleet{self: "r1", cluster: client}
	for range 3 {
		if m := f.members(context.Background()); len(m) != 0 {
			t.Fatalf("members %v, want none", m)
		}
	}
	if lists != 1 {
		t.Errorf("%d lists of nodes, want 1 within the cache's ten seconds", lists)
	}
}
