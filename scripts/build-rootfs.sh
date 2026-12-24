#!/bin/sh
# Assembles the read-only root filesystem as a squashfs image: upstream
# Kubernetes, containerd, runc, CNI plugins, kine, the few tools they exec
# (nft, mount, conntrack, mkfs.ext4), and what build-binaries.sh made. No shell,
# no package manager. Runs in the builder's Alpine container.
# The riscv64 root is the edge distribution's on a single node, for emulators:
# no etcd (kine is the store), none of the other distributions' programs,
# Kubernetes as build-kubernetes.sh built it, and a pause image of its own.
# Usage: scripts/build-rootfs.sh <arch: amd64|arm64|riscv64>
set -eu

ARCH=${1:?arch required}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
OUT=${KUBEROOT_OUT:-$ROOT/out}/$ARCH
CACHE=$WORK/cache/$ARCH
set -a; . "$ROOT/build/components.env"; set +a
VERSION=${KUBEROOT_VERSION:-0.1.0-dev}
DISTRO=${KUBEROOT_DISTRO:-edge}
[ -f "$ROOT/distros/$DISTRO/profile.yaml" ] || { echo "no distribution $DISTRO" >&2; exit 1; }

apk add --no-cache -q curl squashfs-tools tar
mkdir -p "$CACHE"
fetch() { [ -s "$CACHE/$2" ] || curl -fsSL -o "$CACHE/$2" "$1"; }

# Alpine's packages for the target architecture, which may not be the
# builder's: apk installs another's, verified with that architecture's keys.
case "$ARCH" in amd64) APK_ARCH=x86_64 ;; arm64) APK_ARCH=aarch64 ;; riscv64) APK_ARCH=riscv64 ;; *) echo "unknown arch $ARCH" >&2; exit 1 ;; esac
r=$(mktemp -d)
mkdir -p $r/etc/apk/keys
if [ "$(apk --print-arch)" = "$APK_ARCH" ]; then
  cp -r /etc/apk/keys/. $r/etc/apk/keys/
else
  cp -rL /usr/share/apk/keys/$APK_ARCH/. $r/etc/apk/keys/
fi
cp /etc/apk/repositories $r/etc/apk/
# The distribution may need more programs than the base (distros/<name>/apk).
extra=""
[ -f "$ROOT/distros/$DISTRO/apk" ] && extra=$(grep -v '^#' "$ROOT/distros/$DISTRO/apk" | tr '\n' ' ')
apk add -q --root $r --arch $APK_ARCH --initdb --no-scripts --no-cache \
  nftables mount umount conntrack-tools ca-certificates-bundle e2fsprogs $extra
rm -rf $r/etc/apk $r/lib/apk $r/var/cache/apk

# A distribution on the generic control plane carries kuberoot-apiserver
# (scripts/build-generic-apiserver.sh) instead of kube-apiserver.
generic=""
if grep -q '/usr/bin/kuberoot-apiserver' "$ROOT/distros/$DISTRO/profile.yaml" 2>/dev/null; then
  generic=1
  [ -f "$OUT/kuberoot-apiserver" ] || { echo "no kuberoot-apiserver in $OUT (build-generic-apiserver.sh)" >&2; exit 1; }
  install -D -m 0755 "$OUT/kuberoot-apiserver" "$r/usr/bin/kuberoot-apiserver"
