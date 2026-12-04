#!/bin/bash
# The "fix" lane: main after the field-test fixes (ext4 root reserve, NodePort
# addresses, fleet refusal reporting). Same recipe as build-main.sh, in its own
# directories, so the 1b29543 lane and its evidence stay untouched. Niced, so a
# trial running beside it keeps its CPU.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
commit=${1:?full commit of kuberoot main}
lane=${2:-fix}
[[ $lane =~ ^fix[0-9]*$ ]] || exit 2
short=${commit:0:7}
B=$FIELD_ROOT/build-$lane
S=$B/src
M=$FIELD_ROOT/build-main
export TMPDIR=/work/tmp GOMAXPROCS=1 GOFLAGS='-p=1 -buildvcs=false' GOTOOLCHAIN=local
export GOCACHE=$FIELD_ROOT/build-fix/gocache GOMODCACHE=$M/gomod PATH=$M/go/bin:/work/bin:$PATH
test -x "$M/go/bin/go"
mkdir -p "$B/out/amd64"
# The stand has no git: take the exact commit's source archive.
if ! test -f "$S/SOURCE_COMMIT"; then
 mkdir -p "$S"
 curl -fsSL --retry 3 "https://codeload.github.com/kuberoot-dev/kuberoot/tar.gz/$commit" | tar -xz -C "$S" --strip-components=1
fi
test ! -f "$S/SOURCE_COMMIT" || test "$(cat "$S/SOURCE_COMMIT")" = "$commit"
printf '%s\n' "$commit" > "$S/SOURCE_COMMIT"
cd "$S"
O=$B/out/amd64
for cmd in kinit kuberoot-node kuberoot-installer kuberoot-fleet kuberoot-intents kuberoot-router kuberoot-vmctl kuberoot-aictl kuberoot-agent kuberoot-devices kuberoot-wsctl; do
 GOOS=linux GOARCH=amd64 CGO_ENABLED=0 nice -n 19 go build -trimpath -ldflags='-s -w' -o "$O/$cmd" "./cmd/$cmd"
done
# main pins a newer kubepkg than the base series carries: build the pinned one.
KUBEROOT_OUT="$B/out" nice -n 19 scripts/build-kubepkg.sh amd64
test ! -e "$B/rootfs" || { printf 'stale %s/rootfs; move it aside\n' "$B" >&2; exit 2; }
nice -n 19 unsquashfs -processors 1 -d "$B/rootfs" /work/series/0.1.0-capture.fix/rootfs.squashfs > "$B/unpack.log"
for binary in "$O"/kuberoot-*; do cp "$binary" "$B/rootfs/usr/bin/"; done
for b in kubepkg kubepkg-operator; do install -m 0755 "$O/$b" "$B/rootfs/usr/bin/"; done
mv "$B/rootfs/usr/share/kuberoot/kubepkg/crds" "$B/base-kubepkg-crds"
mkdir -p "$B/rootfs/usr/share/kuberoot/kubepkg/crds"
cp "$O"/kubepkg-crds/*.yaml "$B/rootfs/usr/share/kuberoot/kubepkg/crds/"
# The repository overlay, as build-rootfs.sh applies it.
cp -r rootfs/. "$B/rootfs/"
cp "$O/kinit" "$B/rootfs/usr/sbin/kinit"
v=0.1.0-field-main.$short
printf '%s\n' "$v" > "$O/VERSION"
printf 'NAME="kuberoot"\nID=kuberoot\nPRETTY_NAME="kuberoot %s (edge)"\nVERSION_ID=%s\n' "$v" "$v" > "$B/rootfs/etc/os-release"
cp -a distros/edge/addons/. "$B/rootfs/usr/share/kuberoot/addons/"
# The profile carries kube-proxy flags (NodePort addresses); the base series has the old one.
cp --remove-destination distros/edge/profile.yaml "$B/rootfs/usr/share/kuberoot/profile.yaml"
grep -q -- "--nodeport-addresses=0.0.0.0/0,::/0" "$B/rootfs/usr/share/kuberoot/profile.yaml"
nice -n 19 mksquashfs "$B/rootfs" "$O/rootfs.squashfs" -noappend -no-xattrs -comp zstd -processors 1 -mem 256M -quiet
for f in vmlinuz.efi systemd-boot.efi; do cp /work/artifacts/$f "$O/$f"; done
KUBEROOT_OUT="$B/out" nice -n 19 scripts/build-initramfs.sh amd64
KUBEROOT_OUT="$B/out" KUBEROOT_KEYS=/work/fix-build/keys nice -n 19 scripts/build-bundle.sh amd64
sha256sum "$O"/rootfs.squashfs "$O"/initrd.cpio "$O"/vmlinuz.efi > "$B/image-sha256.txt"
printf 'built %s\n' "$v"
