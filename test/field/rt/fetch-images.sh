#!/bin/bash
# Downloads the competitors' published images into /work/downloads and
# checks them against the publishers' checksum files.
set -euo pipefail
D=/work/downloads
TALOS=${TALOS_VERSION:-v1.14.7}
mkdir -p "$D" && cd "$D"
get() { [ -s "$2" ] || curl -fL --retry 5 -o "$2.part" "$1" && { [ ! -f "$2.part" ] || mv "$2.part" "$2"; }; }
get https://cloud-images.ubuntu.com/releases/26.04/release/SHA256SUMS ubuntu-SHA256SUMS
get https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img ubuntu-26.04-server-cloudimg-amd64.img
grep ' \*\?ubuntu-26.04-server-cloudimg-amd64.img$' ubuntu-SHA256SUMS | sed 's/\*//' | sha256sum -c
get https://cloud.debian.org/images/cloud/trixie/latest/SHA512SUMS debian-SHA512SUMS
get https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2 debian-13-genericcloud-amd64.qcow2
grep ' debian-13-genericcloud-amd64.qcow2$' debian-SHA512SUMS | sha512sum -c
get https://cloud.centos.org/centos/10-stream/x86_64/images/CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2.SHA256SUM centos-SHA256SUM
get https://cloud.centos.org/centos/10-stream/x86_64/images/CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2 CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2
want=$(sed -n 's/^SHA256 (CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2) = //p' centos-SHA256SUM)
echo "$want  CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2" | sha256sum -c
get "https://github.com/siderolabs/talos/releases/download/$TALOS/sha256sum.txt" "talos-$TALOS-sha256sum.txt"
get "https://github.com/siderolabs/talos/releases/download/$TALOS/metal-amd64.iso" "talos-$TALOS-metal-amd64.iso"
get "https://github.com/siderolabs/talos/releases/download/$TALOS/talosctl-linux-amd64" "talosctl-$TALOS"
echo "$(awk '$2=="metal-amd64.iso"{print $1}' "talos-$TALOS-sha256sum.txt")  talos-$TALOS-metal-amd64.iso" | sha256sum -c
echo "$(awk '$2=="talosctl-linux-amd64"{print $1}' "talos-$TALOS-sha256sum.txt")  talosctl-$TALOS" | sha256sum -c
install -m 0755 "talosctl-$TALOS" /work/bin/talosctl
ls -l "$D"
