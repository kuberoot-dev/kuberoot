package rt

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
)

// report is cyclictest 2.11's JSON, as write_stats prints it.
const report2 = `{
  "file_version": 1,
  "cmdline:": "cyclictest --json=/tmp/x.json",
  "rt_test_version:": "2.11",
  "num_threads": 2,
  "resolution_in_ns": 0,
  "thread": {
    "0": {
      "histogram": {
        "2": 9000,
        "3": 900,
        "5": 99,
        "40": 1
      },
      "cycles": 10000,
      "min": 2,
      "max": 40,
      "avg": 2.19,
      "cpu": 3,
      "node": 0
    },
    "1": {
      "histogram": {
        "1": 9998
      },
      "cycles": 10000,
      "min": 1,
      "max": 12000,
      "avg": 3.50,
      "cpu": 2,
      "node": 0
    }
  }
}`

func TestParse(t *testing.T) {
	st, err := Parse([]byte(report2))
	if err != nil {
		t.Fatal(err)
	}
	if len(st.CPUs) != 2 || st.CPUs[0].CPU != 2 || st.CPUs[1].CPU != 3 {
		t.Fatalf("cpus %+v", st.CPUs)
	}
	c3 := st.CPUs[1]
	if c3.MinMicroseconds != 2 || c3.AvgMicroseconds != 2 || c3.MaxMicroseconds != 40 || c3.P99Microseconds != 3 || c3.P9999Microseconds != 5 {
		t.Fatalf("cpu 3: %+v", c3)
	}
	// Two wake-ups past the histogram's end: the 99.99th percentile is one
	// of them, and the maximum stands for it.
	if c2 := st.CPUs[0]; c2.P99Microseconds != 1 || c2.P9999Microseconds != 12000 {
		t.Fatalf("cpu 2: %+v", c2)
	}
	if st.MaxMicroseconds != 12000 || st.P99Microseconds != 3 || st.P9999Microseconds != 12000 {
		t.Fatalf("worst: %+v", st)
	}
	if _, err := Parse([]byte(`{"thread":{}}`)); err == nil {
		t.Fatal("a report with no threads was read")
	}
}

func TestArgsAndDefaults(t *testing.T) {
	s := Defaults(node.LatencyTestSpec{})
	if s.DurationSeconds != 60 || s.Priority != 95 || s.IntervalMicroseconds != 1000 {
		t.Fatalf("defaults %+v", s)
	}
	got := strings.Join(Args(s, "2-3", "/run/x.json"), " ")
	for _, want := range []string{"--affinity=2-3", "--threads", "--priority=95", "--policy=fifo", "--duration=60",
		"--mlockall", "--mainaffinity=0", "--json=/run/x.json", "--histogram=10000"} {
		if !strings.Contains(got, want) {
			t.Errorf("args lack %q: %s", want, got)
		}
	}
}

func TestValidate(t *testing.T) {
	for _, s := range []node.LatencyTestSpec{{DurationSeconds: MaxDurationSeconds + 1}, {DurationSeconds: -1}, {Priority: 120},
		{IntervalMicroseconds: 10}, {CPUs: "3-1"}, {CPUs: "x"}, {MaxLatencyMicroseconds: -5}} {
		if Validate(s) == nil {
			t.Errorf("%+v passed", s)
		}
	}
	if err := Validate(node.LatencyTestSpec{CPUs: "2-3,5", DurationSeconds: 10}); err != nil {
		t.Error(err)
	}
	// A day under load, as published practice qualifies a node, with a limit.
	if err := Validate(node.LatencyTestSpec{DurationSeconds: 24 * 3600, MaxLatencyMicroseconds: 20}); err != nil {
		t.Error(err)
	}
	if got, _ := ParseCPUList("2-3,5"); !slices.Equal(got, []int{2, 3, 5}) {
		t.Errorf("cpu list %v", got)
	}
}

