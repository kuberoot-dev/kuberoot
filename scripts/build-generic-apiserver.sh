#!/usr/bin/env bash
# Builds kuberoot-apiserver, the generic control plane of KEP-4080
# (build/generic-apiserver/main.go.in), inside the pinned Kubernetes source
# tree: the wrapper imports the sample and the control plane packages, which
# are built from the release's own go.mod. Static, without cgo, stamped as
# build-kubernetes.sh stamps the upstream binaries, with the build tags of
# the upstream release (no gRPC tracing among them). Runs in the builder or in CI.
# Usage: scripts/build-generic-apiserver.sh <arch>
set -euo pipefail

ARCH=${1:?arch required}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
OUT=${KUBEROOT_OUT:-$ROOT/out}/$ARCH
K8S_VERSION=$(sed -n 's/^K8S_VERSION=//p' "$ROOT/build/components.env")
mkdir -p "$OUT" "$WORK"

# The same source tree and lock as build-kubernetes.sh and build-slim.sh: the
# wrapper's directory must never be visible to another build of the tree.
exec 9>"$WORK/kubernetes-source.lock"
flock 9
export GOCACHE=${GENERIC_GOCACHE:-$WORK/generic-gocache-$ARCH} TMPDIR=$WORK/generic-tmp-$ARCH
mkdir -p "$GOCACHE" "$TMPDIR"
src=$WORK/src/kubernetes-$K8S_VERSION
if [ ! -d "$src" ]; then
  mkdir -p "$WORK/src"
  curl -fsSL -o "$TMPDIR/src.tgz" "https://dl.k8s.io/release/$K8S_VERSION/kubernetes-src.tar.gz"
  echo "$(curl -fsSL "https://dl.k8s.io/release/$K8S_VERSION/kubernetes-src.tar.gz.sha256")  $TMPDIR/src.tgz" | sha256sum -c --quiet
  rm -rf "$src.new"
  mkdir -p "$src.new"
  tar -xzf "$TMPDIR/src.tgz" -C "$src.new"
  rm "$TMPDIR/src.tgz"
  mv "$src.new" "$src"
fi
cleanup() { rm -rf "$src/cmd/kuberoot-apiserver" "$TMPDIR"; [ -n "${GENERIC_GOCACHE:-}" ] || rm -rf "$GOCACHE"; }
trap cleanup EXIT
mkdir -p "$src/cmd/kuberoot-apiserver"
cp "$ROOT/build/generic-apiserver/main.go.in" "$src/cmd/kuberoot-apiserver/main.go"

v=${K8S_VERSION#v}
major=${v%%.*}
minor=${v#*.}
minor=${minor%%.*}
date=$(date -u -d "@$(stat -c %Y "$src/go.mod")" +%Y-%m-%dT%H:%M:%SZ)
ldflags="-s -w"
for pkg in k8s.io/client-go/pkg/version k8s.io/component-base/version; do
  ldflags="$ldflags -X $pkg.gitVersion=$K8S_VERSION -X $pkg.gitMajor=$major -X $pkg.gitMinor=$minor"
  ldflags="$ldflags -X $pkg.gitTreeState=archive -X $pkg.buildDate=$date"
done
(cd "$src" && GOFLAGS=-buildvcs=false GOOS=linux GOARCH=$ARCH CGO_ENABLED=0 \
  go build -p "${GO_BUILD_PARALLELISM:-4}" -tags=selinux,notest,grpcnotrace -trimpath -ldflags="$ldflags" -o "$OUT/kuberoot-apiserver" ./cmd/kuberoot-apiserver)
echo "generic apiserver: Kubernetes $K8S_VERSION for $ARCH -> $OUT/kuberoot-apiserver ($(du -h "$OUT/kuberoot-apiserver" | cut -f1))"
