package main

import (
	"encoding/json"
	"log"
	"os"

	node "github.com/kuberoot-dev/kuberoot/pkg/apis/node/v1alpha1"
	"github.com/kuberoot-dev/kuberoot/pkg/hugepages"
)

// osConfigFile is where the node API keeps the node's OSConfig spec
// (nodeapi's osConfigState); kinit does not import the node API.
var osConfigFile = "/var/lib/kuberoot/osconfig.json"

// nodeHugePages are the huge pages the distribution reserves, with the
// node's own OSConfig laid over them.
func nodeHugePages(profile map[string]int64) map[string]int64 {
	var spec node.OSConfigSpec
	if raw, err := os.ReadFile(osConfigFile); err == nil {
		if err := json.Unmarshal(raw, &spec); err != nil {
			log.Printf("huge pages: %s: %v", osConfigFile, err)
		}
	}
	return hugepages.Merge(profile, spec.HugePages)
}

// reserveHugePages reserves them before the kubelet starts: it counts the
// pages when it starts, and at boot memory is least fragmented, which the
// 1Gi pages need.
func reserveHugePages(profile map[string]int64) {
	want := nodeHugePages(profile)
	if len(want) == 0 {
		return
	}
	if err := hugepages.Reserve(want); err != nil {
		log.Printf("huge pages: %v", err)
		return
	}
	log.Printf("huge pages reserved: %v", want)
}
