package provision

import (
	"context"
	"crypto/x509"
	"encoding/pem"
	"fmt"
	"maps"
	"reflect"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/tools/clientcmd"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"

	"github.com/kuberoot-dev/kuberoot/pkg/pki"
)

// Keys of the Secret with the node trust.
const (
	servingCACert = "serving-ca.crt"
	servingCAKey  = "serving-ca.key"
	adminCACert   = "admin-ca.crt"
	adminCAKey    = "admin-ca.key"
	adminCert     = "tls.crt"
	adminKey      = "tls.key"
	nodeConf      = "node.conf"
)

// renewBefore is how long before its end the provisioner's certificate, valid
// for a year, is issued again.
const renewBefore = 60 * 24 * time.Hour

func (p *Provisioner) nodeSecretName() string  { return p.Name + "-node-api" }
func (p *Provisioner) adminSecretName() string { return p.Name + "-admin-kubeconfig" }

// SeedName is the Secret a machine gets as its settings disk.
func SeedName(node string) string { return node + "-seed" }

// ensureTrust makes the two authorities of the node APIs, once, and a
// kubeconfig for them.
func (p *Provisioner) ensureTrust(ctx context.Context) (map[string][]byte, error) {
	data, err := p.secret(ctx, p.nodeSecretName())
	if err != nil {
		return nil, err
	}
	if data == nil {
		data = map[string][]byte{}
		for name, keys := range map[string][2]string{"kuberoot serving-ca": {servingCACert, servingCAKey}, "kuberoot admin-ca": {adminCACert, adminCAKey}} {
			_, cert, key, err := pki.NewAuthority(name)
			if err != nil {
				return nil, err
			}
			data[keys[0]], data[keys[1]] = cert, key
		}
	}
	if expiresWithin(data[adminCert], renewBefore) {
		ca, err := pki.ParseAuthority(data[adminCACert], data[adminCAKey])
		if err != nil {
			return nil, fmt.Errorf("admin authority: %w", err)
		}
		data[adminCert], data[adminKey], err = ca.Issue(pki.Spec{CommonName: "kuberoot-admin", Orgs: []string{pki.NodeAdmins}})
		if err != nil {
			return nil, err
		}
	}
	conf, err := p.nodeKubeconfig(data)
	if err != nil {
		return nil, err
	}
	data[nodeConf] = conf
	return data, p.writeSecret(ctx, p.nodeSecretName(), data)
}

func expiresWithin(certPEM []byte, d time.Duration) bool {
	block, _ := pem.Decode(certPEM)
	if block == nil {
		return true
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	return err != nil || time.Until(cert.NotAfter) < d
}

// nodeKubeconfig reaches a node API; the address is the machine's own.
func (p *Provisioner) nodeKubeconfig(data map[string][]byte) ([]byte, error) {
	return clientcmd.Write(clientcmdapi.Config{
		Clusters: map[string]*clientcmdapi.Cluster{"node": {
			Server: "https://NODE-ADDRESS:" + nodeAPIPort, TLSServerName: nodeServerName, CertificateAuthorityData: data[servingCACert]}},
		AuthInfos:      map[string]*clientcmdapi.AuthInfo{"admin": {ClientCertificateData: data[adminCert], ClientKeyData: data[adminKey]}},
		Contexts:       map[string]*clientcmdapi.Context{"node": {Cluster: "node", AuthInfo: "admin"}},
		CurrentContext: "node",
	})
}

// ensureSeeds writes every machine's settings disk. A machine reads it when
// it boots from the media, which is before it is installed.
func (p *Provisioner) ensureSeeds(ctx context.Context, trust map[string][]byte) error {
	for _, node := range p.nodeNames() {
		seed := map[string][]byte{"args": []byte(p.seedArgs(node) + "\n")}
		for _, k := range []string{servingCACert, servingCAKey, adminCACert} {
			seed[k] = trust[k]
		}
		if err := p.writeSecret(ctx, SeedName(node), seed); err != nil {
			return err
		}
	}
	return nil
}

func (p *Provisioner) seedArgs(node string) string {
	args := append([]string{"kuberoot.node-name=" + node, "kuberoot.api-names=" + strings.Join(p.apiNames(), ",")}, p.Args...)
	if p.Nodes > 1 {
		args = append(args, "kuberoot.datastore=etcd")
	}
	return strings.Join(args, " ")
}

// apiNames are what clients reach the cluster by.
func (p *Provisioner) apiNames() []string {
	service := p.Name + "." + p.Namespace
	names := []string{p.Name, service, service + ".svc"}
	if p.ClusterDomain != "" {
		names = append(names, service+".svc."+p.ClusterDomain)
	}
	if p.host != "" {
		names = append(names, p.host)
	}
	return names
}

// writeAdmin publishes the cluster's kubeconfig under the keys Cozystack's own
// Kubernetes application uses.
func (p *Provisioner) writeAdmin(ctx context.Context, kubeconfig string) error {
	inside, err := withServer(kubeconfig, p.Name+"."+p.Namespace+".svc")
	if err != nil {
		return err
	}
	outside := inside
	if p.host != "" {
		if outside, err = withServer(kubeconfig, p.host); err != nil {
			return err
		}
	}
	return p.writeSecret(ctx, p.adminSecretName(), map[string][]byte{
		"admin.conf": outside, "super-admin.conf": outside, "admin.svc": inside, "super-admin.svc": inside})
}

func withServer(kubeconfig, host string) ([]byte, error) {
	cfg, err := clientcmd.Load([]byte(kubeconfig))
	if err != nil {
		return nil, fmt.Errorf("the node's kubeconfig: %w", err)
	}
	for _, c := range cfg.Clusters {
		c.Server = serverURL(host)
	}
	return clientcmd.Write(*cfg)
}

// clusterCA is the authority in the published kubeconfig: which cluster is
// the application's. Empty before the first one is published.
func (p *Provisioner) clusterCA(ctx context.Context) (string, error) {
	data, err := p.secret(ctx, p.adminSecretName())
	if err != nil || data == nil {
		return "", err
	}
	cfg, err := clientcmd.RESTConfigFromKubeConfig(data["admin.svc"])
	if err != nil {
		return "", fmt.Errorf("Secret %s: %w", p.adminSecretName(), err)
	}
	return string(cfg.CAData), nil
}

func (p *Provisioner) secret(ctx context.Context, name string) (map[string][]byte, error) {
	s, err := p.Client.CoreV1().Secrets(p.Namespace).Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return maps.Clone(s.Data), nil
}

func (p *Provisioner) writeSecret(ctx context.Context, name string, data map[string][]byte) error {
	api := p.Client.CoreV1().Secrets(p.Namespace)
	s, err := api.Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		_, err = api.Create(ctx, &corev1.Secret{ObjectMeta: p.meta(name), Type: corev1.SecretTypeOpaque, Data: data}, metav1.CreateOptions{})
		return err
	}
	if err != nil || reflect.DeepEqual(s.Data, data) {
		return err
	}
	s.Data = data
	_, err = api.Update(ctx, s, metav1.UpdateOptions{})
	return err
}
