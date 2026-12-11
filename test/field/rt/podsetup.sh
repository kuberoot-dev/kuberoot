#!/bin/bash
# Recreates the tools of kr-rt-stand after a pod restart. Package lists and
# downloads stay on the PVC; Go, agg and the Alpine build root live in /work.
set -euo pipefail
export TMPDIR=/work/tmp DEBIAN_FRONTEND=noninteractive
mkdir -p /work/tmp /work/bin /work/trash /work/apt/cache/archives/partial /work/apt/lists/partial
cat > /etc/apt/apt.conf.d/99-field-pvc <<'APT'
Dir::Cache "/work/apt/cache";
Dir::State::lists "/work/apt/lists";
APT::Install-Recommends "false";
APT::Install-Suggests "false";
APT
apt-get update -qq
apt-get install -y -qq qemu-system-x86 qemu-utils ovmf asciinema fonts-dejavu-core curl ca-certificates python3 jq iproute2 \
  procps genisoimage openssh-client squashfs-tools cpio zstd xz-utils e2fsprogs mtools dosfstools \
  rt-tests rtla stress-ng iperf3 fio gcc make libc6-dev libnuma-dev flex bison bc libelf-dev libssl-dev \
  git rsync file socat gifsicle python3-pil python3-yaml skopeo kmod fdisk cmake g++ python3-venv bc >/dev/null
# hackbench ships in rt-tests.
command -v hackbench cyclictest rtla stress-ng iperf3 fio >/dev/null
if ! test -x /work/bin/agg; then
  curl -fsSL -o /work/bin/agg https://github.com/asciinema/agg/releases/download/v1.5.0/agg-x86_64-unknown-linux-gnu
  chmod +x /work/bin/agg
fi
if ! test -x /work/go/bin/go; then
  curl -fsSL https://go.dev/dl/go1.26.5.linux-amd64.tar.gz | tar -xz -C /work
fi
if ! test -x /work/bin/kubectl; then
  curl -fsSL -o /work/bin/kubectl https://dl.k8s.io/release/v1.37.2/bin/linux/amd64/kubectl
  chmod +x /work/bin/kubectl
fi
/work/bin/agg --version
/work/go/bin/go version
qemu-system-x86_64 --version | head -1
cyclictest --help 2>&1 | head -1 || true
df -h /work
