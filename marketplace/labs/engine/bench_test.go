package main

import (
	"encoding/json"
	"strings"
	"testing"
)

// ask sends a request the way a page does.
func ask(t *testing.T, b *bench, r request) answer {
	t.Helper()
	in, _ := json.Marshal(r)
	out, err := b.answer(string(in))
	if err != nil {
		t.Fatal(err)
	}
	var a answer
	if err := json.Unmarshal([]byte(out), &a); err != nil {
		t.Fatal(err)
	}
	return a
}

// edit changes a lab's file; what is replaced has to be there.
func edit(t *testing.T, text string, pairs ...string) string {
	t.Helper()
	for i := 0; i < len(pairs); i += 2 {
		if !strings.Contains(text, pairs[i]) {
			t.Fatalf("the file has no %q", pairs[i])
		}
		text = strings.Replace(text, pairs[i], pairs[i+1], 1)
	}
	return text
}

// verdict runs a text through a lab and returns what the check asks for.
func verdict(t *testing.T, lab, text string) string {
	t.Helper()
	b := newBench()
	if a := ask(t, b, request{Lab: lab, Op: "run", Text: text}); a.Problem != "" {
		return a.Problem
	}
	return ask(t, b, request{Lab: lab, Op: "check"}).Missing
}

func expect(t *testing.T, got, want string) {
	t.Helper()
	if want == "" && got != "" || want != "" && !strings.Contains(got, want) {
		t.Errorf("the check says %q, want %q", got, want)
	}
}

func TestMachines(t *testing.T) {
	b := newBench()
	do := func(op string, node int) answer {
		return ask(t, b, request{Lab: "machines", Op: op, Node: node})
	}
	settle := func() (a answer) {
		for range 5 {
			a = do("minute", 0)
		}
		return a
	}
	expect(t, do("start", 0).Missing, "demo-0 still has its first disk")
	do("replace", 0)
	expect(t, do("replace", 1).Missing, "stopped answering")
	expect(t, settle().Missing, "stopped answering")
	do("reset", 0)
	do("replace", 0)
	do("replace", 1)
	do("replace", 2)
	expect(t, settle().Missing, "data is gone")
	do("reset", 0)
	for i := range 3 {
		expect(t, do("replace", i).Missing, map[bool]string{true: "first disk", false: "Not every machine"}[i < 2])
		settle()
	}
	expect(t, do("minute", 0).Missing, "")
}

func TestPackages(t *testing.T) {
	expect(t, verdict(t, "packages", shopPackage), "would downgrade cert-manager")
	expect(t, verdict(t, "packages", edit(t, shopPackage, `"~1.20"`, `">=1.20"`)), "postgres 18")
	expect(t, verdict(t, "packages", edit(t, shopPackage, `"~1.20"`, `"~1.25"`)), "refuses")
	expect(t, verdict(t, "packages", edit(t, shopPackage, "        - capability: ingress\n", "")), "without ingress")
	expect(t, verdict(t, "packages", edit(t, shopPackage, "requires:", "require:")), "mistake")
	expect(t, verdict(t, "packages", edit(t, shopPackage, `"~1.20"`, `">=1.20"`, "- package: postgres", `- {package: postgres, version: "~17"}`)), "")
}

func TestSignals(t *testing.T) {
	when := func(w string) string { return edit(t, pumpRoute, "temperature > 60", w) }
	expect(t, verdict(t, "signals", pumpRoute), "At 07:00 a message went out")
	expect(t, verdict(t, "signals", when("temperature > 80")), "13:00")
	expect(t, verdict(t, "signals", when("temperature > 80 && temperature < 200")), "18:00")
	expect(t, verdict(t, "signals", when("running && temperature > 85 && temperature < 200")), "15:00 the pump overheated")
	expect(t, verdict(t, "signals", when("runing")), "undeclared reference")
	expect(t, verdict(t, "signals", when("temperature")), "not a bool")
	expect(t, verdict(t, "signals", when("running && temperature > 80 && temperature < 200")), "")
}

func TestWaves(t *testing.T) {
	expect(t, verdict(t, "waves", rollout), "2.4.1 did not arrive")
	skip := edit(t, rollout, "offline: Wait", "offline: Skip")
	expect(t, verdict(t, "waves", skip), "before anybody noticed")
	expect(t, verdict(t, "waves", skip+"  soak: 1h\n"), "before anybody noticed")
	expect(t, verdict(t, "waves", skip+"  soak: 2h\n  maxFailures: 1\n"), "mistake")
	expect(t, verdict(t, "waves", edit(t, skip, "maxFailures: 0", "maxFailures: 40")+"  soak: 2h\n"), "before anybody noticed")
	expect(t, verdict(t, "waves", skip+"  soak: 48h\n"), "2.4.1 did not arrive")
	expect(t, verdict(t, "waves", skip+"  soak: 2h\n"), "")
}

func TestFirewall(t *testing.T) {
	expect(t, verdict(t, "firewall", routerFile), "left a resource out")
	site := edit(t, routerFile, "to: office-server", "to: 192.168.10.20, toPort: 8443")
	expect(t, verdict(t, "firewall", site), "Guests still reach the office")
	apart := edit(t, site, "forwardTo: [internet, office]", "forwardTo: [internet]")
	expect(t, verdict(t, "firewall", apart), "router itself")
	parts := strings.Split(apart, "name: guests")
	closed := parts[0] + "name: guests" + edit(t, parts[1], "input: Accept\n  management: true", "input: Drop")
	expect(t, verdict(t, "firewall", closed), "")
	expect(t, verdict(t, "firewall", edit(t, closed, "toPort: 8443", "toPort: 443")), "port 8443, does not get")
	expect(t, verdict(t, "firewall", edit(t, closed, "input: Drop", "input: Accept")), "more than the website")
	expect(t, verdict(t, "firewall", parts[0]+"name: guests"+edit(t, parts[1], "input: Accept", "input: Drop")), "router itself")
}
