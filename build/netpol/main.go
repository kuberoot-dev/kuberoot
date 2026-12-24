// Command kuberoot-netpol enforces Kubernetes NetworkPolicies on a node of
// the bridge pod network. It is the kube-network-policies engine of SIG
// Network, run as a service of the node instead of a pod: no image to pull,
// and it is there before the first pod.
//
// kinit loads a ruleset (cmd/kinit/networkpolicy.go) that holds the first
// packet of every connection from or to a pod in an nfqueue, and this
// program answers. Nothing else accepts those packets, so while it is not
// running new connections of pods are dropped, not let through.
//
// Two things differ from upstream's own command:
//
//   - a packet of an address in this node's pod subnet that belongs to no
//     known pod is dropped. Upstream accepts it, since no policy selects an
//     unknown pod: a window at every restart and reconnection;
//   - it ends without removing its rules. Upstream removes them on SIGTERM
//     unless it was told to fail open, and pods would then be unprotected.
package main

import (
	"context"
	"flag"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"

	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/informers"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/clientcmd"
	"k8s.io/klog/v2"
	"sigs.k8s.io/kube-network-policies/pkg/api"
	"sigs.k8s.io/kube-network-policies/pkg/dataplane"
	"sigs.k8s.io/kube-network-policies/pkg/network"
	"sigs.k8s.io/kube-network-policies/pkg/networkpolicy"
	"sigs.k8s.io/kube-network-policies/pkg/podinfo"
	"sigs.k8s.io/kube-network-policies/pkg/podinfo/nri"
)

// nriSocket is where containerd tells its plugins about pods.
const nriSocket = "/var/run/nri/nri.sock"

func main() {
	kubeconfig := flag.String("kubeconfig", "", "credentials to read pods, namespaces and network policies")
	node := flag.String("node-name", "", "name of this node")
	bridge := flag.String("bridge", "cni0", "the bridge this node's pods are on")
	queue := flag.Int("queue", 98, "the nfqueue the node's ruleset holds connections in")
	klog.InitFlags(nil)
	flag.Parse()
	if err := run(*kubeconfig, *node, *bridge, *queue); err != nil {
		klog.Error(err)
		klog.Flush()
		os.Exit(1)
	}
}

func run(kubeconfig, node, bridge string, queue int) error {
	// Never cancelled: a signal ends the process where it stands, and the
	// rules stay (see above).
	ctx := context.Background()

	cfg, err := clientcmd.BuildConfigFromFlags("", kubeconfig)
	if err != nil {
		return err
	}
	cfg.AcceptContentTypes = "application/vnd.kubernetes.protobuf,application/json"
	cfg.ContentType = "application/vnd.kubernetes.protobuf"
	client, err := kubernetes.NewForConfig(cfg)
	if err != nil {
		return err
	}
	factory := informers.NewSharedInformerFactory(client, 0)
	namespaces := factory.Core().V1().Namespaces()
	policies := factory.Networking().V1().NetworkPolicies()
	pods := factory.Core().V1().Pods()
	if err := pods.Informer().SetTransform(slimPod); err != nil {
		return err
	}
	resolver, err := podinfo.NewInformerResolver(pods.Informer())
	if err != nil {
		return err
	}

	// containerd reports a pod with its address before any of its containers
	// starts. The resolver retries only every five seconds, so its first try
	// waits for containerd, which starts at the same time as this program.
	waitFor(nriSocket, 30*time.Second)
	runtime, err := nri.NewNRIResolver(ctx, node, namespaces)
	if err != nil {
		return err
	}
	local, err := podinfo.NewLocalPodInformer(pods, runtime)
	if err != nil {
		return err
	}
	provider, err := podinfo.NewInformerProvider(pods, namespaces, nil, runtime, []podinfo.IPResolver{resolver})
	if err != nil {
		return err
	}
	engine := networkpolicy.NewPolicyEngine(provider, []api.PolicyEvaluator{
		&strangers{subnet: (&bridgeSubnet{name: bridge}).get},
		networkpolicy.NewStandardNetworkPolicy(node, namespaces, local, policies),
	})
	engine.SetNodeName(node)
	factory.Start(ctx.Done())

	controller, err := dataplane.NewController(engine, dataplane.Config{
		QueueID: queue,
		// A changed policy reaches connections already open, too.
		StrictMode: true,
	})
	if err != nil {
		return err
	}
	runtime.SetOnChange(func(ctx context.Context) {
		if err := controller.SyncPodIPSets(ctx); err != nil {
			klog.Errorf("pod addresses: %v", err)
		}
	})
	return controller.Run(ctx)
}

