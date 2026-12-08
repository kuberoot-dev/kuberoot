package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"sigs.k8s.io/yaml"
)

// The rt kubelet is strict, so the node keeps one CPU in its shared pool
// with a static pod that requests part of one.
func TestSharedCPUKeeper(t *testing.T) {
	p, err := loadProfileFile("../../distros/rt/profile.yaml")
	if err != nil {
		t.Fatal(err)
	}
	extra, dir, manifest := sharedCPUKeeper(p.Spec.Kubelet, "")
	if extra["staticPodPath"] != staticPodDir || dir != staticPodDir || manifest == "" {
		t.Fatalf("the rt kubelet has no keeper: %v %q", extra, dir)
	}
	var pod struct {
		Metadata struct{ Namespace string }
		Spec     struct {
			PriorityClassName string `json:"priorityClassName"`
			HostNetwork       bool   `json:"hostNetwork"`
			Containers        []struct {
				Image     string
				Resources struct {
					Requests map[string]string
					Limits   map[string]string
				}
			}
		}
	}
	if err := yaml.Unmarshal([]byte(manifest), &pod); err != nil {
		t.Fatal(err)
	}
	c := pod.Spec.Containers[0]
	// A request below a whole CPU and no limit: Burstable, counted by the
	// scheduler, never given a CPU of its own.
	if c.Resources.Requests["cpu"] != "1m" || c.Resources.Limits != nil || c.Image != containerdSandboxImage {
		t.Fatalf("keeper container %+v", c)
	}
	if pod.Metadata.Namespace != "kube-system" || pod.Spec.PriorityClassName != "system-node-critical" || !pod.Spec.HostNetwork {
		t.Fatalf("keeper pod %+v", pod)
	}
	// The image the root filesystem carries for pod sandboxes, when it has one.
	if _, _, m := sharedCPUKeeper(p.Spec.Kubelet, "localhost/kuberoot/pause:1"); !strings.Contains(m, "image: localhost/kuberoot/pause:1") {
		t.Fatalf("keeper image:\n%s", m)
	}
	base := fmt.Sprintf(kubeletConfig, "/ca.crt", "10.96.0.10", "/srv.crt", "/srv.key")
	merged := map[string]any{}
	for k, v := range p.Spec.Kubelet {
		merged[k] = v
	}
	for k, v := range extra {
		merged[k] = v
	}
	got, err := withDistroKubelet(base, merged)
	if err != nil {
		t.Fatal(err)
	}
	var cfg map[string]any
	if err := yaml.Unmarshal([]byte(got), &cfg); err != nil {
		t.Fatal(err)
	}
	if cfg["staticPodPath"] != staticPodDir {
		t.Fatalf("the kubelet does not read the keeper: %v", cfg["staticPodPath"])
	}

	// Without a strict CPU manager there is no keeper, and one written
	// before goes.
	if extra, _, m := sharedCPUKeeper(map[string]any{"cpuManagerPolicy": "static"}, ""); extra != nil || m != "" {
		t.Fatal("a keeper without strict-cpu-reservation")
	}
	tmp := t.TempDir()
	if err := writeSharedCPUKeeper(tmp, manifest); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(tmp, sharedCPUPodFile)); err != nil {
		t.Fatal(err)
	}
	if err := writeSharedCPUKeeper(tmp, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(tmp, sharedCPUPodFile)); !os.IsNotExist(err) {
		t.Fatalf("the keeper stayed: %v", err)
	}
}
