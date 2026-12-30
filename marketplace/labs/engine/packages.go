package main

import (
	"errors"
	"fmt"
	"strings"

	kpv1 "github.com/kuberoot-dev/kubepkg/api/v1"
	"github.com/kuberoot-dev/kubepkg/pkg/resolve"
)

// packages is the lab about what a package may ask of others. The plan is
// made by kubepkg's resolver; the repository and the cluster are made up.
type packages struct{ last *resolve.Plan }

const shopPackage = `apiVersion: kubepkg.dev/v1
kind: PackageSource
metadata:
  name: shop
spec:
  version: 2.0.0
  variants:
    - name: default
      requires:
        - package: cert-manager
          version: "~1.20"
        - capability: ingress
        - package: postgres
      components:
        - name: shop
          chart: {repository: "oci://registry.example/charts", name: shop, version: 2.0.0}
`

// release makes a published package with requirements on others.
func release(name, version string, provides, conflicts []string, requires ...kpv1.Requirement) resolve.Release {
	return resolve.ReleaseOf(name, &kpv1.PackageSourceSpec{
		Version: version, Provides: provides, Conflicts: conflicts,
		Variants: []kpv1.Variant{{Name: "default", Requires: requires}},
	}, "")
}

// world is the repository, without shop, and what runs in the cluster.
func world() (resolve.Catalog, resolve.State) {
	catalog := resolve.Catalog{}
	add := func(rs ...resolve.Release) {
		for _, r := range rs {
			catalog[r.Name] = append(catalog[r.Name], r)
		}
	}
	add(release("cert-manager", "1.20.3", nil, nil), release("cert-manager", "1.21.0", nil, nil), release("cert-manager", "1.22.1", nil, nil))
	add(release("postgres", "16.4.0", nil, nil), release("postgres", "17.2.0", nil, nil), release("postgres", "18.0.0", nil, nil))
	add(release("contour", "1.33.0", []string{"ingress"}, []string{"traefik"}), release("traefik", "3.6.0", []string{"ingress"}, nil))
	state := resolve.State{Packages: map[string]resolve.Installed{
		"cert-manager": {Release: release("cert-manager", "1.21.0", nil, nil), Ready: true},
		"traefik":      {Release: release("traefik", "3.6.0", []string{"ingress"}, nil), Ready: true},
		"mail":         {Release: release("mail", "1.4.0", nil, nil, kpv1.Requirement{Package: "cert-manager", Version: ">=1.20"}), Ready: true},
	}}
	return catalog, state
}

func (p *packages) do(r request) answer {
	switch r.Op {
	case "start", "reset":
		p.last = nil
		return answer{Text: shopPackage, Tables: []table{stock()}, Missing: "Plan the installation first."}
	case "check":
		return answer{Missing: p.missing()}
	}
	p.last = nil
	var source kpv1.PackageSource
	if err := read(r.Text, &source); err != nil {
		return answer{Problem: err.Error()}
	}
	if source.Name != "shop" {
		return answer{Problem: "the package has to be called shop"}
	}
	shop := resolve.ReleaseOf(source.Name, &source.Spec, "")
	if missing := asksFor(shop); missing != "" {
		return answer{Problem: missing}
	}
	catalog, state := world()
	catalog["shop"] = []resolve.Release{shop}
	plan, err := resolve.Resolve(catalog, state, []resolve.Request{{Name: "shop"}})
	if err != nil {
		text := err.Error()
		if errors.Is(err, resolve.ErrUnresolvable) {
			text = "kubepkg refuses: " + text
		}
		return answer{Problem: text}
	}
	p.last = &plan
	t := table{Title: "The plan", Head: []string{"Package", "From", "To", "Action", "Because"}}
	for _, c := range plan.Changes {
		from := c.From
		if from == "" {
			from = "not installed"
		}
		t.Rows = append(t.Rows, []string{c.Name, from, c.To, string(c.Action), c.Reason})
	}
	return answer{Tables: []table{stock(), t}}
}

// asksFor refuses a package that no longer says what it needs.
func asksFor(r resolve.Release) string {
	has := map[string]bool{}
	for _, q := range r.Requires {
		has[q.Package+q.Capability] = true
	}
	for _, need := range []string{"cert-manager", "ingress", "postgres"} {
		if !has[need] {
			return fmt.Sprintf("shop does not work without %s, and its package no longer requires it", need)
		}
	}
	return ""
}

func (p *packages) missing() string {
	if p.last == nil {
		return "There is no plan yet, or the last one was refused."
	}
	for _, c := range p.last.Changes {
		switch {
		case c.Name == "cert-manager" && c.Action != resolve.ActionKeep:
			return fmt.Sprintf("The plan would %s cert-manager, which mail uses too. Let shop work with the installed 1.21.0.", c.Action)
		case c.Name == "postgres" && !strings.HasPrefix(c.To, "17."):
			return fmt.Sprintf("The plan installs postgres %s, and shop is tested with 17.", c.To)
		}
	}
	return ""
}

// stock shows the repository and the cluster.
func stock() table {
	catalog, state := world()
	t := table{Title: "What there is", Head: []string{"Package", "In the repository", "In the cluster", "Provides"}}
	for _, name := range []string{"cert-manager", "contour", "mail", "postgres", "traefik"} {
		var versions, provides []string
		for _, r := range catalog[name] {
			versions = append(versions, r.Version)
			provides = r.Provides
		}
		installed := state.Packages[name].Version
		if installed == "" {
			installed = "no"
		}
		t.Rows = append(t.Rows, []string{name, strings.Join(versions, ", "), installed, strings.Join(provides, ", ")})
	}
	return t
}