fi
# A distribution none of whose services is a kubelet or a container runtime
# (router, iot) runs no pods: its root carries no kubelet, kube-proxy,
# kube-scheduler, containerd, runc or CNI plugins.
containers=1
grep -qE '/usr/bin/(kubelet|containerd|crio)([^a-z-]|$)' "$ROOT/distros/$DISTRO/profile.yaml" || containers=""
for b in kube-apiserver kube-controller-manager kube-scheduler kubelet kube-proxy kubectl; do
  [ -z "$generic" ] || [ "$b" != kube-apiserver ] || continue
  case "$b" in kube-scheduler|kubelet|kube-proxy) [ -n "$containers" ] || continue ;; esac
  if [ "$DISTRO" = slim ] && [ "$b" != kubectl ]; then
    mkdir -p "$r/usr/bin"
    ln -s kuberoot-control "$r/usr/bin/$b"
    continue
  fi
  if [ "$ARCH" = riscv64 ]; then
    marker=VERSION; [ "$DISTRO" != slim ] || marker=SOURCE
    [ "$(cat "$OUT/kubernetes/$marker" 2>/dev/null)" = "$K8S_VERSION" ] || { echo "no Kubernetes $K8S_VERSION in $OUT/kubernetes (build-kubernetes.sh)" >&2; exit 1; }
    install -D -m 0755 "$OUT/kubernetes/$b" "$r/usr/bin/$b"
    continue
  fi
  fetch "https://dl.k8s.io/release/$K8S_VERSION/bin/linux/$ARCH/$b" "$b-$K8S_VERSION"
  install -D -m 0755 "$CACHE/$b-$K8S_VERSION" "$r/usr/bin/$b"
done
if [ -n "$containers" ]; then
fetch "https://github.com/containerd/containerd/releases/download/v$CONTAINERD_VERSION/containerd-static-$CONTAINERD_VERSION-linux-$ARCH.tar.gz" "containerd-$CONTAINERD_VERSION.tgz"
tar -xzf "$CACHE/containerd-$CONTAINERD_VERSION.tgz" -C $r/usr bin/containerd bin/containerd-shim-runc-v2 bin/ctr
fetch "https://github.com/opencontainers/runc/releases/download/$RUNC_VERSION/runc.$ARCH" "runc-$RUNC_VERSION"
install -m 0755 "$CACHE/runc-$RUNC_VERSION" $r/usr/bin/runc
fetch "https://github.com/containernetworking/plugins/releases/download/$CNI_VERSION/cni-plugins-linux-$ARCH-$CNI_VERSION.tgz" "cni-$CNI_VERSION.tgz"
mkdir -p $r/usr/libexec/cni
tar -xzf "$CACHE/cni-$CNI_VERSION.tgz" -C $r/usr/libexec/cni ./bridge ./host-local ./loopback ./portmap
fi
if [ "$DISTRO" = slim ]; then
  ln -s kuberoot-control "$r/usr/bin/kine"
else
fetch "https://github.com/k3s-io/kine/releases/download/$KINE_VERSION/kine-$ARCH" "kine-$KINE_VERSION"
install -m 0755 "$CACHE/kine-$KINE_VERSION" $r/usr/bin/kine
fi
# etcd: the store of a control plane that others join; etcdutl restores its snapshots.
if [ "$ARCH" != riscv64 ]; then
  fetch "https://github.com/etcd-io/etcd/releases/download/$ETCD_VERSION/etcd-$ETCD_VERSION-linux-$ARCH.tar.gz" "etcd-$ETCD_VERSION-$ARCH.tgz"
  tar -xzf "$CACHE/etcd-$ETCD_VERSION-$ARCH.tgz" -C $r/usr/bin --strip-components=1 \
    "etcd-$ETCD_VERSION-linux-$ARCH/etcd" "etcd-$ETCD_VERSION-linux-$ARCH/etcdutl"
fi

