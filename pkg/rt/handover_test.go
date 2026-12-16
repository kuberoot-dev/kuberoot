package rt

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestHandoverNarrowsTheSharedPool(t *testing.T) {
	// CPU 2 was just given to the probe; the pool the kubelet recorded is
	// 0-1 (reserved, strict) and 3.
	st := CPUManagerState{
		PolicyName:    "static",
		DefaultCPUSet: "0-1,3",
		Entries:       map[string]map[string]string{"probe-uid": {"ct": "2"}},
	}
	running := []RunningContainer{
		{ID: "fio", PodUID: "fio-uid", Name: "fio", CPUs: "2-3"},
		{ID: "load", PodUID: "load-uid", Name: "load", CPUs: "2-3"},
		{ID: "ct", PodUID: "probe-uid", Name: "ct", CPUs: "2"},
		{ID: "moved", PodUID: "m-uid", Name: "m", CPUs: "3"},
		{ID: "unpinned", PodUID: "u-uid", Name: "u", CPUs: ""},
	}
	got := Handover(st, running)
	want := map[string]string{"fio": "3", "load": "3"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("handover gave %v, want %v", got, want)
	}
}

func TestHandoverLeavesAContainerWithNoCPU(t *testing.T) {
	st := CPUManagerState{PolicyName: "static", DefaultCPUSet: "0-1",
		Entries: map[string]map[string]string{"a": {"x": "2-3"}}}
	if got := Handover(st, []RunningContainer{{ID: "s", PodUID: "b", Name: "y", CPUs: "2-3"}}); len(got) != 0 {
		t.Fatalf("a container that would keep no CPU was narrowed: %v", got)
	}
}

func TestHandoverOnlyUnderTheStaticPolicy(t *testing.T) {
	st := CPUManagerState{PolicyName: "none", DefaultCPUSet: "0-1"}
	if got := Handover(st, []RunningContainer{{ID: "s", CPUs: "0-3"}}); got != nil {
		t.Fatalf("handover without the static policy: %v", got)
	}
}

func TestReadCPUManagerState(t *testing.T) {
	old := KubeletCPUManagerState
	t.Cleanup(func() { KubeletCPUManagerState = old })
	KubeletCPUManagerState = filepath.Join(t.TempDir(), "cpu_manager_state")
	raw := `{"policyName":"static","defaultCpuSet":"0-1,3","entries":{"u":{"ct":"2"}},"checksum":1}`
	if err := os.WriteFile(KubeletCPUManagerState, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	st, err := ReadCPUManagerState()
	if err != nil || st.DefaultCPUSet != "0-1,3" || st.Entries["u"]["ct"] != "2" {
		t.Fatalf("read %+v, %v", st, err)
	}
}
