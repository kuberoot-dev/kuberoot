#!/bin/bash
# Builds the kuberoot rt image of one commit inside kr-rt-stand, following
# hack/e2e/build-image.sh step by step: the Debian/Go steps run in the pod
# itself, the root filesystem step in an Alpine chroot (the pod has no
# Docker; build-rootfs.sh expects Alpine's apk). The shared builder pod's
# volume is full, so nothing is built there.
# Usage: build-kuberoot.sh <source tarball (git archive)> <version>
set -euo pipefail
src_tar=${1:?git archive of the commit}
version=${2:?version}
A=/work/alpine                      # Alpine build root (chroot)
B=$A/build                          # seen as /build inside the chroot
export TMPDIR=/work/tmp PATH=/work/go/bin:/work/bin:$PATH
export GOFLAGS='-mod=mod -buildvcs=false -p=2' GOMODCACHE=$B/gomod GOCACHE=$B/gocache
export WORK=$B KUBEROOT_OUT=$B/out KUBEROOT_KEYS=$B/keys KUBEROOT_VERSION=$version KUBEROOT_DISTRO=rt KUBEROOT_ARCH=amd64
alpine=$(sed -n 's/^ALPINE_VERSION=//p' <(tar -xOzf "$src_tar" build/components.env))
if ! test -x "$A/sbin/apk"; then
  mkdir -p "$A"
  curl -fsSL "https://dl-cdn.alpinelinux.org/alpine/v$alpine/releases/x86_64/latest-releases.yaml" -o /work/tmp/alpine-releases.yaml
  f=$(awk '/flavor: alpine-minirootfs/{m=1} m&&/file:/{print $2; exit}' /work/tmp/alpine-releases.yaml)
  curl -fsSL "https://dl-cdn.alpinelinux.org/alpine/v$alpine/releases/x86_64/$f" | tar -xz -C "$A"
fi
cp /etc/resolv.conf "$A/etc/resolv.conf"
mkdir -p "$B"
# lib.sh for trash(); not pinned: the build uses every CPU of the pod.
RT_PIN=0 source "$(dirname "$0")/lib.sh"
trash "$B/src.new"; mkdir -p "$B/src.new" && tar -xzf "$src_tar" -C "$B/src.new"
trash "$B/src"; mv "$B/src.new" "$B/src"
cd "$B/src"
printf 'retry = 15\nretry-all-errors\nretry-delay = 20\n' > "$B/.curlrc"
export CURL_HOME=$B JOBS=${JOBS:-5}
command -v pahole >/dev/null || apt-get install -y -qq dwarves >/dev/null
command -v spatch >/dev/null || apt-get install -y -qq coccinelle patch >/dev/null
if [ -f "$B/out/amd64/vmlinuz.efi" ] && [ "$(cat "$B/out/amd64/kernel.flavour" 2>/dev/null)" = rt ] && [ -d "$B/out/amd64/modules" ]; then
  echo "kernel: kept rt kernel from the cache"
else
  nice scripts/build-kernel.sh amd64
  nice scripts/build-drbd.sh amd64
fi
nice scripts/build-binaries.sh amd64
nice scripts/build-rt-tests.sh amd64
# Inside the chroot the build root is /build.
chroot "$A" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root CURL_HOME=/build \
  WORK=/build KUBEROOT_OUT=/build/out KUBEROOT_VERSION="$version" KUBEROOT_DISTRO=rt KUBEROOT_ARCH=amd64 \
  sh -c 'cd /build/src && sh scripts/build-rootfs.sh amd64'
scripts/build-initramfs.sh amd64
scripts/build-bundle.sh amd64
go build -o /work/bin/mkimage ./cmd/mkimage
echo "$version" > "$B/out/amd64/VERSION"
IMG=${KUBEROOT_IMAGE_DIR:-/work/images/kuberoot-rt}
mkdir -p "$IMG"
for f in vmlinuz.efi initrd.cpio rootfs.squashfs systemd-boot.efi VERSION kernel.config; do cp "$B/out/amd64/$f" "$IMG/"; done
test ! -f "$B/out/amd64/kernel.args" || cp "$B/out/amd64/kernel.args" "$IMG/"
(cd "$IMG" && sha256sum vmlinuz.efi initrd.cpio rootfs.squashfs systemd-boot.efi > SHA256SUMS)
echo "built kuberoot rt $version"
