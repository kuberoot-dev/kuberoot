package provision

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"reflect"
	"sync"
	"time"

	corev1 "k8s.io/api/core/v1"
	discoveryv1 "k8s.io/api/discovery/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
)

// NodeLabel names the machine a virt-launcher pod runs.
const NodeLabel = "kuberoot.dev/node"

// Provisioner looks after one application: Nodes machines named
// <Name>-0, <Name>-1 and so on, and a Service <Name> without a selector.
type Provisioner struct {
	Client          kubernetes.Interface
	Name, Namespace string
	Nodes           int
	// Args are kernel arguments for every machine, besides the ones the
	// provisioner sets itself.
	Args []string
	// Host is a name or address the API is reached at from outside. With
	// External and no Host it is the Service's load balancer address.
	Host          string
	External      bool
	ClusterDomain string
	// Ports of the Service, copied to its endpoints.
	Ports []discoveryv1.EndpointPort
	// Owner takes what the provisioner makes along when it is deleted.
	Owner metav1.OwnerReference
	// Relay, when set, learns which machines are ready.
	Relay *Relay

	host string
	seen map[string]string
}

var errWaiting = errors.New("waiting")

// Run looks and acts every period until ctx ends.
func (p *Provisioner) Run(ctx context.Context, period time.Duration) {
	for {
		if err := p.Step(ctx); err != nil && ctx.Err() == nil {
			log.Print(err)
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(period):
		}
	}
}

// Step looks once and does what the plan says.
func (p *Provisioner) Step(ctx context.Context) error {
	if err := p.resolveHost(ctx); err != nil {
		return err
	}
	trust, err := p.ensureTrust(ctx)
	if err != nil {
		return fmt.Errorf("node API credentials: %w", err)
	}
	if err := p.ensureSeeds(ctx, trust); err != nil {
		return fmt.Errorf("settings disks: %w", err)
	}
	api := nodeAPI{servingCA: trust[servingCACert], cert: trust[adminCert], key: trust[adminKey]}
	nodes, kubeconfigs, err := p.look(ctx, api)
	if err != nil {
		return err
	}
	p.report(nodes)
	ca, err := p.clusterCA(ctx)
	if err != nil {
		return err
	}
	var errs []error
	for _, a := range Plan(nodes, ca) {
		n := nodes[a.Node]
		switch a.Kind {
		case Install:
			log.Printf("%s: installing onto its disk", n.Name)
			err = api.install(ctx, n)
		case Found:
			if a.Lost {
				log.Printf("every machine came back with an empty disk: what the cluster held is lost")
			}
			log.Printf("%s: its cluster is the application's", n.Name)
			ca, err = n.ClusterCA, p.writeAdmin(ctx, kubeconfigs[a.Node])
		case Join:
			log.Printf("%s: joining through %s", n.Name, nodes[a.Via].Name)
			err = api.join(ctx, n, nodes[a.Via])
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("%s: %s: %w", n.Name, a.Kind, err))
		}
	}
	// The nodes issue the administrator's certificate again before it ends.
	for i, n := range nodes {
		if n.Ready && n.ClusterCA == ca && ca != "" {
			errs = append(errs, p.writeAdmin(ctx, kubeconfigs[i]))
			break
		}
	}
	addresses := Endpoints(nodes, ca)
	if p.Relay != nil {
		p.Relay.set(addresses)
	}
	return errors.Join(append(errs, p.writeEndpoints(ctx, addresses))...)
}

// resolveHost finds the address for clients outside. It goes into the API
// server's certificate, so no machine boots before it is known.
func (p *Provisioner) resolveHost(ctx context.Context) error {
	p.host = p.Host
	if p.host != "" || !p.External {
		return nil
	}
	s, err := p.Client.CoreV1().Services(p.Namespace).Get(ctx, p.Name, metav1.GetOptions{})
	if err != nil {
		return err
	}
	for _, i := range s.Status.LoadBalancer.Ingress {
		if p.host = i.IP; p.host == "" {
			p.host = i.Hostname
		}
		if p.host != "" {
			return nil
		}
	}
	return fmt.Errorf("%w for the load balancer's address of Service %s", errWaiting, p.Name)
}

func (p *Provisioner) nodeNames() []string {
	names := make([]string, p.Nodes)
	for i := range names {
		names[i] = fmt.Sprintf("%s-%d", p.Name, i)
	}
	return names
}

