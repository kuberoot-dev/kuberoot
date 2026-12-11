package nodeapi

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apiserver/pkg/registry/rest"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
	"github.com/kuberoot-dev/kuberoot/pkg/rt"
)

// fakeCyclictest writes a one-thread report wherever --json= points.
const fakeCyclictest = `#!/bin/sh
for a in "$@"; do case $a in --json=*) out=${a#--json=};; esac; done
printf '{"thread":{"0":{"histogram":{"4":99,"9":1},"cycles":100,"min":3,"max":9,"avg":4.1,"cpu":2}}}' > "$out"
`

func TestLatencyTestsRunInOrder(t *testing.T) {
	dir := t.TempDir()
	cgroupRootForTest(t, dir)
	rt.Cyclictest = filepath.Join(dir, "cyclictest")
	if err := os.WriteFile(rt.Cyclictest, []byte(fakeCyclictest), 0o755); err != nil {
		t.Fatal(err)
	}
	l := newLatencyTests(filepath.Join(dir, "tests"))
	st := latencyStorage{l}
	for _, n := range []string{"second", "first", "strict"} {
		spec := node.LatencyTestSpec{CPUs: "2", DurationSeconds: 1}
		if n == "strict" {
			// The fake measures 9us at most.
			spec.MaxLatencyMicroseconds = 5
		}
		if _, err := st.Create(context.Background(), &node.LatencyTest{ObjectMeta: metav1.ObjectMeta{Name: n},
			Spec: spec}, nil, nil); err != nil {
			t.Fatal(err)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if _, err := st.Create(context.Background(), &node.LatencyTest{ObjectMeta: metav1.ObjectMeta{Name: "bad"},
		Spec: node.LatencyTestSpec{Priority: 200}}, nil, nil); err == nil {
		t.Fatal("a priority of 200 was taken")
	}
	if name, _, _ := l.next(); name != "second" {
		t.Fatalf("next is %q, not the oldest", name)
	}
	// A test that was running when the node went down failed.
	r, _ := l.load("first")
	r.Status.Phase = "Running"
	_ = l.save("first", r)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go l.run(ctx)
	deadline := time.Now().Add(5 * time.Second)
	for {
		obj, _ := st.Get(context.Background(), "second", nil)
		if obj.(*node.LatencyTest).Status.Phase == "Succeeded" || time.Now().After(deadline) {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	obj, _ := st.Get(context.Background(), "second", nil)
	got := obj.(*node.LatencyTest).Status
	if got.Phase != "Succeeded" || got.MaxMicroseconds != 9 || got.P99Microseconds != 4 || got.FinishedAt == nil {
		t.Fatalf("second: %+v", got)
	}
	if obj, _ := st.Get(context.Background(), "first", nil); obj.(*node.LatencyTest).Status.Phase != "Failed" {
		t.Fatalf("an interrupted test: %+v", obj.(*node.LatencyTest).Status)
	}
	// A test over its limit fails and keeps its results.
	for {
		obj, _ := st.Get(context.Background(), "strict", nil)
		if p := obj.(*node.LatencyTest).Status.Phase; p == "Failed" || p == "Succeeded" || time.Now().After(deadline) {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	obj, _ = st.Get(context.Background(), "strict", nil)
	if s := obj.(*node.LatencyTest).Status; s.Phase != "Failed" || s.MaxMicroseconds != 9 || len(s.OverLimitCPUs) != 1 || s.OverLimitCPUs[0] != 2 {
		t.Fatalf("over its limit: %+v", s)
	}
	if _, _, err := st.Delete(context.Background(), "second", nil, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Get(context.Background(), "second", nil); err == nil {
		t.Fatal("a deleted test is still there")
	}
}

// slowCyclictest measures until it is interrupted, or for its duration,
// and writes its report either way, as cyclictest does on SIGINT.
const slowCyclictest = `#!/bin/sh
for a in "$@"; do case $a in --json=*) out=${a#--json=};; --duration=*) d=${a#--duration=};; esac; done
report() { printf '{"thread":{"0":{"histogram":{"4":99,"9":1},"cycles":100,"min":3,"max":9,"avg":4.0,"cpu":2}}}' > "$out"; exit 0; }
trap report INT
sleep "$d" & wait
report
`

func waitPhase(t *testing.T, st latencyStorage, name string, done func(node.LatencyTestStatus) bool) node.LatencyTestStatus {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		obj, err := st.Get(context.Background(), name, nil)
		if err == nil && done(obj.(*node.LatencyTest).Status) {
			return obj.(*node.LatencyTest).Status
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s: %+v, %v", name, obj, err)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestLatencyTestsKeepWhatTheyMeasured(t *testing.T) {
	dir := t.TempDir()
	cgroupRootForTest(t, dir)
	rt.Cyclictest = filepath.Join(dir, "cyclictest")
	if err := os.WriteFile(rt.Cyclictest, []byte(slowCyclictest), 0o755); err != nil {
		t.Fatal(err)
	}
	chunk := rt.ChunkSeconds
	rt.ChunkSeconds = 1
	defer func() { rt.ChunkSeconds = chunk }()
	l := newLatencyTests(filepath.Join(dir, "tests"))
	st := latencyStorage{l}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go l.run(ctx)

	// Three chunks of a second add up to the test's results.
	if _, err := st.Create(ctx, &node.LatencyTest{ObjectMeta: metav1.ObjectMeta{Name: "three"},
		Spec: node.LatencyTestSpec{CPUs: "2", DurationSeconds: 3}}, nil, nil); err != nil {
		t.Fatal(err)
	}
	s := waitPhase(t, st, "three", func(s node.LatencyTestStatus) bool { return s.Phase == "Succeeded" })
	if s.MeasuredSeconds != 3 || s.Partial || len(s.CPUs) != 1 || s.CPUs[0].Samples != 300 || s.MaxMicroseconds != 9 || s.P99Microseconds != 4 {
		t.Fatalf("three chunks: %+v", s)
	}

	// A day-long test stopped after its first chunk keeps it, marked partial.
	if _, err := st.Create(ctx, &node.LatencyTest{ObjectMeta: metav1.ObjectMeta{Name: "day"},
		Spec: node.LatencyTestSpec{CPUs: "2", DurationSeconds: 86400, MaxLatencyMicroseconds: 50}}, nil, nil); err != nil {
		t.Fatal(err)
	}
	waitPhase(t, st, "day", func(s node.LatencyTestStatus) bool { return s.MeasuredSeconds >= 1 })
	obj, _ := st.Get(ctx, "day", nil)
	stop := obj.(*node.LatencyTest).DeepCopy()
	stop.Spec.Stop = true
	if _, _, err := st.Update(ctx, "day", rest.DefaultUpdatedObjectInfo(stop), nil, nil, false, nil); err != nil {
		t.Fatal(err)
	}
	s = waitPhase(t, st, "day", func(s node.LatencyTestStatus) bool { return s.Phase == "Stopped" || s.Phase == "Failed" })
	if s.Phase != "Stopped" || !s.Partial || s.MeasuredSeconds < 1 || s.CPUs[0].Samples < 100 || s.FinishedAt == nil {
		t.Fatalf("stopped: %+v", s)
	}
	// Nothing else about a test changes.
	other := obj.(*node.LatencyTest).DeepCopy()
	other.Spec.DurationSeconds = 10
	if _, _, err := st.Update(ctx, "day", rest.DefaultUpdatedObjectInfo(other), nil, nil, false, nil); err == nil {
		t.Fatal("a test's duration changed")
	}

	// A test the node was running when it went down keeps its chunks.
	r := latencyRecord{Created: time.Now(), Spec: rt.Defaults(node.LatencyTestSpec{DurationSeconds: 600}),
		Status: node.LatencyTestStatus{Phase: "Running", MeasuredSeconds: 300, MaxMicroseconds: 9}}
	if err := l.save("cut", r); err != nil {
		t.Fatal(err)
	}
	cancel()
	l2 := newLatencyTests(l.dir)
	ctx2, cancel2 := context.WithCancel(context.Background())
	defer cancel2()
	go l2.run(ctx2)
	s = waitPhase(t, latencyStorage{l2}, "cut", func(s node.LatencyTestStatus) bool { return s.Phase == "Failed" })
	if !s.Partial || s.MaxMicroseconds != 9 || !strings.Contains(s.Message, "after 300s of 600s") {
		t.Fatalf("cut short: %+v", s)
	}
}

// cgroupRootForTest points the measurements at a directory that is not a
// cgroup hierarchy, so the fake cyclictest runs where the test does.
func cgroupRootForTest(t *testing.T, dir string) {
	t.Helper()
	old := rt.CgroupRoot
	rt.CgroupRoot = dir
	t.Cleanup(func() { rt.CgroupRoot = old })
}
