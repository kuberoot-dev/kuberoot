package rt

import (
	"os"
	"path/filepath"
	"syscall"
)

// MeasureCgroup holds cyclictest while it measures. The node keeps its own
// work, the node API among it, on its reserved CPUs (kinit's
// confineNodeWork), so a cyclictest started there could not run on the
// CPUs it measures; this cgroup sits beside the node's and the pods' and
// has every CPU.
const MeasureCgroup = "kuberoot-latency"

// measureAttr starts a process in MeasureCgroup; close the returned file
// once it has started. Where CgroupRoot is not a cgroup v2 hierarchy (unit
// tests) the process starts where its parent runs: nil, nil.
func measureAttr() (*syscall.SysProcAttr, *os.File, error) {
	if _, err := os.Stat(filepath.Join(CgroupRoot, "cgroup.controllers")); err != nil {
		return nil, nil, nil
	}
	dir := filepath.Join(CgroupRoot, MeasureCgroup)
	if err := os.Mkdir(dir, 0o755); err != nil && !os.IsExist(err) {
		return nil, nil, err
	}
	f, err := os.Open(dir)
	if err != nil {
		return nil, nil, err
	}
	return &syscall.SysProcAttr{UseCgroupFD: true, CgroupFD: int(f.Fd())}, f, nil
}
