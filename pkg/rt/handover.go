package rt

import (
	"encoding/json"
	"os"
)

// When the kubelet's static CPU manager gives CPUs to a container, it records
// the new, smaller shared pool at once, but the containers already running in
// the shared pool keep the given CPUs until the CPU manager next reconciles.
// Until then they run beside the real-time container on its CPUs, and the
// disk writes they issue there complete with an interrupt on those CPUs.
// Handover closes that window: as the container that gets the CPUs is
// created, the containers of the shared pool are narrowed to the pool the
// kubelet has already recorded, which is where its next reconcile would put
// them anyway.

// KubeletCPUManagerState is where the kubelet's CPU manager keeps the CPUs
// it gave containers.
var KubeletCPUManagerState = "/var/lib/kubelet/cpu_manager_state"

// CPUManagerState is the kubelet's CPU manager checkpoint.
type CPUManagerState struct {
	PolicyName    string                       `json:"policyName"`
	DefaultCPUSet string                       `json:"defaultCpuSet"`
	Entries       map[string]map[string]string `json:"entries"`
}

// ReadCPUManagerState reads the checkpoint at KubeletCPUManagerState.
func ReadCPUManagerState() (CPUManagerState, error) {
	var st CPUManagerState
	raw, err := os.ReadFile(KubeletCPUManagerState)
	if err != nil {
		return st, err
	}
	return st, json.Unmarshal(raw, &st)
}

// RunningContainer is a container as the runtime reports it: its pod, its
// name in the pod and the CPUs of its cpuset.
type RunningContainer struct {
	ID, PodUID, Name, CPUs string
}

// Handover returns the containers of the shared pool that still hold CPUs
// the kubelet has taken out of the pool, each with the CPUs it keeps. A
// container the kubelet gave CPUs of its own is left alone, and so is a
// container that would keep no CPU: the kubelet moves those itself. With a
// policy other than static there is no pool to hand CPUs over from.
func Handover(st CPUManagerState, running []RunningContainer) map[string]string {
	if st.PolicyName != "static" || st.DefaultCPUSet == "" {
		return nil
	}
	pool, err := ParseCPUList(st.DefaultCPUSet)
	if err != nil {
		return nil
	}
	out := map[string]string{}
	for _, c := range running {
		if _, own := st.Entries[c.PodUID][c.Name]; own || c.CPUs == "" {
			continue
		}
		cpus, err := ParseCPUList(c.CPUs)
		if err != nil {
			continue
		}
		keep := Intersect(cpus, pool)
		if len(keep) == 0 || len(keep) == len(cpus) {
			continue
		}
		out[c.ID] = FormatCPUList(keep)
	}
	return out
}
