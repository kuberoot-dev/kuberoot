package main

import (
	"fmt"
	"path/filepath"
	"strings"
	"testing"

	"sigs.k8s.io/yaml"
)

// The add-ons go in with one kubectl apply: an invalid object in the
// aggregation manifest kept every add-on out, the node API's APIService too.
func TestAggregationManifestParses(t *testing.T) {
	manifest := fmt.Sprintf(aggregationTemplate, "n1", "10.0.0.1", "n1", "Q0E=", "Q0E=")
	kinds := 0
	for _, doc := range strings.Split(manifest, "\n---\n") {
		var obj struct {
			Kind     string
			Webhooks []struct {
				Rules []struct{ Resources []string }
			}
		}
		if err := yaml.Unmarshal([]byte(doc), &obj); err != nil {
			t.Fatalf("%v:\n%s", err, doc)
		}
		kinds++
		for _, w := range obj.Webhooks {
			for _, r := range w.Rules {
				for _, res := range r.Resources {
					// The API refuses "*/*" next to anything else.
					if res == "*/*" && len(r.Resources) > 1 {
						t.Errorf("rule resources %v", r.Resources)
					}
				}
			}
		}
	}
	if kinds != 4 {
		t.Errorf("%d objects, want Service, EndpointSlice, APIService and the webhook", kinds)
	}
}

// A generic control plane has no Service or EndpointSlice kind: one such
// object in the manifest would fail the whole apply.
func TestGenericAggregationManifest(t *testing.T) {
	manifest := fmt.Sprintf(genericAggregationTemplate, "Q0E=", "Q0E=")
	var kinds []string
	for _, doc := range strings.Split(manifest, "\n---\n") {
		var obj struct{ Kind string }
		if err := yaml.Unmarshal([]byte(doc), &obj); err != nil {
			t.Fatalf("%v:\n%s", err, doc)
		}
		kinds = append(kinds, obj.Kind)
	}
	if strings.Join(kinds, ",") != "APIService,ValidatingWebhookConfiguration" {
		t.Errorf("kinds %v, want the APIService and the webhook only", kinds)
	}
}

func TestGenericControlPlaneFromProfile(t *testing.T) {
	for _, d := range []struct {
		name    string
		generic bool
	}{{"router", true}, {"iot", true}, {"edge", false}} {
		p, err := loadProfileFile("../../distros/" + d.name + "/profile.yaml")
		if err != nil {
			t.Fatal(err)
		}
		if got := genericControlPlane(p.Spec.Roles["controlPlane"]); got != d.generic {
			t.Errorf("%s: generic control plane %v, want %v", d.name, got, d.generic)
		}
	}
}

// A control plane node API reaches the other control planes with its proxy
// identity, so it must trust that identity too: without it every other
// control plane answered 401 and the cluster view listed one node only.
func TestControlPlaneTrustsPeerProxy(t *testing.T) {
	profiles, err := filepath.Glob("../../distros/*/profile.yaml")
	if err != nil || len(profiles) == 0 {
		t.Fatalf("profiles: %v", err)
	}
	for _, path := range profiles {
		p, err := loadProfileFile(path)
		if err != nil {
			t.Fatal(err)
		}
		for _, s := range p.Spec.Roles["controlPlane"].Services {
			if s.Name != "kuberoot-node" {
				continue
			}
			args := strings.Join(s.Args, " ")
			if strings.Contains(args, "--proxy-client-cert-file=") && !strings.Contains(args, "--proxy-trust-ca-file=") {
				t.Errorf("%s: the control plane node API reaches peers but does not trust their proxy identity", path)
			}
		}
	}
}
