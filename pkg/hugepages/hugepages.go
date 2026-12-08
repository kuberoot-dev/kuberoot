// Package hugepages reserves the kernel's huge pages, which pods ask for as
// hugepages-2Mi or hugepages-1Gi. The kubelet counts the pages reserved
// when it starts, so they are reserved at boot, before it does, when
// memory is least fragmented.
package hugepages

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

// SysDir holds a directory per page size the kernel supports,
// hugepages-<size>kB, with the number of pages reserved in nr_hugepages.
var SysDir = "/sys/kernel/mm/hugepages"

var units = []struct {
	suffix string
	kib    int64
}{{"Gi", 1 << 20}, {"Mi", 1 << 10}, {"Ki", 1}}

// SizeKiB reads a page size as Kubernetes names it, 2Mi or 1Gi.
func SizeKiB(size string) (int64, error) {
	for _, u := range units {
		if n, ok := strings.CutSuffix(size, u.suffix); ok {
			v, err := strconv.ParseInt(n, 10, 64)
			if err != nil || v <= 0 {
				break
			}
			return v * u.kib, nil
		}
	}
	return 0, fmt.Errorf("huge page size %q: a size like 2Mi or 1Gi", size)
}

// SizeName names a page size of kib KiB as Kubernetes does: 2Mi, 1Gi.
func SizeName(kib int64) string {
	for _, u := range units {
		if kib%u.kib == 0 {
			return strconv.FormatInt(kib/u.kib, 10) + u.suffix
		}
	}
	return strconv.FormatInt(kib, 10) + "Ki"
}

func dir(kib int64) string {
	return filepath.Join(SysDir, fmt.Sprintf("hugepages-%dkB", kib))
}

// Check refuses sizes the kernel does not have, and negative counts.
func Check(want map[string]int64) error {
	for size, n := range want {
		kib, err := SizeKiB(size)
		if err != nil {
			return err
		}
		if n < 0 {
			return fmt.Errorf("huge pages of %s: a count of 0 or more", size)
		}
		if _, err := os.Stat(dir(kib)); err != nil {
			return fmt.Errorf("huge pages of %s: the kernel has none of that size (it has %s)", size, strings.Join(Sizes(), ", "))
		}
	}
	return nil
}

// Sizes are the page sizes the kernel supports.
func Sizes() []string {
	entries, _ := os.ReadDir(SysDir)
	var kibs []int64
	for _, e := range entries {
		n, ok := strings.CutPrefix(e.Name(), "hugepages-")
		if !ok {
			continue
		}
		if kib, err := strconv.ParseInt(strings.TrimSuffix(n, "kB"), 10, 64); err == nil {
			kibs = append(kibs, kib)
		}
	}
	sort.Slice(kibs, func(i, j int) bool { return kibs[i] < kibs[j] })
	var out []string
	for _, k := range kibs {
		out = append(out, SizeName(k))
	}
	return out
}

// Reserved are the pages reserved now, per size the kernel supports.
func Reserved() map[string]int64 {
	out := map[string]int64{}
	for _, size := range Sizes() {
		kib, _ := SizeKiB(size)
		raw, err := os.ReadFile(filepath.Join(dir(kib), "nr_hugepages"))
		if err != nil {
			continue
		}
		if n, err := strconv.ParseInt(strings.TrimSpace(string(raw)), 10, 64); err == nil {
			out[size] = n
		}
	}
	return out
}

// Reserve sets the number of pages of each size, spread by the kernel over
// the NUMA nodes. The kernel reserves what free memory allows: fewer pages
// than asked for are an error that says how many it found.
func Reserve(want map[string]int64) error {
	if err := Check(want); err != nil {
		return err
	}
	sizes := make([]string, 0, len(want))
	for s := range want {
		sizes = append(sizes, s)
	}
	// The largest first: they need the longest runs of free memory.
	sort.Slice(sizes, func(i, j int) bool {
		a, _ := SizeKiB(sizes[i])
		b, _ := SizeKiB(sizes[j])
		return a > b
	})
	var short []string
	for _, size := range sizes {
		kib, _ := SizeKiB(size)
		file := filepath.Join(dir(kib), "nr_hugepages")
		if err := os.WriteFile(file, []byte(strconv.FormatInt(want[size], 10)), 0o644); err != nil {
			return fmt.Errorf("huge pages of %s: %w", size, err)
		}
		raw, err := os.ReadFile(file)
		if err != nil {
			return fmt.Errorf("huge pages of %s: %w", size, err)
		}
		if got, _ := strconv.ParseInt(strings.TrimSpace(string(raw)), 10, 64); got < want[size] {
			short = append(short, fmt.Sprintf("%d of %d pages of %s", got, want[size], size))
		}
	}
	if len(short) > 0 {
		return fmt.Errorf("the kernel reserved only %s: not enough free memory", strings.Join(short, ", "))
	}
	return nil
}

// Merge lays node over base: a size the node names takes its count.
func Merge(base, node map[string]int64) map[string]int64 {
	out := map[string]int64{}
	for s, n := range base {
		out[s] = n
	}
	for s, n := range node {
		out[s] = n
	}
	return out
}
