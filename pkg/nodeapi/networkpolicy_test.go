package nodeapi

import (
	"context"
	"strings"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes/fake"
)

func TestNetworkPolicyCondition(t *testing.T) {
	for _, c := range []struct {
		name    string
		st      policyState
		status  corev1.ConditionStatus
		reason  string
		message string
	}{
		{"enforced", policyState{podNetwork: PodNetworkVXLAN, held: true, judged: true, policies: 2}, corev1.ConditionTrue, "Enforced", "waits for"},
		{"enforcer down", policyState{podNetwork: PodNetworkVXLAN, held: true, policies: 2}, corev1.ConditionFalse, "EnforcerDown", "no new connections"},
		{"not held", policyState{podNetwork: PodNetworkVXLAN, judged: true}, corev1.ConditionFalse, "ConnectionsNotHeld", "may escape"},
		{"nobody", policyState{podNetwork: PodNetworkVXLAN, policies: 2}, corev1.ConditionFalse, "NotEnforced", "2 network policies exist"},
		{"nobody, one policy", policyState{podNetwork: PodNetworkHostGW, policies: 1}, corev1.ConditionFalse, "NotEnforced", "1 network policy exists"},
		{"nobody, no policy", policyState{podNetwork: PodNetworkHostGW}, corev1.ConditionFalse, "NotEnforced", "no network policy exists"},
		{"a package's network", policyState{podNetwork: PodNetworkNone, policies: 2}, corev1.ConditionUnknown, "PodNetworkFromPackage", "2 network policies exist"},
	} {
		got := networkPolicyCondition(c.st)
		if got.Status != c.status || got.Reason != c.reason || !strings.Contains(got.Message, c.message) {
			t.Errorf("%s: %s %s %q", c.name, got.Status, got.Reason, got.Message)
		}
	}
}

func TestQueueRead(t *testing.T) {
	// queue, reader's port, waiting, copy mode, copy range, dropped twice, last id, 1
	table := "  198   4123     0 2   128     0     0       12  1\n   98   4124     0 2   128     0     0       12  1\n"
	if !queueRead(table, "98") {
		t.Error("the queue is not found")
	}
	for _, other := range []string{"", "\n", "  198   98     0 2   128     0     0       98  1\n"} {
		if queueRead(other, "98") {
			t.Errorf("found in %q", other)
		}
	}
}

// The condition is written once, kept while nothing changes, refreshed by the
// heartbeat, and its transition time moves only with its status.
func TestApplyNetworkPolicyCondition(t *testing.T) {
	ctx := context.Background()
	ready := corev1.NodeCondition{Type: corev1.NodeReady, Status: corev1.ConditionTrue}
	client := fake.NewClientset(
		&corev1.Node{ObjectMeta: metav1.ObjectMeta{Name: "n1"}, Status: corev1.NodeStatus{Conditions: []corev1.NodeCondition{ready}}},
		&networkingv1.NetworkPolicy{ObjectMeta: metav1.ObjectMeta{Name: "deny", Namespace: "shop"}})
	writes := func() int {
		n := 0
		for _, a := range client.Actions() {
			if a.GetVerb() == "patch" && a.GetSubresource() == "status" {
				n++
			}
		}
		return n
	}
	condition := func() corev1.NodeCondition {
		n, err := client.CoreV1().Nodes().Get(ctx, "n1", metav1.GetOptions{})
		if err != nil {
			t.Fatal(err)
		}
		if len(n.Status.Conditions) != 2 {
			t.Fatalf("conditions: %+v", n.Status.Conditions)
		}
		for _, c := range n.Status.Conditions {
			if c.Type == NetworkPolicyEnforced {
				return c
			}
		}
		t.Fatal("no condition")
		return corev1.NodeCondition{}
	}
	start := time.Date(2026, 12, 24, 0, 0, 0, 0, time.UTC)
	down := policyState{podNetwork: PodNetworkVXLAN}
	up := policyState{podNetwork: PodNetworkVXLAN, held: true, judged: true}
	for i, step := range []struct {
		after  time.Duration
		st     policyState
		writes int
		since  time.Duration
	}{
		{0, down, 1, 0},
		{10 * time.Second, down, 1, 0},
		{6 * time.Minute, down, 2, 0},
		{7 * time.Minute, up, 3, 7 * time.Minute},
	} {
		if err := applyNetworkPolicyCondition(ctx, client, "n1", step.st, start.Add(step.after)); err != nil {
			t.Fatal(err)
		}
		c := condition()
		if writes() != step.writes || !c.LastTransitionTime.Time.Equal(start.Add(step.since)) {
			t.Errorf("step %d: %d writes, want %d; since %s", i, writes(), step.writes, c.LastTransitionTime)
		}
	}
	if c := condition(); c.Status != corev1.ConditionTrue {
		t.Errorf("condition: %+v", c)
	}
}
