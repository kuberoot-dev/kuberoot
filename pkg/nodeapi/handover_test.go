package nodeapi

import (
	"context"
	"testing"

	"github.com/containerd/nri/pkg/api"

	"github.com/kuberoot-dev/kuberoot/pkg/rt"
)

func ctr(id, pod, name, cpus string) *api.Container {
	return &api.Container{Id: id, PodSandboxId: pod, Name: name,
		Linux: &api.LinuxContainer{Resources: &api.LinuxResources{Cpu: &api.LinuxCPU{Cpus: cpus}}}}
}

func TestCPUHandoverNarrowsTheSharedPoolAsTheProbeIsCreated(t *testing.T) {
	p := newCPUHandover()
	state := rt.CPUManagerState{PolicyName: "static", DefaultCPUSet: "0-3"}
	p.readState = func() (rt.CPUManagerState, error) { return state, nil }
	pods := []*api.PodSandbox{{Id: "s-fio", Uid: "fio-uid"}, {Id: "s-probe", Uid: "probe-uid"}}
	if u, _ := p.Synchronize(context.Background(), pods, []*api.Container{ctr("fio", "s-fio", "fio", "2-3")}); len(u) != 0 {
		t.Fatalf("nothing was given out yet, but %d updates", len(u))
	}

	// The kubelet gives CPU 2 to the probe: the pool it records shrinks
	// before the probe's container is created.
	state = rt.CPUManagerState{PolicyName: "static", DefaultCPUSet: "0-1,3",
		Entries: map[string]map[string]string{"probe-uid": {"ct": "2"}}}
	_, u, err := p.CreateContainer(context.Background(), pods[1], ctr("ct", "s-probe", "ct", "2"))
	if err != nil || len(u) != 1 {
		t.Fatalf("updates %v, %v", u, err)
	}
	if u[0].GetContainerId() != "fio" || u[0].GetLinux().GetResources().GetCpu().GetCpus() != "3" || !u[0].GetIgnoreFailure() {
		t.Fatalf("update %v", u[0])
	}

	// Already narrowed: the next container brings no update.
	_, u, _ = p.CreateContainer(context.Background(), pods[0], ctr("side", "s-fio", "side", "3"))
	if len(u) != 0 {
		t.Fatalf("narrowed twice: %v", u)
	}
	if err := p.RemoveContainer(context.Background(), nil, ctr("fio", "s-fio", "fio", "")); err != nil || len(p.containers) != 2 {
		t.Fatalf("remove: %v, %d left", err, len(p.containers))
	}
}
