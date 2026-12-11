#!/bin/bash
# Prepares the golden disk of a cloud-image product: null (Debian 13 RT, no
# Kubernetes; also the plant), ubuntu, debian, centos.
#   1. the cloud image, converted to a 32 GiB raw disk, boots with a NoCloud
#      seed that only creates the user `field` and the network;
#   2. products/<product>.sh runs over SSH as root (install, configure);
#   3. the VM reboots into the real-time kernel and products/<product>.sh
#      runs again with the argument `after-reboot` (Kubernetes, checks);
#   4. the VM powers off and the disk becomes golden/<product>.
# Usage: prepare-linux.sh <product>
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
p=${1:?product}
# <product>-doc is the vendor-documented lane of a product (LANE=doc in
# products/common.sh), with the kernel arguments its vendor documents.
base=${p%-doc}; lane=eq; kargs=$RT_KARGS
if [ "$base" != "$p" ]; then
  lane=doc
  case "$base" in
    # Canonical Kubernetes EPA how-to: isolcpus with managed_irq and domain,
    # nohz_full, rcu_nocbs, kthread_cpus and irqaffinity.
    ubuntu) kargs="isolcpus=managed_irq,domain,2-3 nohz_full=2-3 rcu_nocbs=2-3 kthread_cpus=0-1 irqaffinity=0-1" ;;
    # Red Hat: the tuned realtime profile sets the arguments itself.
    centos) kargs="" ;;
    # No Debian or k3s real-time guide: the kernel's CPU isolation guide,
    # the same arguments as the equalised lane.
    debian) kargs=$RT_KARGS ;;
  esac
fi
case "$base" in
  null) image=debian-13-genericcloud-amd64.qcow2; role=null ;;
  debian) image=debian-13-genericcloud-amd64.qcow2; role=dut ;;
  ubuntu) image=ubuntu-26.04-server-cloudimg-amd64.img; role=dut ;;
  centos) image=CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2; role=dut ;;
  *) echo "unknown product $p" >&2; exit 2 ;;
esac
ssh_key
d=$RT_ROOT/prep/$p
vm_stop "$d" 2>/dev/null || true
[ ! -d "$d" ] || mv "$d" "/work/trash/prep-$p-$(date +%s)"
mkdir -p "$d"
# A failed step must not leave the VM holding the DUT's ports.
trap 'vm_stop "$d"' EXIT
cat > "$d/user-data" <<YAML
#cloud-config
hostname: rt-$p
users:
  - name: field
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys: [$(cat "$RT_KEY.pub")]
ssh_pwauth: false
YAML
if [ "$role" = dut ]; then
  eth1='  l2:
    match: {macaddress: "52:54:00:79:01:01"}
    set-name: l2
    addresses: [10.79.0.11/24]'
else
  eth1=''
fi
cat > "$d/network-config" <<YAML
version: 2
ethernets:
  mgmt:
    match: {macaddress: "52:54:00:79:00:0$([ "$role" = null ] && echo 3 || echo 1)"}
    set-name: mgmt
    dhcp4: true
$eth1
YAML
printf 'instance-id: rt-%s-1\nlocal-hostname: rt-%s\n' "$p" "$p" > "$d/meta-data"
genisoimage -quiet -output "$d/seed.iso" -volid cidata -joliet -rock "$d/user-data" "$d/meta-data" "$d/network-config"
qemu-img convert -f qcow2 -O raw "/work/downloads/$image" "$d/disk.raw"
qemu-img resize -q -f raw "$d/disk.raw" 32G
cp "$OVMF_VARS" "$d/vars.fd"
log "$p: first boot from $image"
SEED=$d/seed.iso vm_start "$role" "$d"
until_ok 600 gssh "$role" true || { echo "$p: no SSH after 600s" >&2; exit 1; }
gssh "$role" 'sudo cloud-init status --wait >/dev/null 2>&1 || true'
gscp "$role" "$RT_SCRIPTS/products/common.sh" /tmp/common.sh
gscp "$role" "$RT_SCRIPTS/products/$base.sh" /tmp/product.sh
gssh "$role" "sudo LANE=$lane RT_KARGS='$kargs' bash /tmp/product.sh install" 2>&1 | tee "$d/install.log"
log "$p: reboot into the real-time kernel"
gssh "$role" 'sudo systemctl reboot' || true
sleep 20
until_ok 600 gssh "$role" true || { echo "$p: no SSH after reboot" >&2; exit 1; }
gscp "$role" "$RT_SCRIPTS/products/common.sh" /tmp/common.sh
gscp "$role" "$RT_SCRIPTS/products/$base.sh" /tmp/product.sh
gssh "$role" "sudo LANE=$lane RT_KARGS='$kargs' bash /tmp/product.sh after-reboot" 2>&1 | tee "$d/after-reboot.log"
gssh "$role" 'uname -a; cat /proc/cmdline' | tee "$d/kernel.txt"
# The product script leaves the admin kubeconfig (server rewritten to the
# forwarded 127.0.0.1:16443) and its versions in the field user's home.
gssh "$role" 'test -f kubeconfig && cat kubeconfig' > "$d/kubeconfig" || mv "$d/kubeconfig" "$d/kubeconfig.failed"
gssh "$role" 'test -f product.json && cat product.json' > "$d/product.json" || mv "$d/product.json" "$d/product.json.failed"
log "$p: power off"
gssh "$role" 'sudo systemctl poweroff' || true
for _ in $(seq 1 60); do kill -0 "$(cat "$d/pid")" 2>/dev/null || break; sleep 2; done
vm_stop "$d"
g=$RT_GOLDEN/$p
[ ! -d "$g" ] || mv "$g" "/work/trash/golden-$p-$(date +%s)"
mkdir -p "$g"
mv "$d/disk.raw" "$g/disk.raw"
cp "$d/vars.fd" "$g/vars.fd"
cp "$d"/*.log "$d/kernel.txt" "$g/" 2>/dev/null || true
[ ! -f "$d/kubeconfig" ] || cp "$d/kubeconfig" "$g/kubeconfig"
[ ! -f "$d/product.json" ] || cp "$d/product.json" "$g/product.json"
log "$p: golden image ready at $g"
