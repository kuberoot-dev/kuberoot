package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// mkfs makes a real ext4 image, so the test checks the layout and checksum
// against e2fsprogs rather than against this package's own idea of them.
func mkfs(t *testing.T, args ...string) string {
	t.Helper()
	if _, err := exec.LookPath("mkfs.ext4"); err != nil {
		t.Skip("mkfs.ext4 not installed")
	}
	img := filepath.Join(t.TempDir(), "state.img")
	if err := os.WriteFile(img, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(img, 256<<20); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("mkfs.ext4", append(append([]string{"-q", "-F"}, args...), img)...).CombinedOutput()
	if err != nil {
		t.Fatalf("mkfs.ext4: %v: %s", err, out)
	}
	return img
}

func reservedBlocks(t *testing.T, img string) string {
	t.Helper()
	out, err := exec.Command("dumpe2fs", "-h", img).CombinedOutput()
	if err != nil {
		t.Skipf("dumpe2fs: %v", err)
	}
	for _, line := range strings.Split(string(out), "\n") {
		if v, ok := strings.CutPrefix(line, "Reserved block count:"); ok {
			return strings.TrimSpace(v)
		}
	}
	t.Fatalf("no reserved block count in dumpe2fs output")
	return ""
}

func TestClearRootReserve(t *testing.T) {
	for name, args := range map[string][]string{
		"default":          nil,
		"64bit":            {"-O", "64bit"},
		"no metadata_csum": {"-O", "^metadata_csum"},
	} {
		t.Run(name, func(t *testing.T) {
			img := mkfs(t, args...)
			if reservedBlocks(t, img) == "0" {
				t.Fatal("mkfs.ext4 reserved nothing; the test proves nothing")
			}
			changed, err := clearRootReserve(img)
			if err != nil || !changed {
				t.Fatalf("clearRootReserve = %v, %v", changed, err)
			}
			if got := reservedBlocks(t, img); got != "0" {
				t.Fatalf("reserved blocks after clearing: %s", got)
			}
			if out, err := exec.Command("e2fsck", "-fn", img).CombinedOutput(); err != nil {
				t.Fatalf("e2fsck after clearing: %v: %s", err, out)
			}
			changed, err = clearRootReserve(img)
			if err != nil || changed {
				t.Fatalf("second clearRootReserve = %v, %v; want no change", changed, err)
			}
		})
	}
}

func TestZeroRootReserveRejectsBadChecksum(t *testing.T) {
	img := mkfs(t)
	sb := make([]byte, superblockSize)
	f, err := os.Open(img)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.ReadAt(sb, superblockOffset); err != nil {
		t.Fatal(err)
	}
	sb[sbRBlocksCountLo] ^= 1
	if _, err := zeroRootReserve(sb); err == nil {
		t.Fatal("a superblock with a wrong checksum was rewritten")
	}
}

func TestZeroRootReserveRejectsNonExt4(t *testing.T) {
	if _, err := zeroRootReserve(make([]byte, superblockSize)); err == nil {
		t.Fatal("zeros were taken for an ext4 superblock")
	}
}
