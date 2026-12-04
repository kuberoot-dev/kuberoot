package main

import (
	"crypto/x509"
	"encoding/pem"
	"os"
	"slices"
	"testing"

	"github.com/kuberoot-dev/kuberoot/pkg/nodeapi"
)

func TestControlPlaneAnswersToItsMemberName(t *testing.T) {
	a := testAuthority(t)
	if err := createAggregationPKI(a, "cp-3"); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(pkiPath("node-api-cluster.crt"))
	if err != nil {
		t.Fatal(err)
	}
	block, _ := pem.Decode(raw)
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	want := nodeapi.MemberServerName("cp-3")
	if memberServerName("cp-3") != want || !slices.Contains(cert.DNSNames, want) {
		t.Fatalf("the cluster serving certificate names %v, not %s", cert.DNSNames, want)
	}
	if err := cert.VerifyHostname(want); err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(cert.DNSNames, nodeAPIServiceDNS) {
		t.Fatalf("the service name the aggregator uses is gone: %v", cert.DNSNames)
	}
}
