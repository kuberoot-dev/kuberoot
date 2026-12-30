package provision

import (
	"context"
	"fmt"
	"net"
	"strings"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/serializer"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/clientcmd"
	"sigs.k8s.io/yaml"

	nodev1 "github.com/kuberoot-dev/kuberoot/pkg/apis/node/v1alpha1"
	"github.com/kuberoot-dev/kuberoot/pkg/installer"
	"github.com/kuberoot-dev/kuberoot/pkg/membership"
)

const (
	nodeAPIPort    = "50000"
	clusterAPIPort = "6443"
	// nodeServerName is in the certificate of every node API whose serving
	// authority came with the boot media or the settings disk.
	nodeServerName = "kuberoot-node"
	// callTimeout bounds a call to a node. A ticket for a control plane may
	// wait up to 15 seconds for the store to take a new member.
	callTimeout = 25 * time.Second
	lookTimeout = 5 * time.Second
)

// nodeAPI reaches the node APIs with the provisioner's identity.
type nodeAPI struct {
	servingCA, cert, key []byte
}

func nodeScheme() *runtime.Scheme {
	s := runtime.NewScheme()
	if err := nodev1.AddToScheme(s); err != nil {
		panic(err)
	}
	return s
}

var nodeCodecs = serializer.NewCodecFactory(nodeScheme())

func (a nodeAPI) client(address string, timeout time.Duration) (*rest.RESTClient, error) {
	gv := nodev1.SchemeGroupVersion
	return rest.RESTClientFor(&rest.Config{
		Host:    "https://" + net.JoinHostPort(address, nodeAPIPort),
		APIPath: "/apis",
		Timeout: timeout,
		ContentConfig: rest.ContentConfig{
			GroupVersion: &gv, ContentType: runtime.ContentTypeJSON,
			NegotiatedSerializer: nodeCodecs.WithoutConversion(),
		},
		TLSClientConfig: rest.TLSClientConfig{ServerName: nodeServerName, CAData: a.servingCA, CertData: a.cert, KeyData: a.key},
	})
}

// look fills in what the machine at n.Address says about itself, and returns
// the kubeconfig of its cluster. What it does not answer leaves the node
// unreachable or not ready, with the reason in n.Problem.
func (a nodeAPI) look(ctx context.Context, n Node) (Node, string) {
	kubeconfig, err := a.lookInto(ctx, &n)
	if err != nil {
		n.Problem = err.Error()
	}
	return n, kubeconfig
}

func (a nodeAPI) lookInto(ctx context.Context, n *Node) (string, error) {
	c, err := a.client(n.Address, lookTimeout)
	if err != nil {
		return "", err
	}
	var configs nodev1.OSConfigList
	if err := c.Get().Resource("osconfigs").Do(ctx).Into(&configs); err != nil {
		return "", err
	}
	if len(configs.Items) != 1 {
		return "", fmt.Errorf("%d osconfigs", len(configs.Items))
	}
	// Only an installed system has a state partition.
	n.Live = configs.Items[0].Status.StateStorage == nil
	if n.Live {
		var installs nodev1.InstallationList
		if err := c.Get().Resource("installations").Do(ctx).Into(&installs); err != nil {
			return "", err
		}
		for _, i := range installs.Items {
			n.Installing = n.Installing || i.Status.Phase != installer.PhaseFailed
			if i.Status.Phase == installer.PhaseFailed {
				n.Problem = "installation: " + i.Status.Message
			}
		}
		n.Reachable = true
		return "", nil
	}
	n.Reachable = true
	return lookAtCluster(ctx, c, n)
}

