package rt

import (
	"math"
	"sort"
	"strconv"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
)

// ChunkSeconds is how long a test measures at a time: after each chunk
// what it measured is added to its results, so a test stopped, failed or
// cut short by a restart keeps all but the chunk it was in.
var ChunkSeconds int32 = 300

// Tally is what a test measured on one CPU so far, in a form that adds up
// over its chunks: the histogram in microseconds up to
// HistogramMicroseconds, and the sum for the mean.
type Tally struct {
	CPU       int32            `json:"cpu"`
	Samples   int64            `json:"samples"`
	Min       int64            `json:"min"`
	Max       int64            `json:"max"`
	Sum       float64          `json:"sum"`
	Histogram map[string]int64 `json:"histogram,omitempty"`
}

// Merge adds what a chunk measured to the tallies so far, CPU by CPU.
func Merge(sofar, chunk []Tally) []Tally {
	by := map[int32]int{}
	for i, t := range sofar {
		by[t.CPU] = i
	}
	for _, c := range chunk {
		if c.Samples == 0 {
			continue
		}
		i, ok := by[c.CPU]
		if !ok {
			sofar = append(sofar, Tally{CPU: c.CPU, Min: c.Min, Histogram: map[string]int64{}})
			i = len(sofar) - 1
			by[c.CPU] = i
		}
		t := &sofar[i]
		if t.Samples == 0 || c.Min < t.Min {
			t.Min = c.Min
		}
		t.Max = max(t.Max, c.Max)
		t.Samples += c.Samples
		t.Sum += c.Sum
		if t.Histogram == nil {
			t.Histogram = map[string]int64{}
		}
		for k, n := range c.Histogram {
			t.Histogram[k] += n
		}
	}
	sort.Slice(sofar, func(i, j int) bool { return sofar[i].CPU < sofar[j].CPU })
	return sofar
}

// Results are the tallies as a test's status reports them: per CPU the
// least, mean and most latency and the 99th and 99.99th percentiles, then
// the worst of each over the CPUs.
func Results(tallies []Tally) node.LatencyTestStatus {
	var st node.LatencyTestStatus
	for _, t := range tallies {
		c := node.CPULatency{CPU: t.CPU, Samples: t.Samples, MinMicroseconds: t.Min, MaxMicroseconds: t.Max}
		if t.Samples > 0 {
			c.AvgMicroseconds = int64(math.Round(t.Sum / float64(t.Samples)))
		}
		c.P99Microseconds = percentile(t.Histogram, t.Samples, t.Max, 0.99)
		c.P9999Microseconds = percentile(t.Histogram, t.Samples, t.Max, 0.9999)
		st.CPUs = append(st.CPUs, c)
		st.MaxMicroseconds = max(st.MaxMicroseconds, c.MaxMicroseconds)
		st.P99Microseconds = max(st.P99Microseconds, c.P99Microseconds)
		st.P9999Microseconds = max(st.P9999Microseconds, c.P9999Microseconds)
	}
	return st
}

// histogramOf turns a probe's histogram, indexed by microseconds, into a
// tally's.
func histogramOf(hist []int64) map[string]int64 {
	m := map[string]int64{}
	for us, n := range hist {
		if n > 0 {
			m[strconv.Itoa(us)] = n
		}
	}
	return m
}
