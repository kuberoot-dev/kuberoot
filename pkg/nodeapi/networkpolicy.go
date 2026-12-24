package nodeapi

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes"
	"k8s.io/klog/v2"
)

// NetworkPolicyEnforced is the condition of a Node that says whether network
// policies take effect for its pods. The API server accepts a policy whether
// or not anything enforces it, so the node says it.
const NetworkPolicyEnforced corev1.NodeConditionType = "NetworkPolicyEnforced"

const (
	// netpolQueue is the nfqueue kuberoot-netpol reads (cmd/kinit/networkpolicy.go).
	netpolQueue = "98"
	netpolTable = "kuberoot_netpol"
	// nfqueues lists the kernel's queues that a program reads.
	nfqueues = "/proc/net/netfilter/nfnetlink_queue"
	// conditionHeartbeat is how often an unchanged condition is written, as
	// the kubelet does with its own.
	conditionHeartbeat = 5 * time.Minute
)

// policyState is what the node finds when it looks for an enforcer.
type policyState struct {
	podNetwork string
	// held: the ruleset that keeps new pod connections waiting is loaded.
	held bool
	// judged: a program reads the queue they wait in.
	judged   bool
	policies int
}

// syncNetworkPolicyCondition keeps the Node's NetworkPolicyEnforced condition
// true to what the kernel shows, not to whether a service is said to run.
func syncNetworkPolicyCondition(ctx context.Context, kubeconfig, self, podNetwork string) {
	var client kubernetes.Interface
	for ctx.Err() == nil {
		if client == nil {
			client = clientFrom(kubeconfig)
		}
		if client != nil {
			if err := applyNetworkPolicyCondition(ctx, client, self, readPolicyState(ctx, podNetwork), time.Now()); err != nil {
				klog.Errorf("condition %s: %v", NetworkPolicyEnforced, err)
			}
		}
		select {
		case <-ctx.Done():
		case <-time.After(10 * time.Second):
		}
	}
}

func readPolicyState(ctx context.Context, podNetwork string) policyState {
	st := policyState{podNetwork: podNetwork}
	if podNetwork == PodNetworkNone {
		return st
	}
	raw, _ := os.ReadFile(nfqueues)
	st.judged = queueRead(string(raw), netpolQueue)
	st.held = exec.CommandContext(ctx, "/usr/sbin/nft", "list", "table", "inet", netpolTable).Run() == nil
	return st
}

// queueRead: the kernel's table of queues, one line each starting with the
// queue's number, has this one. A queue is there while a program reads it.
func queueRead(table, queue string) bool {
	for _, line := range strings.Split(table, "\n") {
		if f := strings.Fields(line); len(f) > 0 && f[0] == queue {
			return true
		}
	}
	return false
}

func applyNetworkPolicyCondition(ctx context.Context, client kubernetes.Interface, self string, st policyState, now time.Time) error {
	n, err := client.CoreV1().Nodes().Get(ctx, self, metav1.GetOptions{})
	if err != nil {
		return err // not registered yet, most likely
	}
	// From the API server's cache: a count for a message.
	policies, err := client.NetworkingV1().NetworkPolicies("").List(ctx, metav1.ListOptions{ResourceVersion: "0"})
	if err != nil {
		return err
	}
	st.policies = len(policies.Items)
	patch := conditionPatch(n.Status.Conditions, networkPolicyCondition(st), now)
	if patch == nil {
		return nil
	}
	_, err = client.CoreV1().Nodes().Patch(ctx, self, types.StrategicMergePatchType, patch, metav1.PatchOptions{}, "status")
	return err
}

// networkPolicyCondition says, in words an operator can act on, whether
// policies take effect on this node.
func networkPolicyCondition(st policyState) corev1.NodeCondition {
	c := corev1.NodeCondition{Type: NetworkPolicyEnforced, Status: corev1.ConditionFalse}
	existing := "no network policy exists"
	switch {
	case st.policies == 1:
		existing = "1 network policy exists"
	case st.policies > 1:
		existing = fmt.Sprintf("%d network policies exist", st.policies)
	}
	switch {
	case st.podNetwork == PodNetworkNone:
		c.Status, c.Reason = corev1.ConditionUnknown, "PodNetworkFromPackage"
		c.Message = "the pod network comes from a CNI package (kuberoot.pod-network=none), and whether network policies are enforced is up to it; " + existing
	case st.held && st.judged:
		c.Status, c.Reason = corev1.ConditionTrue, "Enforced"
		c.Message = "every new connection of this node's pods waits for kuberoot-netpol's verdict"
	case st.held:
		c.Reason = "EnforcerDown"
		c.Message = "kuberoot-netpol does not answer: this node's pods open no new connections until it does; see nodeservices/kuberoot-netpol"
	case st.judged:
		c.Reason = "ConnectionsNotHeld"
		c.Message = "kuberoot-netpol runs, but the ruleset that holds connections for its verdict is missing: a new pod's first connections may escape policies"
	default:
		c.Reason = "NotEnforced"
		c.Message = "nothing on this node enforces network policies, pod traffic passes whatever they say; " + existing
	}
	return c
}

// conditionPatch brings the condition into a Node's status, or is nil when it
// is there already, written within the heartbeat.
func conditionPatch(current []corev1.NodeCondition, want corev1.NodeCondition, now time.Time) []byte {
	want.LastHeartbeatTime, want.LastTransitionTime = metav1.NewTime(now), metav1.NewTime(now)
	for _, c := range current {
		if c.Type != want.Type {
			continue
		}
		if c.Status == want.Status {
			want.LastTransitionTime = c.LastTransitionTime
			if c.Reason == want.Reason && c.Message == want.Message && now.Sub(c.LastHeartbeatTime.Time) < conditionHeartbeat {
				return nil
			}
		}
	}
	raw, _ := json.Marshal(map[string]any{"status": map[string]any{"conditions": []corev1.NodeCondition{want}}})
	return raw
}