func lookAtCluster(ctx context.Context, c *rest.RESTClient, n *Node) (string, error) {
	var admin nodev1.Kubeconfig
	if err := c.Get().Resource("kubeconfigs").Name("admin").Do(ctx).Into(&admin); err != nil {
		return "", err
	}
	cfg, err := clientcmd.RESTConfigFromKubeConfig([]byte(admin.Kubeconfig))
	if err != nil {
		return "", err
	}
	n.ClusterCA = string(cfg.CAData)
	cfg.Host, cfg.Timeout = "https://"+net.JoinHostPort(n.Address, clusterAPIPort), lookTimeout
	cluster, err := kubernetes.NewForConfig(cfg)
	if err != nil {
		return "", err
	}
	body, err := cluster.Discovery().RESTClient().Get().AbsPath("/readyz").Do(ctx).Raw()
	n.Ready = err == nil
	if failed := failedChecks(string(body)); failed != "" {
		err = fmt.Errorf("readyz: %s", failed)
	}
	return admin.Kubeconfig, err
}

// failedChecks are the names of the checks an answer of /readyz says failed.
func failedChecks(body string) string {
	var out []string
	for _, line := range strings.Split(body, "\n") {
		if check, ok := strings.CutPrefix(line, "[-]"); ok {
			name, _, _ := strings.Cut(check, " ")
			out = append(out, name)
		}
	}
	return strings.Join(out, ", ")
}

// install writes the system onto the machine's own disk and reboots it.
func (a nodeAPI) install(ctx context.Context, n Node) error {
	c, err := a.client(n.Address, callTimeout)
	if err != nil {
		return err
	}
	var disks nodev1.DiskList
	if err := c.Get().Resource("disks").Do(ctx).Into(&disks); err != nil {
		return fmt.Errorf("disks: %w", err)
	}
	disk, err := systemDisk(disks.Items)
	if err != nil {
		return err
	}
	return c.Post().Resource("installations").Body(&nodev1.Installation{
		// The name is new for every try: a failed installation keeps its own.
		ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("install-%d", time.Now().Unix())},
		Spec:       nodev1.InstallationSpec{Disk: disk, Reboot: true},
	}).Do(ctx).Error()
}

// systemDisk is the largest disk that is not the boot media. The settings
// disk is there too, and is far smaller than any system disk.
func systemDisk(disks []nodev1.Disk) (string, error) {
	var name string
	var size int64
	for _, d := range disks {
		if d.Status.Role != installer.RoleBootMedia && d.Status.SizeBytes > size {
			name, size = d.Name, d.Status.SizeBytes
		}
	}
	const least = 5 << 30
	if size < least {
		return "", fmt.Errorf("no disk of at least 5 GiB to install onto")
	}
	return name, nil
}

// join makes n a control plane of the cluster via belongs to. A member of
// the same name is what n was before it lost its disk: it goes first, or the
// store would count a member that never comes back.
func (a nodeAPI) join(ctx context.Context, n, via Node) error {
	member, err := a.client(via.Address, callTimeout)
	if err != nil {
		return err
	}
	err = member.Delete().Resource("etcdmembers").Name(n.Name).Do(ctx).Error()
	if err != nil && !apierrors.IsNotFound(err) {
		return fmt.Errorf("remove the old member %s: %w", n.Name, err)
	}
	var ticket nodev1.JoinTicket
	err = member.Post().Resource("jointickets").Body(&nodev1.JoinTicket{
		ObjectMeta: metav1.ObjectMeta{Name: fmt.Sprintf("%s-%d", n.Name, time.Now().Unix())},
		Spec:       nodev1.JoinTicketSpec{NodeName: n.Name, Role: membership.RoleControlPlane, Address: n.Address},
	}).Do(ctx).Into(&ticket)
	if err != nil {
		return fmt.Errorf("ticket from %s: %w", via.Name, err)
	}
	var m nodev1.Membership
	if err := yaml.UnmarshalStrict([]byte(ticket.Status.Membership), &m); err != nil {
		return fmt.Errorf("ticket from %s: %w", via.Name, err)
	}
	joining, err := a.client(n.Address, callTimeout)
	if err != nil {
		return err
	}
	return joining.Post().Resource("memberships").Body(&m).Do(ctx).Error()
}