func waitFor(path string, limit time.Duration) {
	for deadline := time.Now().Add(limit); time.Now().Before(deadline); time.Sleep(100 * time.Millisecond) {
		if _, err := os.Stat(path); err == nil {
			return
		}
	}
	klog.Warningf("no %s after %s: pods are known once the API server shows their addresses", path, limit)
}

// slimPod keeps of a pod what policies are evaluated on: its labels, where it
// runs, its named ports and its addresses. The cache holds every pod of the
// cluster, and their specs would be most of this program's memory.
func slimPod(obj any) (any, error) {
	pod, ok := obj.(*corev1.Pod)
	if !ok {
		return obj, nil
	}
	out := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{Name: pod.Name, Namespace: pod.Namespace, UID: pod.UID, ResourceVersion: pod.ResourceVersion,
			Labels: pod.Labels, DeletionTimestamp: pod.DeletionTimestamp},
		Spec:   corev1.PodSpec{NodeName: pod.Spec.NodeName, HostNetwork: pod.Spec.HostNetwork},
		Status: corev1.PodStatus{Phase: pod.Status.Phase, PodIP: pod.Status.PodIP, PodIPs: pod.Status.PodIPs},
	}
	// A static pod's mirror carries the UID the runtime knows it by.
	if uid, ok := pod.Annotations[corev1.MirrorPodAnnotationKey]; ok {
		out.Annotations = map[string]string{corev1.MirrorPodAnnotationKey: uid}
	}
	out.Spec.Containers = portsOnly(pod.Spec.Containers)
	out.Spec.InitContainers = portsOnly(pod.Spec.InitContainers)
	return out, nil
}

func portsOnly(containers []corev1.Container) []corev1.Container {
	var out []corev1.Container
	for _, c := range containers {
		if len(c.Ports) > 0 {
			out = append(out, corev1.Container{Name: c.Name, Ports: c.Ports, RestartPolicy: c.RestartPolicy})
		}
	}
	return out
}

// strangers drops packets of this node's pod subnet whose pod is not known
// (yet): what policies apply to it cannot be told, so it waits.
type strangers struct {
	// subnet returns the bridge's address and subnet; false while there is
	// no bridge, and so no pod.
	subnet func() (netip.Prefix, bool)
}

var _ api.PolicyEvaluator = &strangers{}

func (s *strangers) Name() string { return "UnknownPod" }
func (s *strangers) Ready() bool  { return true }

func (s *strangers) EvaluateEgress(_ context.Context, p *network.Packet, src, _ *api.PodInfo) (api.Verdict, error) {
	return s.verdict(p.SrcIP, src), nil
}

func (s *strangers) EvaluateIngress(_ context.Context, p *network.Packet, _, dst *api.PodInfo) (api.Verdict, error) {
	return s.verdict(p.DstIP, dst), nil
}

func (s *strangers) verdict(ip net.IP, pod *api.PodInfo) api.Verdict {
	if pod != nil {
		return api.VerdictNext
	}
	addr, ok := netip.AddrFromSlice(ip)
	if !ok {
		return api.VerdictDeny
	}
	addr = addr.Unmap()
	subnet, ok := s.subnet()
	// The bridge's own address, and the subnet's first, the end of the
	// tunnel between nodes, are the node's.
	if !ok || !subnet.Contains(addr) || addr == subnet.Addr() || addr == subnet.Masked().Addr() {
		return api.VerdictNext
	}
	return api.VerdictDeny
}

func (s *strangers) SetDataplaneSyncCallback(api.SyncFunc) {}

func (s *strangers) ManagedIPs(context.Context) ([]netip.Addr, bool, error) { return nil, false, nil }

// bridgeSubnet reads the bridge's address. The bridge appears with the
// node's first pod and keeps its subnet as long as this program runs: kinit
// restarts the services when the node changes clusters.
type bridgeSubnet struct {
	name string

	mu     sync.Mutex
	subnet netip.Prefix
}

func (b *bridgeSubnet) get() (netip.Prefix, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.subnet.IsValid() {
		return b.subnet, true
	}
	link, err := net.InterfaceByName(b.name)
	if err != nil {
		return netip.Prefix{}, false
	}
	addrs, err := link.Addrs()
	if err != nil {
		return netip.Prefix{}, false
	}
	for _, a := range addrs {
		if p, err := netip.ParsePrefix(a.String()); err == nil && p.Addr().Is4() {
			b.subnet = p
			return p, true
		}
	}
	return netip.Prefix{}, false
}
