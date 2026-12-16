package nodeapi

import (
	"context"
	"sync"
	"time"

	"github.com/containerd/nri/pkg/api"
	"github.com/containerd/nri/pkg/stub"
	"k8s.io/klog/v2"

	"github.com/kuberoot-dev/kuberoot/pkg/rt"
)

// cpuHandover is an NRI plugin of containerd: as a container is created,
// it narrows the containers of the kubelet's shared pool to the pool the
// kubelet has just recorded, so they leave CPUs given to the new container
// before it starts instead of at the CPU manager's next reconcile
// (rt.Handover).
type cpuHandover struct {
	mu         sync.Mutex
	containers map[string]rt.RunningContainer
	pods       map[string]string // pod sandbox ID to pod UID
	readState  func() (rt.CPUManagerState, error)
}

func newCPUHandover() *cpuHandover {
	return &cpuHandover{containers: map[string]rt.RunningContainer{}, pods: map[string]string{}, readState: rt.ReadCPUManagerState}
}

// runCPUHandover keeps the plugin connected to containerd, reconnecting
// when containerd restarts.
func runCPUHandover(ctx context.Context) {
	for ctx.Err() == nil {
		p := newCPUHandover()
		s, err := stub.New(p, stub.WithPluginName("kuberoot-cpu-handover"), stub.WithPluginIdx("10"))
		if err == nil {
			err = s.Run(ctx)
		}
		if ctx.Err() != nil {
			return
		}
		klog.Warningf("cpu handover: %v; reconnecting", err)
		select {
		case <-ctx.Done():
		case <-time.After(5 * time.Second):
		}
	}
}

func cpusOf(c *api.Container) string {
	if r := c.GetLinux().GetResources().GetCpu(); r != nil {
		return r.GetCpus()
	}
	return ""
}

func (p *cpuHandover) track(pod *api.PodSandbox, c *api.Container) {
	if pod != nil {
		p.pods[pod.GetId()] = pod.GetUid()
	}
	p.containers[c.GetId()] = rt.RunningContainer{ID: c.GetId(), PodUID: p.pods[c.GetPodSandboxId()], Name: c.GetName(), CPUs: cpusOf(c)}
}

// updates narrows the shared pool, leaving out the container being created,
// whose cpuset the kubelet set itself.
func (p *cpuHandover) updates(except string) []*api.ContainerUpdate {
	st, err := p.readState()
	if err != nil {
		klog.V(2).Infof("cpu handover: no CPU manager state: %v", err)
		return nil
	}
	var running []rt.RunningContainer
	for id, c := range p.containers {
		if id != except {
			running = append(running, c)
		}
	}
	var out []*api.ContainerUpdate
	for id, cpus := range rt.Handover(st, running) {
		u := &api.ContainerUpdate{ContainerId: id, IgnoreFailure: true}
		u.SetLinuxCPUSetCPUs(cpus)
		out = append(out, u)
		c := p.containers[id]
		c.CPUs = cpus
		p.containers[id] = c
		klog.Infof("cpu handover: container %s of pod %s narrowed to CPUs %s", c.Name, c.PodUID, cpus)
	}
	return out
}

func (p *cpuHandover) Synchronize(_ context.Context, pods []*api.PodSandbox, containers []*api.Container) ([]*api.ContainerUpdate, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, pod := range pods {
		p.pods[pod.GetId()] = pod.GetUid()
	}
	for _, c := range containers {
		p.track(nil, c)
	}
	return p.updates(""), nil
}

func (p *cpuHandover) CreateContainer(_ context.Context, pod *api.PodSandbox, c *api.Container) (*api.ContainerAdjustment, []*api.ContainerUpdate, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.track(pod, c)
	return nil, p.updates(c.GetId()), nil
}

func (p *cpuHandover) PostUpdateContainer(_ context.Context, pod *api.PodSandbox, c *api.Container) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.track(pod, c)
	return nil
}

func (p *cpuHandover) RemoveContainer(_ context.Context, _ *api.PodSandbox, c *api.Container) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.containers, c.GetId())
	return nil
}

func (p *cpuHandover) RemovePodSandbox(_ context.Context, pod *api.PodSandbox) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.pods, pod.GetId())
	return nil
}
