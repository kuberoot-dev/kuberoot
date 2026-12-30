package provision

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"strings"
	"testing"

	corev1 "k8s.io/api/core/v1"
	discoveryv1 "k8s.io/api/discovery/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes/fake"
	"k8s.io/client-go/tools/clientcmd"

	nodev1 "github.com/kuberoot-dev/kuberoot/pkg/apis/node/v1alpha1"
	"github.com/kuberoot-dev/kuberoot/pkg/pki"
)

func provisioner(nodes int) *Provisioner {
	name, port := "https", int32(6443)
	return &Provisioner{Client: fake.NewClientset(), Name: "shop", Namespace: "tenant-a", Nodes: nodes,
		Ports: []discoveryv1.EndpointPort{{Name: &name, Port: &port}}}
}

func TestSeedsCarryTheTrustButNoAdministratorsKey(t *testing.T) {
	p, ctx := provisioner(3), context.Background()
	p.Args, p.Host = []string{"kuberoot.pod-cidr=10.50.0.0/16"}, "192.0.2.7"
	if err := p.Step(ctx); err != nil {
		t.Fatal(err)
	}
	for _, node := range []string{"shop-0", "shop-1", "shop-2"} {
		seed, err := p.secret(ctx, SeedName(node))
		if err != nil || seed == nil {
			t.Fatalf("no settings for %s: %v", node, err)
		}
		if len(seed) != 4 || seed[adminCAKey] != nil || seed[adminKey] != nil {
			t.Errorf("%s gets more than its settings and the public half of the trust", node)
		}
		want := "kuberoot.node-name=" + node + " kuberoot.api-names=shop,shop.tenant-a,shop.tenant-a.svc,192.0.2.7 kuberoot.pod-cidr=10.50.0.0/16 kuberoot.datastore=etcd\n"
		if string(seed["args"]) != want {
			t.Errorf("args = %q\nwant   %q", seed["args"], want)
		}
	}
	first, _ := p.secret(ctx, p.nodeSecretName())
	if err := p.Step(ctx); err != nil {
		t.Fatal(err)
	}
	if again, _ := p.secret(ctx, p.nodeSecretName()); string(again[adminCert]) != string(first[adminCert]) || string(again[servingCACert]) != string(first[servingCACert]) {
		t.Error("the trust changed between two steps")
	}
	pair, err := tls.X509KeyPair(first[adminCert], first[adminKey])
	if err != nil {
		t.Fatal(err)
	}
	cert, _ := x509.ParseCertificate(pair.Certificate[0])
	if len(cert.Subject.Organization) != 1 || cert.Subject.Organization[0] != pki.NodeAdmins {
		t.Errorf("the certificate is for %v", cert.Subject.Organization)
	}
}

func TestOneMachineKeepsTheDefaultStore(t *testing.T) {
	if args := provisioner(1).seedArgs("shop-0"); strings.Contains(args, "datastore") {
		t.Errorf("args = %s", args)
	}
}

func TestExternalWaitsForTheLoadBalancer(t *testing.T) {
	p, ctx := provisioner(1), context.Background()
	p.External = true
	service := &corev1.Service{ObjectMeta: metav1.ObjectMeta{Name: "shop", Namespace: "tenant-a"}}
	if _, err := p.Client.CoreV1().Services("tenant-a").Create(ctx, service, metav1.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := p.Step(ctx); !errors.Is(err, errWaiting) {
		t.Fatalf("Step = %v, want it to wait", err)
	}
	if seed, _ := p.secret(ctx, "shop-0-seed"); seed != nil {
		t.Fatal("the machine would boot with a certificate that lacks the address")
	}
	service.Status.LoadBalancer.Ingress = []corev1.LoadBalancerIngress{{IP: "198.51.100.4"}}
	if _, err := p.Client.CoreV1().Services("tenant-a").UpdateStatus(ctx, service, metav1.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := p.Step(ctx); err != nil {
		t.Fatal(err)
	}
	if seed, _ := p.secret(ctx, "shop-0-seed"); !strings.Contains(string(seed["args"]), "198.51.100.4") {
		t.Errorf("args = %s", seed["args"])
	}
}

const nodeConfig = `apiVersion: v1
kind: Config
clusters:
- name: kuberoot
  cluster: {server: "https://10.0.0.9:6443", certificate-authority-data: QQ==}
users:
- name: admin
  user: {token: t}
contexts:
- name: kuberoot
  context: {cluster: kuberoot, user: admin}
current-context: kuberoot
`

func TestAdminKubeconfigHasCozystacksKeys(t *testing.T) {
	p, ctx := provisioner(1), context.Background()
	p.host = "k8s.example.org"
	if err := p.writeAdmin(ctx, nodeConfig); err != nil {
		t.Fatal(err)
	}
	data, _ := p.secret(ctx, "shop-admin-kubeconfig")
	for key, server := range map[string]string{
		"admin.conf": "https://k8s.example.org:6443", "super-admin.conf": "https://k8s.example.org:6443",
		"admin.svc": "https://shop.tenant-a.svc:6443", "super-admin.svc": "https://shop.tenant-a.svc:6443",
	} {
		cfg, err := clientcmd.RESTConfigFromKubeConfig(data[key])
		if err != nil || cfg.Host != server {
			t.Errorf("%s: %v, %v, want %s", key, cfg, err, server)
		}
	}
	if ca, err := p.clusterCA(ctx); err != nil || ca != "A" {
		t.Errorf("clusterCA = %q, %v", ca, err)
	}
}

func TestEndpointsFollowTheMembers(t *testing.T) {
	p, ctx := provisioner(3), context.Background()
	for _, want := range [][]string{{"10.0.0.1"}, {"10.0.0.1", "10.0.0.2"}, nil} {
		if err := p.writeEndpoints(ctx, want); err != nil {
			t.Fatal(err)
		}
		s, err := p.Client.DiscoveryV1().EndpointSlices("tenant-a").Get(ctx, "shop", metav1.GetOptions{})
		if err != nil || len(s.Endpoints) != len(want) || s.Labels[discoveryv1.LabelServiceName] != "shop" {
			t.Errorf("endpoints %v, labels %v, %v; want %v", s.Endpoints, s.Labels, err, want)
		}
	}
}

func TestSystemDiskIsNeitherMediaNorSettings(t *testing.T) {
	disk := func(name, role string, size int64) nodev1.Disk {
		d := nodev1.Disk{Status: nodev1.DiskStatus{Role: role, SizeBytes: size}}
		d.Name = name
		return d
	}
	got, err := systemDisk([]nodev1.Disk{disk("vda", "", 20<<30), disk("vdb", "BootMedia", 40<<30), disk("vdc", "", 1<<20)})
	if err != nil || got != "vda" {
		t.Errorf("systemDisk = %q, %v", got, err)
	}
	if got, err := systemDisk([]nodev1.Disk{disk("vdb", "BootMedia", 40<<30), disk("vdc", "", 1<<20)}); err == nil {
		t.Errorf("would install onto %s", got)
	}
}

func TestFailedChecks(t *testing.T) {
	body := "[+]ping ok\n[-]poststarthook/rbac/bootstrap-roles failed: reason withheld\n[-]etcd failed: x\nreadyz check failed"
	if got, want := failedChecks(body), "poststarthook/rbac/bootstrap-roles, etcd"; got != want {
		t.Errorf("failedChecks = %q, want %q", got, want)
	}
}
