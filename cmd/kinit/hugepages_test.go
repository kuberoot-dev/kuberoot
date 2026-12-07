package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestNodeHugePages(t *testing.T) {
	osConfigFile = filepath.Join(t.TempDir(), "osconfig.json")
	if got := nodeHugePages(map[string]int64{"2Mi": 64}); got["2Mi"] != 64 || len(got) != 1 {
		t.Fatalf("without a node setting: %v", got)
	}
	if err := os.WriteFile(osConfigFile, []byte(`{"sysctls":{"vm.swappiness":"10"},"hugePages":{"1Gi":2,"2Mi":512}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := nodeHugePages(map[string]int64{"2Mi": 64}); got["2Mi"] != 512 || got["1Gi"] != 2 {
		t.Fatalf("the node's own over the distribution's: %v", got)
	}
}
