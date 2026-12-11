package rt

import (
	"os"
	"path/filepath"
	"testing"
)

func TestMeasureAttr(t *testing.T) {
	root := t.TempDir()
	CgroupRoot = root
	t.Cleanup(func() { CgroupRoot = "/sys/fs/cgroup" })
	// Not a cgroup v2 hierarchy: start in place.
	attr, f, err := measureAttr()
	if err != nil || attr != nil || f != nil {
		t.Fatalf("outside a cgroup hierarchy: %v %v %v, want nothing", attr, f, err)
	}
	if err := os.WriteFile(filepath.Join(root, "cgroup.controllers"), []byte("cpuset cpu\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	attr, f, err = measureAttr()
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if !attr.UseCgroupFD || attr.CgroupFD != int(f.Fd()) {
		t.Errorf("attr %+v does not start in the cgroup", attr)
	}
	if st, err := os.Stat(filepath.Join(root, MeasureCgroup)); err != nil || !st.IsDir() {
		t.Errorf("cgroup %s not made: %v", MeasureCgroup, err)
	}
}
