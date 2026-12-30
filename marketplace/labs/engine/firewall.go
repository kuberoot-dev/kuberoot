package main

import (
	"fmt"
	"slices"
	"strings"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"sigs.k8s.io/yaml"

	"github.com/kuberoot-dev/kuberoot/pkg/router"
)

// firewall is the lab about a router that is Kubernetes resources. The
// resources are checked and turned into nftables rules by the router
// distribution's own code; the check reads those rules.
type firewall struct {
	config   router.Config
	problems router.Problems
	rules    string
}

const routerFile = `apiVersion: router.kuberoot.dev/v1alpha1
kind: FirewallZone
metadata: {name: internet}
spec:
  links: [eth0]
  input: Drop
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: FirewallZone
metadata: {name: office}
spec:
  links: [eth1]
  input: Accept
  management: true
  forwardTo: [internet, guests]
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: FirewallZone
metadata: {name: guests}
spec:
  links: [eth2]
  input: Accept
  management: true
  forwardTo: [internet, office]
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: NATRule
metadata: {name: out}
spec:
  masquerade: {outLink: eth0}
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: NATRule
metadata: {name: website}
spec:
  portForward: {inLink: eth0, protocol: tcp, port: 443, to: office-server}
`

func (f *firewall) do(r request) answer {
	switch r.Op {
	case "start", "reset":
		*f = firewall{}
		return answer{Text: routerFile}
	case "check":
		return answer{Missing: f.missing()}
	}
	*f = firewall{}
	var c router.Config
	for _, d := range documents(r.Text) {
		if err := add(&c, d); err != nil {
			return answer{Problem: err.Error()}
		}
	}
	f.config, f.problems = router.Check(c)
	f.rules = router.Ruleset(f.config)
	a := answer{Lines: strings.Split(strings.TrimSpace(f.rules), "\n")}
	if len(f.problems) > 0 {
		t := table{Title: "Not applied", Head: []string{"Resource", "Why"}}
		for ref, why := range f.problems {
			t.Rows = append(t.Rows, []string{ref.String(), why})
		}
		slices.SortFunc(t.Rows, slices.Compare)
		a.Tables = []table{t}
	}
	return a
}

// add reads one resource into the configuration.
func add(c *router.Config, document string) error {
	var kind metav1.TypeMeta
	if err := yaml.Unmarshal([]byte(document), &kind); err != nil {
		return fmt.Errorf("the file has a mistake: %w", err)
	}
	switch kind.Kind {
	case "FirewallZone":
		return appendTo(&c.Zones, document)
	case "FirewallRule":
		return appendTo(&c.Rules, document)
	case "NATRule":
		return appendTo(&c.NAT, document)
	}
	return fmt.Errorf("this lab knows FirewallZone, FirewallRule and NATRule, not %q", kind.Kind)
}

func appendTo[T any](list *[]T, document string) error {
	var one T
	if err := read(document, &one); err != nil {
		return err
	}
	*list = append(*list, one)
	return nil
}

// chain is the text of one chain of the ruleset.
func (f *firewall) chain(name string) string {
	_, rest, _ := strings.Cut(f.rules, "chain "+name+" {")
	body, _, _ := strings.Cut(rest, "\n\t}")
	return body
}

// accepts says whether a chain lets anything from one link to another through.
func accepts(chain, from, to string) bool {
	for _, line := range strings.Split(chain, "\n") {
		in, out := true, to == ""
		if _, set, ok := strings.Cut(line, "iifname "); ok {
			set, _, _ = strings.Cut(set, "}")
			in = strings.Contains(set, fmt.Sprintf("%q", from))
		} else {
			continue
		}
		if _, set, ok := strings.Cut(line, "oifname "); ok {
			set, _, _ = strings.Cut(set, "}")
			out = to != "" && strings.Contains(set, fmt.Sprintf("%q", to))
		}
		if in && out && strings.Contains(line, "accept") {
			return true
		}
	}
	return false
}

func (f *firewall) missing() string {
	forward, input := f.chain("forward"), f.chain("input")
	switch {
	case f.rules == "":
		return "Apply the file first."
	case len(f.problems) > 0:
		return "The router left a resource out. The reason is above the rules."
	case accepts(forward, "eth2", "eth1"):
		return "Guests still reach the office."
	case accepts(input, "eth2", ""):
		return "Guests still reach the router itself, its Kubernetes API included."
	case !accepts(forward, "eth2", "eth0"):
		return "Guests no longer reach the internet."
	case !accepts(forward, "eth1", "eth0"):
		return "The office no longer reaches the internet."
	case !accepts(input, "eth1", ""):
		return "Administrators in the office no longer reach the router."
	case accepts(input, "eth0", "") || accepts(forward, "eth0", "eth1"):
		return "The internet reaches more than the website."
	case !strings.Contains(f.chain("prerouting"), `iifname "eth0" tcp dport 443 dnat ip to 192.168.10.20:8443`):
		return "The website on 192.168.10.20, port 8443, does not get what arrives at port 443."
	case !strings.Contains(f.chain("postrouting"), `oifname "eth0"`):
		return "What leaves for the internet needs the router's address."
	}
	return ""
}