func TestCPUsPrefersTicklessOnes(t *testing.T) {
	dir := t.TempDir()
	NohzFull, Online = filepath.Join(dir, "nohz_full"), filepath.Join(dir, "online")
	if err := os.WriteFile(Online, []byte("0-3\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := CPUs(node.LatencyTestSpec{}); got != "0-3" {
		t.Errorf("no tickless CPUs: %q", got)
	}
	if err := os.WriteFile(NohzFull, []byte("2-3\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := CPUs(node.LatencyTestSpec{}); got != "2-3" {
		t.Errorf("tickless CPUs: %q", got)
	}
	if got := CPUs(node.LatencyTestSpec{CPUs: "1"}); got != "1" {
		t.Errorf("asked for CPU 1: %q", got)
	}
}

func TestCPUsKeepsOnlyOnlineTicklessCPUs(t *testing.T) {
	dir := t.TempDir()
	NohzFull, Online = dir+"/nohz_full", dir+"/online"
	if err := os.WriteFile(NohzFull, []byte("2-63\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(Online, []byte("0-3\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := CPUs(node.LatencyTestSpec{}); got != "2-3" {
		t.Fatalf("got %q: CPUs the machine does not have were measured", got)
	}
	if err := os.WriteFile(NohzFull, []byte("\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := CPUs(node.LatencyTestSpec{}); got != "0-3" {
		t.Fatalf("got %q with no tickless CPU", got)
	}
	if got := FormatCPUList([]int{0, 2, 3, 4, 7}); got != "0,2-4,7" {
		t.Fatalf("format: %q", got)
	}
}

func TestValidateDeadlineTest(t *testing.T) {
	if err := Validate(node.LatencyTestSpec{Policy: "deadline"}); err != nil {
		t.Errorf("defaults: %v", err)
	}
	if d := Defaults(node.LatencyTestSpec{Policy: "deadline", IntervalMicroseconds: 500}); d.RuntimeMicroseconds != 50 {
		t.Errorf("runtime %d, want 50", d.RuntimeMicroseconds)
	}
	if err := Validate(node.LatencyTestSpec{Policy: "deadline", RuntimeMicroseconds: 2000}); err == nil {
		t.Error("runtime longer than the interval was accepted")
	}
	if err := Validate(node.LatencyTestSpec{Policy: "edf"}); err == nil {
		t.Error("unknown policy was accepted")
	}
}

func TestJudge(t *testing.T) {
	st, err := Parse([]byte(report2))
	if err != nil {
		t.Fatal(err)
	}
	st.Phase = "Succeeded"
	// No limit: the results stand as they are.
	Judge(node.LatencyTestSpec{}, &st)
	if st.Phase != "Succeeded" || st.OverLimitCPUs != nil {
		t.Fatalf("without a limit: %s %v", st.Phase, st.OverLimitCPUs)
	}
	// CPU 2 woke its thread 12000us late, CPU 3 40us: a limit of 50us fails
	// the test on CPU 2 only.
	Judge(node.LatencyTestSpec{MaxLatencyMicroseconds: 50}, &st)
	if st.Phase != "Failed" || !slices.Equal(st.OverLimitCPUs, []int32{2}) ||
		!strings.Contains(st.Message, "12000us") || !strings.Contains(st.Message, "CPUs 2") {
		t.Fatalf("limit 50us: %s %v %q", st.Phase, st.OverLimitCPUs, st.Message)
	}
	st.Phase, st.Message = "Succeeded", ""
	Judge(node.LatencyTestSpec{MaxLatencyMicroseconds: 12000}, &st)
	if st.Phase != "Succeeded" || st.OverLimitCPUs != nil {
		t.Fatalf("a wake-up as late as the limit failed the test: %s %v", st.Phase, st.OverLimitCPUs)
	}
}

// Chunks add up: the histograms merge, the mean weighs each chunk by its
// samples, and the percentiles come from the merged histogram.
func TestMergeChunks(t *testing.T) {
	a := []Tally{{CPU: 2, Samples: 100, Min: 2, Max: 9, Sum: 300, Histogram: map[string]int64{"2": 50, "4": 49, "9": 1}}}
	b := []Tally{{CPU: 2, Samples: 100, Min: 1, Max: 30, Sum: 500, Histogram: map[string]int64{"1": 10, "5": 89, "30": 1}},
		{CPU: 3, Samples: 10, Min: 3, Max: 3, Sum: 30, Histogram: map[string]int64{"3": 10}}}
	got := Merge(Merge(nil, a), b)
	if len(got) != 2 || got[0].CPU != 2 || got[0].Samples != 200 || got[0].Min != 1 || got[0].Max != 30 || got[0].Histogram["2"] != 50 || got[0].Histogram["5"] != 89 {
		t.Fatalf("merged %+v", got)
	}
	st := Results(got)
	c := st.CPUs[0]
	// 200 samples: the 198th latest is in the 5us bucket, the 99.99th is the 30us one.
	if c.AvgMicroseconds != 4 || c.P99Microseconds != 5 || c.P9999Microseconds != 30 || st.MaxMicroseconds != 30 {
		t.Fatalf("results %+v, worst %d", c, st.MaxMicroseconds)
	}
}
