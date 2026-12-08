package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A parameter the kernel lacks must not keep the others from being set,
// whatever order the profile's map yields them in.
func TestApplySysctlsSetsTheRestAfterAFailure(t *testing.T) {
	dir := t.TempDir()
	old := procSys
	procSys = dir
	t.Cleanup(func() { procSys = old })
	for _, p := range []string{"kernel/timer_migration", "net/ipv4/ip_forward", "kernel/sched_rt_runtime_us"} {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(dir, p)), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, p), []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	// kernel/watchdog is a directory here, so writing it fails the way
	// writing a parameter the kernel lacks fails in /proc/sys.
	if err := os.MkdirAll(filepath.Join(dir, "kernel/watchdog"), 0o755); err != nil {
		t.Fatal(err)
	}
	sysctls := map[string]string{
		"kernel.watchdog":            "0", // a kernel without the lockup detector
		"kernel.timer_migration":     "0",
		"net.ipv4.ip_forward":        "1",
		"kernel.sched_rt_runtime_us": "950000",
	}
	for i := 0; i < 20; i++ {
		err := applySysctls(sysctls)
		if err == nil || !strings.Contains(err.Error(), "kernel.watchdog") {
			t.Fatalf("missing parameter not reported: %v", err)
		}
		for key, want := range sysctls {
			if key == "kernel.watchdog" {
				continue
			}
			got, err := os.ReadFile(filepath.Join(dir, strings.ReplaceAll(key, ".", "/")))
			if err != nil || string(got) != want {
				t.Fatalf("%s = %q (%v), want %q", key, got, err, want)
			}
		}
	}
}