install -m 0755 "$OUT/kinit" $r/usr/sbin/kinit
[ "$DISTRO" != slim ] || install -m 0755 "$OUT/kuberoot-control" $r/usr/bin/
if [ "${KUBEROOT_STORE_LAB:-}" = 1 ]; then install -m 0755 "$OUT/kuberoot-store" $r/usr/bin/; fi
bins="kuberoot-node kuberoot-installer kuberoot-fleet"
[ "$DISTRO" = slim ] || bins="$bins kuberoot-intents kubepkg kubepkg-operator"
[ "$ARCH" = riscv64 ] || [ "$DISTRO" = slim ] || bins="$bins kuberoot-router kuberoot-vmctl kuberoot-aictl kuberoot-agent kuberoot-devices kuberoot-wsctl"
for b in $bins; do install -m 0755 "$OUT/$b" $r/usr/bin/; done
if grep -q '/usr/bin/kuberoot-netpol' "$ROOT/distros/$DISTRO/profile.yaml"; then install -m 0755 "$OUT/kuberoot-netpol" $r/usr/bin/; fi
# The pause image, where upstream has none for the architecture: an OCI
# archive kinit imports into containerd and names as the sandbox image.
if [ "$ARCH" = riscv64 ]; then
  sh "$ROOT/scripts/pause-image.sh" "$OUT/kuberoot-pause" "$ARCH" "$r/usr/share/kuberoot/images"
fi
if [ "$DISTRO" != slim ]; then
  mkdir -p $r/usr/share/kuberoot/kubepkg/crds
  cp "$OUT"/kubepkg-crds/*.yaml $r/usr/share/kuberoot/kubepkg/crds/
fi
[ ! -d "$OUT/glibc" ] || cp -r "$OUT/glibc/." $r/
cp -r "$ROOT/rootfs/." $r/
if [ "$DISTRO" = slim ]; then
  # The trainer uses standard Kubernetes resources; no intents controller or
  # package operator runs here. Keep their CRDs/webhooks out of the API too.
  rm -f "$r/usr/share/kuberoot/addons/10-intents-crds.yaml" \
    "$r/usr/share/kuberoot/addons/15-intents-rbac.yaml" \
    "$r/usr/share/kuberoot/addons/20-sealed-primitives.yaml"
fi
install -m 0644 "$ROOT/distros/$DISTRO/profile.yaml" $r/usr/share/kuberoot/profile.yaml
# The distribution's own add-ons, next to the image's.
if [ -d "$ROOT/distros/$DISTRO/addons" ]; then cp -r "$ROOT/distros/$DISTRO/addons/." $r/usr/share/kuberoot/addons/; fi
install -m 0644 "$OUT/release.pub" $r/usr/share/kuberoot/release.pub
# The distribution may fetch more (distros/<name>/extras.sh), with fetch,
# $CACHE, $ARCH and the root at $r.
if [ -f "$ROOT/distros/$DISTRO/extras.sh" ]; then . "$ROOT/distros/$DISTRO/extras.sh"; fi
# Out-of-tree modules built and signed with this kernel (build-drbd.sh).
[ -d "$OUT/modules" ] && cp -r "$OUT/modules/." $r/lib/modules/
printf 'NAME="kuberoot"\nID=kuberoot\nPRETTY_NAME="kuberoot %s (%s)"\nVERSION_ID=%s\nHOME_URL="https://github.com/kuberoot-dev/kuberoot"\n' "$VERSION" "$DISTRO" "$VERSION" > $r/etc/os-release
# /lib/modules: agents (Cilium) mount it from the host, even with no modules.
mkdir -p $r/dev $r/proc $r/sys $r/run $r/tmp $r/var $r/etc/kubernetes $r/etc/cni/net.d $r/opt/cni/bin $r/lib/modules
rm -f "$OUT/rootfs.squashfs"
# riscv64 nodes are small emulated machines whose page cache is always
# full: with small blocks, a page of a program read back after it was
# dropped costs one small block to decompress, not 128 KiB of its neighbours.
block=""
[ "$ARCH" != riscv64 ] || block="-b 16384"
# shellcheck disable=SC2086
mksquashfs $r "$OUT/rootfs.squashfs" -comp zstd $block -all-root -noappend -quiet
rm -rf $r
echo "$VERSION" > "$OUT/VERSION"
echo "rootfs: $OUT/rootfs.squashfs ($(du -h "$OUT/rootfs.squashfs" | cut -f1)), $DISTRO $VERSION"
