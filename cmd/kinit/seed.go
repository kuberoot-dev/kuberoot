package main

import (
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/sys/unix"

	"github.com/kuberoot-dev/kuberoot/pkg/installer"
)

// A settings disk gives a live system what mkimage would otherwise write onto
// media of its own (--args and --trust), so many machines can boot one image:
// a small ISO 9660 disk labelled seedLabel with the files
//
//	args            kernel arguments, added to the command line
//	serving-ca.crt  the trust of mkimage --trust, as files of the same names
//	serving-ca.key
//	admin-ca.crt
//
// KubeVirt makes such a disk from a Secret (volumeLabel). It is read only by a
// system that runs from boot media, never by an installed one: whoever can
// plug a disk into a node must not get to administer it that way. The
// installation carries the settings over.
const (
	seedLabel = "KUBEROOT-SEED"
	seedDir   = "/run/kuberoot/seed"
)

// seedWait: the disk may show up a little later than the boot media.
const seedWait = 2 * time.Second

func loadSeed() error {
	if !isMountpoint(installer.MediaDir) {
		return nil
	}
	dev := findSeed("/sys/block", "/dev", seedWait)
	if dev == "" {
		return nil
	}
	if err := os.MkdirAll(seedDir, 0o700); err != nil {
		return err
	}
	if err := unix.Mount(dev, seedDir, "iso9660", unix.MS_RDONLY|unix.MS_NOSUID|unix.MS_NODEV|unix.MS_NOEXEC, ""); err != nil {
		return fmt.Errorf("mount %s: %w", dev, err)
	}
	args, err := os.ReadFile(filepath.Join(seedDir, "args"))
	if errors.Is(err, os.ErrNotExist) {
		log.Printf("settings disk %s", dev)
		return nil
	}
	if err != nil {
		return err
	}
	line := strings.Join(strings.Fields(string(args)), " ")
	log.Printf("settings disk %s: %s", dev, line)
	return os.WriteFile(installer.SeedArgsFile, []byte(line+"\n"), 0o600)
}

// findSeed looks for a whole disk with the settings disk's volume label.
func findSeed(sysBlock, devDir string, wait time.Duration) string {
	for deadline := time.Now().Add(wait); ; time.Sleep(200 * time.Millisecond) {
		entries, _ := os.ReadDir(sysBlock)
		for _, e := range entries {
			dev := filepath.Join(devDir, e.Name())
			if isoLabel(dev) == seedLabel {
				return dev
			}
		}
		if time.Now().After(deadline) {
			return ""
		}
	}
}

// isoLabel is the volume label of an ISO 9660 filesystem on dev, or empty.
func isoLabel(dev string) string {
	const primaryDescriptor = 16 * 2048
	f, err := os.Open(dev)
	if err != nil {
		return ""
	}
	defer f.Close()
	d := make([]byte, 72)
	if _, err := io.ReadFull(io.NewSectionReader(f, primaryDescriptor, int64(len(d))), d); err != nil {
		return ""
	}
	if d[0] != 1 || string(d[1:6]) != "CD001" {
		return ""
	}
	return strings.TrimSpace(string(d[40:72]))
}

// trustDir is where the node's trust comes from: the settings disk if it
// brings one, the boot media otherwise.
func trustDir() string {
	if _, err := os.Stat(filepath.Join(seedDir, "admin-ca.crt")); err == nil {
		return seedDir
	}
	return mediaTrustDir
}
