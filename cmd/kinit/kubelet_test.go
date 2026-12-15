package main

import (
	"fmt"
	"strings"
	"testing"

	"sigs.k8s.io/yaml"
)

func TestWithDistroKubelet(t *testing.T) {
	base := fmt.Sprintf(kubeletConfig, "/ca.crt", "10.96.0.10", "/srv.crt", "/srv.key")
	if got, err := withDistroKubelet(base, nil); err != nil || got != base {
		t.Fatalf("no fields changed the configuration: %v", err)
	}
	got, err := withDistroKubelet(base, map[string]any{"cpuManagerPolicy": "static", "reservedSystemCPUs": "0-1"})
	if err != nil {
		t.Fatal(err)
	}
	var cfg map[string]any
	if err := yaml.Unmarshal([]byte(got), &cfg); err != nil {
		t.Fatal(err)
	}
	if cfg["cpuManagerPolicy"] != "static" || cfg["reservedSystemCPUs"] != "0-1" || cfg["tlsCertFile"] != "/srv.crt" ||
		cfg["kind"] != "KubeletConfiguration" {
		t.Fatalf("merged configuration: %s", got)
	}
	if _, err := withDistroKubelet(base, map[string]any{"authentication": map[string]any{}}); err == nil ||
		!strings.Contains(err.Error(), "authentication") {
		t.Fatalf("a field the image manages was replaced: %v", err)
	}
}

func TestRTProfileKubelet(t *testing.T) {
	p, err := loadProfileFile("../../distros/rt/profile.yaml")
	if err != nil {
		t.Fatal(err)
	}
	if p.Spec.Kubelet["cpuManagerPolicy"] != "static" {
		t.Fatalf("the rt kubelet hands out CPUs by %v", p.Spec.Kubelet["cpuManagerPolicy"])
	}
	base := fmt.Sprintf(kubeletConfig, "/ca.crt", "10.96.0.10", "/srv.crt", "/srv.key")
	got, err := withDistroKubelet(base, p.Spec.Kubelet)
	if err != nil {
		t.Fatal(err)
	}
	var cfg map[string]any
	if err := yaml.Unmarshal([]byte(got), &cfg); err != nil {
		t.Fatal(err)
	}
	// Pods of every class stay off the node's own CPUs, and Guaranteed pods
	// get whole cores.
	opts, _ := cfg["cpuManagerPolicyOptions"].(map[string]any)
	if opts["strict-cpu-reservation"] != "true" || opts["full-pcpus-only"] != "true" {
		t.Fatalf("CPU manager options of the rt kubelet: %v", opts)
	}
	if cfg["reservedSystemCPUs"] != "0-1" {
		t.Fatalf("the rt kubelet keeps CPUs %v for the node", cfg["reservedSystemCPUs"])
	}
	// The shared pool leaves a CPU given to a Guaranteed pod within a second.
	if cfg["cpuManagerReconcilePeriod"] != "1s" {
		t.Fatalf("the rt kubelet reconciles CPU sets every %v", cfg["cpuManagerReconcilePeriod"])
	}
}

func TestEdgeProfileKubelet(t *testing.T) {
	p, err := loadProfileFile("../../distros/edge/profile.yaml")
	if err != nil {
		t.Fatal(err)
	}
	base := fmt.Sprintf(kubeletConfig, "/ca.crt", "10.96.0.10", "/srv.crt", "/srv.key")
	got, err := withDistroKubelet(base, p.Spec.Kubelet)
	if err != nil {
		t.Fatal(err)
	}
	var cfg map[string]any
	if err := yaml.Unmarshal([]byte(got), &cfg); err != nil {
		t.Fatal(err)
	}
	if cfg["evictionPressureTransitionPeriod"] != "30s" {
		t.Fatalf("disk pressure is held for %v after room is made", cfg["evictionPressureTransitionPeriod"])
	}
	hard, _ := cfg["evictionHard"].(map[string]any)
	if hard["nodefs.available"] != "5%" || hard["memory.available"] != "100Mi" {
		t.Fatalf("edge eviction thresholds: %v", hard)
	}
}
