package distro

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Every distribution in the repository parses and has a control plane.
func TestDistributionsParse(t *testing.T) {
	files, err := filepath.Glob("../../distros/*/profile.yaml")
	if err != nil || len(files) < 2 {
		t.Fatalf("profiles: %v, %v", files, err)
	}
	for _, f := range files {
		p, err := Load(f)
		if err != nil {
			t.Errorf("%s: %v", f, err)
			continue
		}
		cp, ok := p.Spec.Roles[RoleControlPlane]
		if !ok || len(cp.Services) == 0 {
			t.Errorf("%s: no control plane services", f)
		}
		if filepath.Base(filepath.Dir(f)) != p.Metadata.Name {
			t.Errorf("%s is named %s", f, p.Metadata.Name)
		}
	}
}

// The rt kernel's own command line isolates one set of CPUs from every kind
// of the node's work: the timer tick, RCU callbacks, interrupts that can be
// moved and the queues of multi-queue devices, which cannot.
func TestRTKernelCommandLine(t *testing.T) {
	raw, err := os.ReadFile("../../distros/rt/kernel.config")
	if err != nil {
		t.Fatal(err)
	}
	var cmdline string
	for _, line := range strings.Split(string(raw), "\n") {
		if v, ok := strings.CutPrefix(line, "CONFIG_CMDLINE="); ok {
			cmdline = strings.Trim(v, `"`)
		}
	}
	args := map[string]string{}
	for _, f := range strings.Fields(cmdline) {
		k, v, _ := strings.Cut(f, "=")
		args[k] = v
	}
	const rt = "2-N"
	if args["nohz_full"] != rt || args["rcu_nocbs"] != rt {
		t.Fatalf("tickless %q, RCU callbacks elsewhere %q, want %s", args["nohz_full"], args["rcu_nocbs"], rt)
	}
	// managed_irq alone: no "domain" flag, which would take the CPUs out of
	// scheduler balancing, and the same CPUs as nohz_full, or the kernel
	// ignores it.
	if args["isolcpus"] != "managed_irq,"+rt {
		t.Fatalf("isolcpus=%q, want managed_irq,%s", args["isolcpus"], rt)
	}
	if args["irqaffinity"] != "0-1" {
		t.Fatalf("irqaffinity=%q, want the node's own CPUs 0-1", args["irqaffinity"])
	}
}
