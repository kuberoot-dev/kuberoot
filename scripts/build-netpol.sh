#!/usr/bin/env bash
# Builds kuberoot-netpol, the network policy enforcer, on the pinned release
# of kube-network-policies (build/netpol). That release asks for a newer Go
# than the rest of the tree: the go command fetches it, checked against the
# checksum database, whatever toolchain the builder's image settles on.
# Usage: scripts/build-netpol.sh <arch: amd64|arm64|riscv64>
set -euo pipefail

ARCH=${1:?arch required}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=${KUBEROOT_OUT:-$ROOT/out}/$ARCH
mkdir -p "$OUT"
cd "$ROOT/build/netpol"
export GOTOOLCHAIN=auto
GOOS=linux GOARCH=$ARCH CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o "$OUT/kuberoot-netpol" .
echo "kuberoot-netpol: kube-network-policies $(go list -m -f '{{.Version}}' sigs.k8s.io/kube-network-policies) -> $OUT/kuberoot-netpol"
