package main

import (
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
)

// The kubelet keeps pods off reservedSystemCPUs, but nothing kept the node's
// own work on them: kinit, its services (containerd, the kubelet, the
// control plane and its datastore, the node API) and the processes they
// start could run on any CPU. On the rt distribution the scheduler woke them
// on CPUs that a pod held whole, and a control loop there waited behind
// them: 7.5 ms behind the datastore in the field tests (RT-B4).
//
// confineNodeWork gives the CPUs of reservedSystemCPUs to the cgroup that
// holds every service, and moves kinit itself into a cgroup of its own
// under it, so the processes kinit starts begin there too. Containers leave
// it: the runtime puts them in the kubelet's pod cgroups, whose CPUs the
// kubelet sets. Kernel threads stay where the kernel's arguments put them.

// kinitCgroup is where PID 1 lives once confined.
const kinitCgroup = "kinit"

// nodeCPUs is the CPU list the node's own work is kept on: the kubelet's
// reservedSystemCPUs, or "" when the distribution reserves none.
func nodeCPUs(kubelet map[string]any) string {
	s, _ := kubelet["reservedSystemCPUs"].(string)
	return strings.TrimSpace(s)
}

// confineNodeWork writes cpus to the services' cgroup under root and moves
// pid into its kinit cgroup. No CPUs ("") gives the cgroup every CPU its
// parent has, which also lifts an earlier confinement.
func confineNodeWork(root, cpus string, pid int) error {
	dir := filepath.Join(root, filepath.Base(serviceCgroups))
	if err := os.MkdirAll(filepath.Join(dir, kinitCgroup), 0o755); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "cpuset.cpus"), []byte(cpus), 0o644); err != nil {
		return fmt.Errorf("keep the node's own work on CPUs %s: %w", cpus, err)
	}
	if err := os.WriteFile(filepath.Join(dir, kinitCgroup, "cgroup.procs"), []byte(fmt.Sprint(pid)), 0o644); err != nil {
		return fmt.Errorf("move kinit into %s: %w", filepath.Join(dir, kinitCgroup), err)
	}
	return nil
}

// confineNodeWorkOnBoot applies the active distribution's reservedSystemCPUs.
// A failure leaves the node's work on every CPU, as before, and is logged.
func confineNodeWorkOnBoot() {
	var kubelet map[string]any
	if activeProfile != nil {
		kubelet = activeProfile.Spec.Kubelet
	}
	cpus := nodeCPUs(kubelet)
	if err := confineNodeWork("/sys/fs/cgroup", cpus, os.Getpid()); err != nil {
		log.Printf("node CPUs: %v", err)
		return
	}
	if cpus != "" {
		log.Printf("node CPUs: kinit and its services run on CPUs %s", cpus)
	}
}
