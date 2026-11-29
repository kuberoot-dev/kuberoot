package main

import (
	"fmt"
	"net/url"
	"path"
	"regexp"
	"slices"
	"sort"
	"strings"
)

// A registry mirror, set with kuberoot.registry-mirror, is where the node
// pulls images and packages from instead of the public registries, so a
// node with no internet runs pods:
//
//	kuberoot.registry-mirror=http://10.10.1.254:7788
//	kuberoot.registry-mirror=docker.io=https://hub-cache.internal,quay.io=https://quay-cache.internal
//
// A mirror for all registries keeps every registry under its own path, the
// layout kubepkg bundle import fills: registry.k8s.io/pause lives at
// <mirror>/registry.k8s.io/pause. A mirror for one registry is a plain
// mirror of it, such as a pull-through cache. Pulls fall back to the
// registry itself when the mirror does not answer or lacks an image.
type registryMirrors struct {
	// all mirrors every registry; nil when only some are mirrored.
	all *url.URL
	// one maps a registry host to its own mirror.
	one map[string]*url.URL
}

// mirroredRegistries get a hosts.toml of their own when a mirror stands in
// for all registries; any other goes through _default.
var mirroredRegistries = []string{"docker.io", "registry.k8s.io", "ghcr.io", "quay.io"}

const (
	certsDir        = "/etc/containerd/certs.d"
	defaultRegistry = "_default"
)

// add reads one kuberoot.registry-mirror value: comma separated
// entries, each a URL (every registry) or registry=URL.
func (m *registryMirrors) add(v string) error {
	for _, entry := range strings.Split(v, ",") {
		if entry = strings.TrimSpace(entry); entry == "" {
			continue
		}
		registry := ""
		if i := strings.Index(entry, "="); i >= 0 && !strings.Contains(entry[:i], "://") {
			registry, entry = entry[:i], entry[i+1:]
			if registry == "" || strings.ContainsAny(registry, "/ ") {
				return fmt.Errorf("kuberoot.registry-mirror: %q is not a registry host", registry)
			}
		}
		u, err := url.Parse(entry)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || u.RawQuery != "" || u.Fragment != "" {
			return fmt.Errorf("kuberoot.registry-mirror: %q is not an http:// or https:// URL", entry)
		}
		u.Path = strings.TrimSuffix(path.Clean("/"+u.Path), "/")
		if registry == "" {
			m.all = u
			continue
		}
		if m.one == nil {
			m.one = map[string]*url.URL{}
		}
		m.one[registry] = u
	}
	return nil
}

func (m registryMirrors) empty() bool { return m.all == nil && len(m.one) == 0 }

// upstream is the registry's own endpoint, which pulls fall back to.
func upstream(registry string) string {
	if registry == "docker.io" {
		return "https://registry-1.docker.io"
	}
	return "https://" + registry
}

// hostsTOML is a containerd hosts.toml that sends pulls for registry to
// endpoint (a full /v2/... path when overridePath) and back to the
// registry itself when the mirror fails.
func hostsTOML(registry, endpoint string, overridePath bool) string {
	var b strings.Builder
	if registry != defaultRegistry {
		fmt.Fprintf(&b, "server = %q\n\n", upstream(registry))
	}
	fmt.Fprintf(&b, "[host.%q]\n  capabilities = [\"pull\", \"resolve\"]\n", endpoint)
	if overridePath {
		b.WriteString("  override_path = true\n")
	}
	return b.String()
}

// endpointOf is where registry's images are under the mirror u; under
// is the path element the registry keeps (empty for a plain mirror).
func endpointOf(u *url.URL, under string) (string, bool) {
	p := u.Path
	if under != "" {
		p += "/" + under
	}
	if p == "" {
		return u.Scheme + "://" + u.Host, false
	}
	return u.Scheme + "://" + u.Host + "/v2" + p, true
}

// containerdHosts returns the hosts.toml of each mirrored registry, by
// path under /etc/containerd.
func (m registryMirrors) containerdHosts() map[string]string {
	files := map[string]string{}
	if m.all != nil {
		for _, r := range mirroredRegistries {
			ep, override := endpointOf(m.all, r)
			files[path.Join(certsDir, r, "hosts.toml")] = hostsTOML(r, ep, override)
		}
		// Other registries: the mirror is asked for the repository, and
		// containerd names the registry in the ns query parameter.
		ep, override := endpointOf(m.all, "")
		files[path.Join(certsDir, defaultRegistry, "hosts.toml")] = hostsTOML(defaultRegistry, ep, override)
	}
	for r, u := range m.one {
		ep, override := endpointOf(u, "")
		files[path.Join(certsDir, r, "hosts.toml")] = hostsTOML(r, ep, override)
	}
	return files
}

// criORegistries returns registries.conf entries that send CRI-O's pulls
// to the mirrors.
func (m registryMirrors) criORegistries() string {
	regs := slices.Clone(mirroredRegistries)
	for r := range m.one {
		if r != defaultRegistry && !slices.Contains(regs, r) {
			regs = append(regs, r)
		}
	}
	sort.Strings(regs)
	var b strings.Builder
	for _, r := range regs {
		var loc string
		var plain bool
		switch u := m.one[r]; {
		case u != nil:
			loc, plain = u.Host+u.Path, u.Scheme == "http"
		case m.all != nil:
			loc, plain = m.all.Host+m.all.Path+"/"+r, m.all.Scheme == "http"
		default:
			continue
		}
		fmt.Fprintf(&b, "\n[[registry]]\nprefix = %q\nlocation = %q\n\n[[registry.mirror]]\nlocation = %q\ninsecure = %t\n", r, r, loc, plain)
	}
	return b.String()
}

// packageMirror is the kubepkg operator's --mirror, oci://host/path, and
// the registry host to reach without TLS; both empty without a mirror for
// all registries. The operator then fetches every chart and package tree
// from the mirror only.
func (m registryMirrors) packageMirror() (mirror, plainHTTP string) {
	if m.all == nil {
		return "", ""
	}
	if m.all.Scheme == "http" {
		plainHTTP = m.all.Host
	}
	return "oci://" + m.all.Host + m.all.Path, plainHTTP
}

// mirrorIndexURL is where kubepkg bundle import keeps the repository index
// published at indexURL in the mirror: the repository's directory under
// the mirror, tagged index (kubepkg's source.MirrorIndexURL).
func mirrorIndexURL(mirror, indexURL string) string {
	loc := indexURL
	for _, s := range []string{"oci://", "https://", "http://"} {
		loc = strings.TrimPrefix(loc, s)
	}
	dir, file := path.Split(strings.TrimSuffix(loc, "/"))
	var parts []string
	for _, p := range strings.Split(strings.Trim(dir, "/"), "/") {
		if p = repoComponent(p); p != "" {
			parts = append(parts, p)
		}
	}
	return strings.TrimSuffix(mirror, "/") + "/" + strings.Join(parts, "/") + ":index/" + file
}

var invalidRepoChars = regexp.MustCompile(`[^a-z0-9._-]+`)

func repoComponent(s string) string {
	return strings.Trim(invalidRepoChars.ReplaceAllString(strings.ToLower(s), "-"), "._-")
}
