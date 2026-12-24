package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// Both roles of the edge distribution enforce network policies: the ruleset
// is loaded, by a generator, before any service runs, and the enforcer runs.
func TestEdgeEnforcesNetworkPolicies(t *testing.T) {
	p, err := loadProfileFile("../../distros/edge/profile.yaml")
	if err != nil {
		t.Fatal(err)
	}
	for _, role := range []string{roleControlPlane, roleWorker} {
		spec := p.Spec.Roles[role]
		if !slices.Contains(spec.Generators, "network-policy") {
			t.Errorf("%s: nothing holds pod connections until they are judged", role)
		}
		for network, want := range map[string]bool{"vxlan": true, "host-gw": true, "none": false} {
			f := edgeFacts(false)
			f.Net.PodNetwork = network
			services, err := renderServices(spec, f)
			if err != nil {
				t.Fatal(err)
			}
			var args string
			for _, s := range services {
				if s.name == "kuberoot-netpol" {
					args = strings.Join(s.args, " ")
				}
			}
			if (args != "") != want {
				t.Errorf("%s, pod network %s: kuberoot-netpol runs: %t, want %t", role, network, args != "", want)
			}
			if want && !strings.Contains(args, "--node-name=node-1") {
				t.Errorf("%s: %s", role, args)
			}
		}
	}
}

func TestPodHold(t *testing.T) {
	rules := podHold("vxlan", "10.200.0.0/16")
	if strings.Contains(rules, "__") || !strings.Contains(rules, `iifname "cni0" ip saddr != 10.200.0.0/16 drop`) {
		t.Errorf("the pod range is not filled in:\n%s", rules)
	}
	// With bypass the kernel lets packets through when nobody reads the queue.
	if strings.Contains(rules, "bypass") {
		t.Error("the queue fails open")
	}
	for _, hook := range []string{"hook forward", "hook input"} {
		_, chain, ok := strings.Cut(rules, hook)
		if !ok {
			t.Fatalf("no %s", hook)
		}
		chain, _, _ = strings.Cut(chain, "}")
		if !strings.Contains(chain, `iifname "cni0" queue to 98`) {
			t.Errorf("%s: pods' connections are not held", hook)
		}
	}
	if none := podHold("none", "10.200.0.0/16"); strings.Contains(none, "queue") || !strings.Contains(none, "delete table inet kuberoot_netpol") {
		t.Errorf("a package's pod network is held:\n%s", none)
	}
}

// The ruleset as nft reads it, where the test may run nft.
func TestPodHoldParses(t *testing.T) {
	nft, err := exec.LookPath("nft")
	if err != nil {
		t.Skip("no nft")
	}
	if os.Getuid() != 0 {
		t.Skip("nft --check needs root")
	}
	for _, network := range []string{"vxlan", "none"} {
		cmd := exec.Command(nft, "--check", "-f", "-")
		cmd.Stdin = strings.NewReader(podHold(network, "10.200.0.0/16"))
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Errorf("%s: %v: %s", network, err, out)
		}
	}
}

func TestPodHoldIsFedToNft(t *testing.T) {
	dir := t.TempDir()
	got := filepath.Join(dir, "rules")
	bin := filepath.Join(dir, "nft")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\n[ \"$*\" = '-f -' ] || exit 1\ncat >"+got+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	old := nftBinary
	nftBinary = bin
	t.Cleanup(func() { nftBinary = old })
	loadPodHold("vxlan", "10.200.0.0/16")
	raw, err := os.ReadFile(got)
	if err != nil || string(raw) != podHold("vxlan", "10.200.0.0/16") {
		t.Fatalf("nft read %q, %v", raw, err)
	}
}