// look asks every machine at once: one that does not answer costs the
// others no time.
func (p *Provisioner) look(ctx context.Context, api nodeAPI) ([]Node, []string, error) {
	names := p.nodeNames()
	nodes, kubeconfigs := make([]Node, len(names)), make([]string, len(names))
	var wg sync.WaitGroup
	for i, name := range names {
		nodes[i].Name = name
		address, err := p.address(ctx, name)
		if err != nil {
			return nil, nil, err
		}
		if address == "" {
			continue
		}
		nodes[i].Address = address
		wg.Go(func() { nodes[i], kubeconfigs[i] = api.look(ctx, nodes[i]) })
	}
	wg.Wait()
	return nodes, kubeconfigs, nil
}

// address is the machine's: its pod's, which the pod network bridge hands on.
func (p *Provisioner) address(ctx context.Context, node string) (string, error) {
	pods, err := p.Client.CoreV1().Pods(p.Namespace).List(ctx, metav1.ListOptions{LabelSelector: NodeLabel + "=" + node})
	if err != nil {
		return "", err
	}
	for _, pod := range pods.Items {
		if pod.Status.Phase == corev1.PodRunning && pod.DeletionTimestamp == nil {
			return pod.Status.PodIP, nil
		}
	}
	return "", nil
}

// report logs a machine's state when it changes.
func (p *Provisioner) report(nodes []Node) {
	if p.seen == nil {
		p.seen = map[string]string{}
	}
	for _, n := range nodes {
		state := n.state()
		if p.seen[n.Name] == state {
			continue
		}
		p.seen[n.Name] = state
		if n.Problem != "" {
			state += ": " + n.Problem
		}
		log.Printf("%s: %s", n.Name, state)
	}
}

func (n Node) state() string {
	switch {
	case n.Address == "":
		return "not started"
	case !n.Reachable:
		return "no answer"
	case n.Live && n.Installing:
		return "installing"
	case n.Live:
		return "runs from its boot media"
	case n.Ready:
		return "ready"
	}
	return "runs from its disk, not ready yet"
}

func (p *Provisioner) meta(name string) metav1.ObjectMeta {
	return metav1.ObjectMeta{Name: name, Namespace: p.Namespace, OwnerReferences: []metav1.OwnerReference{p.Owner},
		Labels: map[string]string{"app.kubernetes.io/name": "kuberoot", "app.kubernetes.io/instance": p.Name, "app.kubernetes.io/managed-by": "kuberoot-provisioner"}}
}

// writeEndpoints points the Service at the members that are ready. A selector
// could not: a machine with a new disk runs an API server too, of an empty
// cluster of its own, until it joins.
func (p *Provisioner) writeEndpoints(ctx context.Context, addresses []string) error {
	want := &discoveryv1.EndpointSlice{ObjectMeta: p.meta(p.Name), AddressType: discoveryv1.AddressTypeIPv4, Ports: p.Ports}
	want.Labels[discoveryv1.LabelServiceName] = p.Name
	want.Labels[discoveryv1.LabelManagedBy] = "kuberoot-provisioner"
	ready := true
	for _, a := range addresses {
		want.Endpoints = append(want.Endpoints, discoveryv1.Endpoint{Addresses: []string{a}, Conditions: discoveryv1.EndpointConditions{Ready: &ready}})
	}
	api := p.Client.DiscoveryV1().EndpointSlices(p.Namespace)
	have, err := api.Get(ctx, p.Name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		_, err = api.Create(ctx, want, metav1.CreateOptions{})
		return err
	}
	if err != nil || sameEndpoints(have, want) {
		return err
	}
	have.Endpoints, have.Ports = want.Endpoints, want.Ports
	_, err = api.Update(ctx, have, metav1.UpdateOptions{})
	return err
}

func sameEndpoints(a, b *discoveryv1.EndpointSlice) bool {
	list := func(s *discoveryv1.EndpointSlice) (out []string) {
		for _, e := range s.Endpoints {
			out = append(out, e.Addresses...)
		}
		for _, port := range s.Ports {
			out = append(out, fmt.Sprint(*port.Name, *port.Port))
		}
		return out
	}
	return reflect.DeepEqual(list(a), list(b))
}

func serverURL(host string) string { return "https://" + net.JoinHostPort(host, clusterAPIPort) }
