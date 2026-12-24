package main

import (
	"bytes"
	"fmt"
	"log"
	"os/exec"
	"strings"
)

// podHoldRules hold the first packet of every connection from or to a pod in
// nfqueue 98 until kuberoot-netpol gives its verdict. kinit loads them before
// any service starts, so they are there before the first pod after a boot,
// and nothing takes them away while the node runs. Without the queue's
// "bypass" flag the kernel drops what nobody reads: a node whose
// kuberoot-netpol is down opens no new pod connections, instead of opening
// all of them. Traffic the node itself sends to its pods, the kubelet's
// probes among it, does not pass here.
//
// Pods have IPv4 addresses only, but their interfaces also get link-local
// IPv6 ones, over which pods of a node and the node itself reach each other
// on the bridge. No policy can name those, so that traffic is dropped. So is
// what a pod sends from an address outside the pod range, or from the node's
// own: it would be judged as nobody's, or as the node's.
const podHoldRules = `table inet kuberoot_netpol
delete table inet kuberoot_netpol
table inet kuberoot_netpol {
	chain forward {
		type filter hook forward priority filter; policy accept;
		ct state established,related accept
		iifname "cni0" meta nfproto ipv6 drop
		oifname "cni0" meta nfproto ipv6 drop
		iifname "cni0" ip saddr != __PODS__ drop
		iifname "cni0" fib saddr type local drop
		iifname "cni0" queue to 98
		oifname "cni0" queue to 98
	}
	chain input {
		type filter hook input priority filter; policy accept;
		ct state established,related accept
		iifname "cni0" meta nfproto ipv6 drop
		iifname "cni0" ip saddr != __PODS__ drop
		iifname "cni0" fib saddr type local drop
		iifname "cni0" queue to 98
	}
}
`

// noPodHoldRules remove them, when the node joins a cluster whose pod network
// comes from a package.
const noPodHoldRules = `table inet kuberoot_netpol
delete table inet kuberoot_netpol
`

// podHold is the ruleset for a pod network mode and pod range.
func podHold(podNetwork, pods string) string {
	if podNetwork == "none" {
		return noPodHoldRules
	}
	return strings.ReplaceAll(podHoldRules, "__PODS__", pods)
}

// loadPodHold loads the ruleset. When the kernel refuses it the node still
// starts: kuberoot-netpol enforces policies with rules of its own, and the
// Node's NetworkPolicyEnforced condition says that nothing holds connections
// it has not judged. A node that would not start could not be repaired.
func loadPodHold(podNetwork, pods string) {
	if err := runNft(podHold(podNetwork, pods)); err != nil {
		log.Printf("network policies: pod connections are not held for a verdict: %v", err)
	}
}

func runNft(rules string) error {
	cmd := exec.Command(nftBinary, "-f", "-")
	cmd.Stdin = strings.NewReader(rules)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("nft: %v: %s", err, bytes.TrimSpace(out))
	}
	return nil
}
