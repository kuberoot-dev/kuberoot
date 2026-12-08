package hugepages

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeSys is a /sys/kernel/mm/hugepages with 2Mi and 1Gi pages.
func fakeSys(t *testing.T) {
	t.Helper()
	SysDir = t.TempDir()
	for _, d := range []string{"hugepages-2048kB", "hugepages-1048576kB"} {
		if err := os.MkdirAll(filepath.Join(SysDir, d), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(SysDir, d, "nr_hugepages"), []byte("0\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

func TestSizes(t *testing.T) {
	for in, want := range map[string]int64{"2Mi": 2048, "1Gi": 1 << 20, "64Ki": 64, "32Mi": 32 << 10} {
		if got, err := SizeKiB(in); err != nil || got != want {
			t.Errorf("%s: %d, %v", in, got, err)
		}
		if got := SizeName(want); got != in {
			t.Errorf("%d KiB named %s, want %s", want, got, in)
		}
	}
	for _, bad := range []string{"2M", "", "Mi", "-2Mi", "1.5Gi"} {
		if _, err := SizeKiB(bad); err == nil {
			t.Errorf("%q passed", bad)
		}
	}
}

func TestReserve(t *testing.T) {
	fakeSys(t)
	if got := Sizes(); strings.Join(got, ",") != "2Mi,1Gi" {
		t.Fatalf("sizes %v", got)
	}
	if err := Reserve(map[string]int64{"2Mi": 512, "1Gi": 2}); err != nil {
		t.Fatal(err)
	}
	if got := Reserved(); got["2Mi"] != 512 || got["1Gi"] != 2 {
		t.Fatalf("reserved %v", got)
	}
	if err := Reserve(map[string]int64{"16Gi": 1}); err == nil || !strings.Contains(err.Error(), "2Mi, 1Gi") {
		t.Fatalf("a size the kernel lacks: %v", err)
	}
	if err := Check(map[string]int64{"2Mi": -1}); err == nil {
		t.Fatal("a negative count passed")
	}
}

func TestMerge(t *testing.T) {
	got := Merge(map[string]int64{"2Mi": 128, "1Gi": 1}, map[string]int64{"1Gi": 4})
	if got["2Mi"] != 128 || got["1Gi"] != 4 || len(got) != 2 {
		t.Fatalf("merged %v", got)
	}
}
