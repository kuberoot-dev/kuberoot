#!/bin/bash
# Prepares the golden disk of kuberoot rt: boot media written with mkimage
# from the build in /work/images/kuberoot-rt, installed with the node API's
# Installation onto a blank 32 GiB disk, then booted from that disk until
# the cluster is Ready and the probe image is pulled.
# Kernel arguments added on the medium: the plant link's address and the
# stand's registry (plain HTTP). The CPU layout is the kernel's own.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
img=${KUBEROOT_IMAGE:-/work/images/kuberoot-rt}
# KUBEROOT_LANE names the golden image (default kuberoot), so a second
# build can stand beside the one the rounds use.
lane=${KUBEROOT_LANE:-kuberoot}
d=$RT_ROOT/prep/$lane
vm_stop "$d" 2>/dev/null || true
[ ! -d "$d" ] || mv "$d" "/work/trash/prep-kuberoot-$(date +%s)"
mkdir -p "$d"
# A failed step must not leave the VM holding the DUT's ports.
trap 'vm_stop "$d"' EXIT
version=$(cat "$img/VERSION")
mkimage -arch amd64 -version "$version" -artifacts "$img" -trust "$d/trust" -out "$d/media.img" \
  -args "kuberoot.ip=eth1:10.79.0.11/24 kuberoot.registry-mirror=10.0.2.2:5000=http://10.0.2.2:5000"
qemu-img create -q -f raw "$d/disk.raw" 32G
cp "$OVMF_VARS" "$d/vars.fd"
nk() { kubectl --kubeconfig "$d/trust/admin.kubeconfig" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
log "kuberoot: live boot from the medium"
MEDIA=$d/media.img vm_start dut "$d"
until_ok 600 nk get osconfigs || { echo 'no node API on the live system' >&2; exit 1; }
nk create -f - <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: Installation
metadata: {name: install}
spec: {disk: vdb, reboot: true}
YAML
# The kernel boots quietly, so the reboot shows as kinit starting a second
# time (from the medium again, which is still attached).
second_boot() { [ "$(grep -a -c '\[kinit\] distribution rt' "$d/serial.log")" -ge 2 ]; }
until_ok 900 second_boot || { echo 'installation did not finish' >&2; exit 1; }
vm_stop "$d"
cp "$d/serial.log" "$d/install-serial.log"
log "kuberoot: first boot from the installed disk"
vm_start dut "$d"
until_ok 600 nk get kubeconfig admin || { echo 'no admin kubeconfig' >&2; exit 1; }
nk get kubeconfig admin -o jsonpath='{.kubeconfig}' > "$d/kubeconfig"
kubectl --kubeconfig "$d/kubeconfig" config set-cluster "$(kubectl --kubeconfig "$d/kubeconfig" config view -o jsonpath='{.clusters[0].name}')" \
  --server=https://127.0.0.1:16443 --tls-server-name=10.79.0.11 >/dev/null
RUN=$d
default_ns "$d/kubeconfig"
has_node() { kc get nodes -o name | grep -q .; }
until_ok 900 has_node
kc wait --for=condition=Ready nodes --all --timeout=600s
good=0
for _ in $(seq 1 90); do
  if kc get pods -A --no-headers 2>/dev/null | awk '{n++; split($3,r,"/")} ($4!="Running" || r[1]!=r[2]) && $4!="Completed"{bad=1} END{exit (bad || n==0)}'; then
    good=$((good + 1)); [ $good -ge 2 ] && break
  else good=0; fi
  sleep 20
done
kc get pods -A
kc delete pod prepull --ignore-not-found --wait=true >/dev/null
kc run prepull --image=10.0.2.2:5000/rt-probe:v1 --restart=Never --command -- /usr/bin/rtcheck
for _ in $(seq 1 60); do [ "$(kc get pod prepull -o jsonpath='{.status.phase}')" = Succeeded ] && break; sleep 5; done
kc logs prepull
kc delete pod prepull --wait=true
nk get bootentries -o wide > "$d/bootentries.txt" || true
k8s=$(kc version -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')
python3 -c 'import json,sys; print(json.dumps({"product":"kuberoot","os":"kuberoot "+sys.argv[1]+" (rt)","kernel":sys.argv[2],"kubernetes":"kuberoot","kubernetes_version":sys.argv[3]}))' \
  "$version" "$(nk get osconfigs -o jsonpath='{.items[0].status.kernel}' 2>/dev/null || echo unknown)" "$k8s" > "$d/product.json"
# No shell to shut down from: ask ACPI to power off, then stop QEMU. The
# node keeps its state on a journaled partition built for power cuts.
python3 "$RT_SCRIPTS/qmp.py" "$d/qmp.sock" system_powerdown >/dev/null || true
for _ in $(seq 1 30); do kill -0 "$(cat "$d/pid")" 2>/dev/null || break; sleep 2; done
vm_stop "$d"
g=$RT_GOLDEN/$lane
[ ! -d "$g" ] || mv "$g" "/work/trash/golden-kuberoot-$(date +%s)"
mkdir -p "$g"
mv "$d/disk.raw" "$g/disk.raw"
cp -r "$d/vars.fd" "$d/kubeconfig" "$d/trust" "$d/product.json" "$g/"
log "kuberoot: golden image ready at $g"
