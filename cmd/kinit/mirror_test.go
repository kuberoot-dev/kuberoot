package main

import (
	"strings"
	"testing"
)

func TestRegistryMirrorForAllRegistries(t *testing.T) {
	cfg := parseCmdline("quiet kuberoot.registry-mirror=http://10.10.1.254:7788")
	files := cfg.mirrors.containerdHosts()
	if len(files) != len(mirroredRegistries)+1 {
		t.Fatalf("hosts files: %v", files)
	}
	want := map[string]string{
		"docker.io": `server = "https://registry-1.docker.io"

[host."http://10.10.1.254:7788/v2/docker.io"]
  capabilities = ["pull", "resolve"]
  override_path = true
`,
		"registry.k8s.io": `server = "https://registry.k8s.io"

[host."http://10.10.1.254:7788/v2/registry.k8s.io"]
  capabilities = ["pull", "resolve"]
  override_path = true
`,
		// Any other registry: the repository at the mirror's root.
		"_default": `[host."http://10.10.1.254:7788"]
  capabilities = ["pull", "resolve"]
`,
	}
	for r, w := range want {
		if got := files["/etc/containerd/certs.d/"+r+"/hosts.toml"]; got != w {
			t.Errorf("%s:\n%s\nwant\n%s", r, got, w)
		}
	}
	// kubepkg takes its repository, charts and trees from the same mirror.
	if m, plain := cfg.mirrors.packageMirror(); m != "oci://10.10.1.254:7788" || plain != "10.10.1.254:7788" {
		t.Errorf("package mirror %q %q", m, plain)
	}
	if cfg.repo != "oci://10.10.1.254:7788/kuberoot-dev.github.io/kubepkg-recipes:index/index.yaml" {
		t.Errorf("repo %s", cfg.repo)
	}
}

func TestRegistryMirrorUnderAPath(t *testing.T) {
	cfg := parseCmdline("kuberoot.registry-mirror=https://registry.internal/kubepkg/ kuberoot.repo=https://example.org/index.yaml")
	got := cfg.mirrors.containerdHosts()["/etc/containerd/certs.d/quay.io/hosts.toml"]
	if !strings.Contains(got, `[host."https://registry.internal/v2/kubepkg/quay.io"]`) || !strings.Contains(got, "override_path = true") {
		t.Errorf("quay.io:\n%s", got)
	}
	if m, plain := cfg.mirrors.packageMirror(); m != "oci://registry.internal/kubepkg" || plain != "" {
		t.Errorf("package mirror %q %q", m, plain)
	}
	// A repository given on the command line stays.
	if cfg.repo != "https://example.org/index.yaml" {
		t.Errorf("repo %s", cfg.repo)
	}
}

func TestRegistryMirrorForOneRegistry(t *testing.T) {
	cfg := parseCmdline("kuberoot.registry-mirror=docker.io=https://hub-cache.internal,quay.io=http://10.0.0.5:5000/quay kuberoot.registry-mirror=bogus")
	files := cfg.mirrors.containerdHosts()
	if len(files) != 2 {
		t.Fatalf("hosts files: %v", files)
	}
	if got := files["/etc/containerd/certs.d/docker.io/hosts.toml"]; got != `server = "https://registry-1.docker.io"

[host."https://hub-cache.internal"]
  capabilities = ["pull", "resolve"]
` {
		t.Errorf("docker.io:\n%s", got)
	}
	if got := files["/etc/containerd/certs.d/quay.io/hosts.toml"]; !strings.Contains(got, `[host."http://10.0.0.5:5000/v2/quay"]`) {
		t.Errorf("quay.io:\n%s", got)
	}
	// Mirrors of single registries are for images only.
	if m, _ := cfg.mirrors.packageMirror(); m != "" || cfg.repo != defaultRepo {
		t.Errorf("package mirror %q, repo %s", m, cfg.repo)
	}
	crio := cfg.mirrors.criORegistries()
	if !strings.Contains(crio, "prefix = \"docker.io\"\nlocation = \"docker.io\"\n\n[[registry.mirror]]\nlocation = \"hub-cache.internal\"\ninsecure = false") ||
		!strings.Contains(crio, "location = \"10.0.0.5:5000/quay\"\ninsecure = true") || strings.Contains(crio, "ghcr.io") {
		t.Errorf("CRI-O:\n%s", crio)
	}
}

func TestNoRegistryMirror(t *testing.T) {
	cfg := parseCmdline("quiet")
	if !cfg.mirrors.empty() || len(cfg.mirrors.containerdHosts()) != 0 || cfg.mirrors.criORegistries() != "" || cfg.repo != defaultRepo {
		t.Errorf("mirrors without the argument: %+v", cfg.mirrors)
	}
	if !strings.Contains(containerdConfig, `config_path = "/etc/containerd/certs.d"`) {
		t.Error("containerd does not read registry hosts")
	}
}

func TestEdgeOperatorFollowsTheMirror(t *testing.T) {
	p, _ := loadProfileFile("../../distros/edge/profile.yaml")
	f := edgeFacts(false)
	f.Boot.PackageMirror, f.Boot.MirrorPlainHTTP = parseCmdline("kuberoot.registry-mirror=http://10.10.1.254:7788").mirrors.packageMirror()
	services, err := renderServices(p.Spec.Roles[roleControlPlane], f)
	if err != nil {
		t.Fatal(err)
	}
	for _, s := range services {
		if s.name != "kubepkg-operator" {
			continue
		}
		a := strings.Join(s.args, " ")
		if !strings.Contains(a, "--mirror=oci://10.10.1.254:7788") || !strings.Contains(a, "--plain-http-registry=10.10.1.254:7788") {
			t.Errorf("kubepkg-operator: %s", a)
		}
		return
	}
	t.Fatal("no kubepkg-operator")
}
