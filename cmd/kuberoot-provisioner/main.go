// Command kuberoot-provisioner makes a cluster of virtual machines that boot
// kuberoot's media, and repairs it when a machine comes back with an empty
// disk. It runs beside them in a pod, one for each cluster (see marketplace/).
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	corev1 "k8s.io/api/core/v1"
	discoveryv1 "k8s.io/api/discovery/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"

	"github.com/kuberoot-dev/kuberoot/pkg/provision"
)

func main() {
	log.SetFlags(log.LUTC | log.Ldate | log.Ltime)
	p := &provision.Provisioner{Relay: &provision.Relay{}}
	var args, ports, owner string
	var period time.Duration
	flag.StringVar(&p.Name, "name", "", "name of the cluster: its machines are <name>-0, <name>-1 and so on")
	flag.StringVar(&p.Namespace, "namespace", "", "namespace of the machines")
	flag.IntVar(&p.Nodes, "nodes", 1, "number of machines; more than one form a cluster on etcd")
	flag.StringVar(&args, "args", "", "kernel arguments for every machine")
	flag.StringVar(&p.Host, "host", "", "name or address the API is reached at from outside")
	flag.BoolVar(&p.External, "external", false, "without --host, wait for the Service's load balancer address")
	flag.StringVar(&p.ClusterDomain, "cluster-domain", "", "DNS domain of the cluster the machines run in")
	flag.StringVar(&ports, "ports", "https=6443", "ports of the Service, name=port, comma separated")
	flag.StringVar(&owner, "owner", "", "Deployment that owns what is made")
	flag.DurationVar(&period, "period", 5*time.Second, "time between two looks at the machines")
	flag.Parse()
	p.Args = strings.Fields(args)
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	if err := setup(ctx, p, ports, owner); err != nil {
		log.Fatal(err)
	}
	for _, port := range p.Ports {
		l, err := net.Listen("tcp", fmt.Sprintf(":%d", *port.Port))
		if err != nil {
			log.Fatal(err)
		}
		go func() {
			if err := p.Relay.Serve(ctx, l, *port.Port); err != nil {
				log.Fatal(err)
			}
		}()
	}
	p.Run(ctx, period)
}

func setup(ctx context.Context, p *provision.Provisioner, ports, owner string) error {
	if p.Name == "" || p.Namespace == "" || owner == "" || p.Nodes < 1 {
		return fmt.Errorf("--name, --namespace, --owner and --nodes are required")
	}
	var err error
	if p.Ports, err = parsePorts(ports); err != nil {
		return err
	}
	cfg, err := rest.InClusterConfig()
	if err != nil {
		return err
	}
	if p.Client, err = kubernetes.NewForConfig(cfg); err != nil {
		return err
	}
	d, err := p.Client.AppsV1().Deployments(p.Namespace).Get(ctx, owner, metav1.GetOptions{})
	if err != nil {
		return fmt.Errorf("owner: %w", err)
	}
	p.Owner = metav1.OwnerReference{APIVersion: "apps/v1", Kind: "Deployment", Name: d.Name, UID: d.UID}
	return nil
}

func parsePorts(s string) ([]discoveryv1.EndpointPort, error) {
	var out []discoveryv1.EndpointPort
	for _, f := range strings.Split(s, ",") {
		name, number, ok := strings.Cut(f, "=")
		n, err := strconv.ParseInt(number, 10, 32)
		if !ok || err != nil || n < 1 || n > 65535 {
			return nil, fmt.Errorf("--ports: %q is not name=port", f)
		}
		port, protocol := int32(n), corev1.ProtocolTCP
		out = append(out, discoveryv1.EndpointPort{Name: &name, Port: &port, Protocol: &protocol})
	}
	return out, nil
}
