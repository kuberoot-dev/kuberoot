package main

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func writeISO(t *testing.T, path, label string) {
	t.Helper()
	img := make([]byte, 17*2048)
	d := img[16*2048:]
	d[0] = 1
	copy(d[1:], "CD001")
	for i := 40; i < 72; i++ {
		d[i] = ' '
	}
	copy(d[40:], label)
	if err := os.WriteFile(path, img, 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestFindSeedTakesOnlyTheLabelledDisk(t *testing.T) {
	sys, dev := t.TempDir(), t.TempDir()
	for _, n := range []string{"vda", "vdb", "vdc", "vdd"} {
		if err := os.Mkdir(filepath.Join(sys, n), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(dev, "vda"), []byte("short"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeISO(t, filepath.Join(dev, "vdb"), "cidata")
	if err := os.WriteFile(filepath.Join(dev, "vdd"), make([]byte, 20*2048), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := findSeed(sys, dev, 0); got != "" {
		t.Fatalf("found %s without a settings disk", got)
	}
	writeISO(t, filepath.Join(dev, "vdc"), seedLabel)
	if got, want := findSeed(sys, dev, 0), filepath.Join(dev, "vdc"); got != want {
		t.Fatalf("findSeed = %q, want %q", got, want)
	}
}

func TestParseNodeAndAPINames(t *testing.T) {
	cfg := parseCmdline("kuberoot.node-name=shop-0 kuberoot.api-names=shop.tenant-a.svc,192.0.2.7,")
	if cfg.nodeName != "shop-0" {
		t.Errorf("nodeName = %q", cfg.nodeName)
	}
	if want := []string{"shop.tenant-a.svc", "192.0.2.7"}; !reflect.DeepEqual(cfg.apiNames, want) {
		t.Errorf("apiNames = %q, want %q", cfg.apiNames, want)
	}
	if cfg := parseCmdline("kuberoot.node-name=Not_A_Name"); cfg.nodeName != "" {
		t.Errorf("took the node name %q", cfg.nodeName)
	}
	names, ips := splitSANs(cfg.apiNames)
	if len(names) != 1 || len(ips) != 1 || ips[0].String() != "192.0.2.7" {
		t.Errorf("splitSANs = %v, %v", names, ips)
	}
}
