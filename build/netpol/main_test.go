package main

import (
	"context"
	"net"
	"net/netip"
	"testing"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/kube-network-policies/pkg/api"
	"sigs.k8s.io/kube-network-policies/pkg/network"
)

func TestStrangersOfThePodSubnetWait(t *testing.T) {
	bridge := func() (netip.Prefix, bool) { return netip.MustParsePrefix("10.200.0.1/24"), true }
	none := func() (netip.Prefix, bool) { return netip.Prefix{}, false }
	known := &api.PodInfo{Name: "web"}
	for _, c := range []struct {
		name     string
		subnet   func() (netip.Prefix, bool)
		src, dst string
		srcPod   *api.PodInfo
		dstPod   *api.PodInfo
		out, in  api.Verdict
	}{
		{"both known", bridge, "10.200.0.5", "10.200.0.6", known, known, api.VerdictNext, api.VerdictNext},
		{"unknown source", bridge, "10.200.0.5", "1.1.1.1", nil, nil, api.VerdictDeny, api.VerdictNext},
		{"unknown destination", bridge, "192.0.2.1", "10.200.0.6", nil, nil, api.VerdictNext, api.VerdictDeny},
		{"to the node", bridge, "10.200.0.5", "10.200.0.1", known, nil, api.VerdictNext, api.VerdictNext},
		{"another node's tunnel end", bridge, "10.200.1.0", "10.200.0.6", nil, known, api.VerdictNext, api.VerdictNext},
		{"another node's pod", bridge, "10.200.1.7", "10.200.0.6", nil, known, api.VerdictNext, api.VerdictNext},
		{"no bridge yet", none, "10.200.0.5", "1.1.1.1", nil, nil, api.VerdictNext, api.VerdictNext},
	} {
		s := &strangers{subnet: c.subnet}
		// The engine passes IPv4 addresses in their 16-byte form.
		p := &network.Packet{SrcIP: net.ParseIP(c.src), DstIP: net.ParseIP(c.dst)}
		if v, _ := s.EvaluateEgress(context.Background(), p, c.srcPod, c.dstPod); v != c.out {
			t.Errorf("%s: egress %v, want %v", c.name, v, c.out)
		}
		if v, _ := s.EvaluateIngress(context.Background(), p, c.srcPod, c.dstPod); v != c.in {
			t.Errorf("%s: ingress %v, want %v", c.name, v, c.in)
		}
	}
}

// What policies select by must survive slimming, or they stop matching.
func TestSlimPodKeepsWhatPoliciesUse(t *testing.T) {
	now := metav1.Now()
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: "web", Namespace: "shop", UID: "u1", ResourceVersion: "7", Labels: map[string]string{"app": "web"},
			DeletionTimestamp: &now, Annotations: map[string]string{corev1.MirrorPodAnnotationKey: "static", "note": "long"}},
		Spec: corev1.PodSpec{NodeName: "n1", HostNetwork: true, Containers: []corev1.Container{
			{Name: "c", Image: "i", Env: []corev1.EnvVar{{Name: "SECRET", Value: "s"}}, Ports: []corev1.ContainerPort{{Name: "http", ContainerPort: 8080}}},
			{Name: "sidecar", Image: "j"}}},
		Status: corev1.PodStatus{Phase: corev1.PodRunning, PodIP: "10.200.0.5", PodIPs: []corev1.PodIP{{IP: "10.200.0.5"}}},
	}
	got, err := slimPod(pod)
	if err != nil {
		t.Fatal(err)
	}
	p := got.(*corev1.Pod)
	if p.Name != "web" || p.Namespace != "shop" || p.UID != "u1" || p.ResourceVersion != "7" || p.Labels["app"] != "web" || p.DeletionTimestamp == nil {
		t.Errorf("metadata: %+v", p.ObjectMeta)
	}
	if api.PodUID(p) != "static" || len(p.Annotations) != 1 {
		t.Errorf("annotations: %v", p.Annotations)
	}
	if p.Spec.NodeName != "n1" || !p.Spec.HostNetwork || p.Status.Phase != corev1.PodRunning || p.Status.PodIP != "10.200.0.5" || len(p.Status.PodIPs) != 1 {
		t.Errorf("placement: %+v %+v", p.Spec, p.Status)
	}
	if len(p.Spec.Containers) != 1 || p.Spec.Containers[0].Ports[0].Name != "http" || p.Spec.Containers[0].Env != nil {
		t.Errorf("containers: %+v", p.Spec.Containers)
	}
}
