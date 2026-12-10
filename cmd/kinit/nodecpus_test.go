package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNodeCPUs(t *testing.T) {
	for _, c := range []struct {
		kubelet map[string]any
		want    string
	}{
		{nil, ""},
		{map[string]any{"cpuManagerPolicy": "static"}, ""},
		{map[string]any{"reservedSystemCPUs": " 0-1 "}, "0-1"},
		{map[string]any{"reservedSystemCPUs": 3}, ""},
	} {
		if got := nodeCPUs(c.kubelet); got != c.want {
			t.Errorf("nodeCPUs(%v) = %q, want %q", c.kubelet, got, c.want)
		}
	}
}

func readTrim(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(string(b))
}

func TestConfineNodeWork(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "kuberoot")
	if err := confineNodeWork(root, "0-1", 1); err != nil {
		t.Fatal(err)
	}
	if got := readTrim(t, filepath.Join(dir, "cpuset.cpus")); got != "0-1" {
		t.Errorf("services' CPUs = %q, want 0-1", got)
	}
	if got := readTrim(t, filepath.Join(dir, "kinit", "cgroup.procs")); got != "1" {
		t.Errorf("kinit cgroup holds %q, want PID 1", got)
	}
	// A distribution without reserved CPUs gives the parent's CPUs back.
	if err := confineNodeWork(root, "", 1); err != nil {
		t.Fatal(err)
	}
	if got := readTrim(t, filepath.Join(dir, "cpuset.cpus")); got != "" {
		t.Errorf("services' CPUs after lifting = %q, want empty", got)
	}
}
