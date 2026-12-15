#!/bin/bash
# RT8's planted regression for kuberoot rt: the same sources built with the
# kernel an upgrade should never bring to a real-time node, the gross case
# a gate has to catch. The kernel is not fully preemptible (PREEMPT_NONE in
# place of PREEMPT_RT, no NO_HZ_FULL), its built-in command line is empty,
# so neither CPU isolation nor interrupt affinity survives, and the slab
# allocator's debugging is on (CONFIG_SLUB_DEBUG_ON, the OSADL case of a
# distribution config left with slab debugging). Built in its own build
# directory and signed with the stand's release key, so the node accepts it
# as an ordinary upgrade. Run it while nothing is measured: it uses every CPU.
# Usage: build-regressed.sh <source tarball> <version>
set -euo pipefail
src_tar=${1:?}; version=${2:?}
A=/work/alpine; B=$A/build-reg
export TMPDIR=/work/tmp PATH=/work/go/bin:/work/bin:$PATH
export GOFLAGS='-mod=mod -buildvcs=false -p=4' GOMODCACHE=$A/build/gomod GOCACHE=$A/build/gocache
mkdir -p "$B"
# lib.sh for trash(); not pinned: the build uses every CPU of the pod.
RT_PIN=0 source "$(dirname "$0")/lib.sh"
trash "$B/src"; mkdir -p "$B/src" && tar -xzf "$src_tar" -C "$B/src"
cd "$B/src"
sed -i -e 's|^CONFIG_PREEMPT_RT=y|# CONFIG_PREEMPT_RT is not set\nCONFIG_PREEMPT_NONE=y|' \
  -e 's|^CONFIG_NO_HZ_FULL=y|# CONFIG_NO_HZ_FULL is not set\nCONFIG_NO_HZ_IDLE=y|' \
  -e 's|^CONFIG_CMDLINE_BOOL=y|# CONFIG_CMDLINE_BOOL is not set|' -e '/^CONFIG_CMDLINE=/d' distros/rt/kernel.config
printf 'CONFIG_SLUB_DEBUG=y\nCONFIG_SLUB_DEBUG_ON=y\n' >> distros/rt/kernel.config
grep -E 'PREEMPT|NO_HZ|CMDLINE|SLUB_DEBUG' distros/rt/kernel.config
export WORK=$B KUBEROOT_OUT=$B/out KUBEROOT_KEYS=$A/build/keys KUBEROOT_VERSION=$version KUBEROOT_DISTRO=rt KUBEROOT_ARCH=amd64 CURL_HOME=$A/build JOBS=${JOBS:-8}
mkdir -p "$B/out/amd64" "$B/cache"
# Everything but the kernel is the normal build's.
cp -a "$A/build/cache/." "$B/cache/" 2>/dev/null || true
scripts/build-kernel.sh amd64
scripts/build-drbd.sh amd64
scripts/build-binaries.sh amd64
scripts/build-rt-tests.sh amd64
# build-rootfs.sh runs in the Alpine chroot, which sees /build only: run it
# on this tree through a bind-free copy under the chroot.
trash "$A/build/src-reg"; rsync -a --exclude 'linux-*' --exclude 'drbd-*' --exclude 'rt-tests-*' "$B/src/" "$A/build/src-reg/"
trash "$A/build/out-reg"; cp -a "$B/out" "$A/build/out-reg"
chroot "$A" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root CURL_HOME=/build \
  WORK=/build KUBEROOT_OUT=/build/out-reg KUBEROOT_VERSION="$version" KUBEROOT_DISTRO=rt KUBEROOT_ARCH=amd64 \
  sh -c 'cd /build/src-reg && sh scripts/build-rootfs.sh amd64'
trash "$B/out"; cp -a "$A/build/out-reg" "$B/out"
scripts/build-initramfs.sh amd64
echo "$version" > "$B/out/amd64/VERSION"
scripts/build-bundle.sh amd64
mkdir -p /work/images/kuberoot-rt-regressed
cp "$B/out/amd64/bundles/"*.tar* /work/images/kuberoot-rt-regressed/
cp "$B/out/amd64/kernel.config" /work/images/kuberoot-rt-regressed/
ls -la /work/images/kuberoot-rt-regressed
