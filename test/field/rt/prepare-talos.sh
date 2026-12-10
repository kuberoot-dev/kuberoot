#!/bin/bash
# Prepares the golden disk of Talos Linux, the non-PREEMPT_RT control: the
# metal ISO installs onto a blank 32 GiB disk with preempt=full and
# kuberoot rt's CPU-isolation arguments (applied by Talos on install only),
# kuberoot rt's kubelet settings and sysctls, a single schedulable control
# plane, and the stand's registry as a plain-HTTP mirror.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
TALOS=${TALOS_VERSION:-v1.14.7}
K8S=${TALOS_K8S_VERSION:-1.37.1}
# TALOS_LANE=doc prepares the vendor-documented lane as golden/talos-doc.
lane=${TALOS_LANE:-eq}; name=talos; [ "$lane" = eq ] || name=talos-doc
d=$RT_ROOT/prep/$name
vm_stop "$d" 2>/dev/null || true
[ ! -d "$d" ] || mv "$d" "/work/trash/prep-$name-$(date +%s)"
mkdir -p "$d"
# A failed step must not leave the VM holding the DUT's ports.
trap 'vm_stop "$d"' EXIT
# Talos 1.14 installs with UnattendedInstallConfig, which carries no kernel
# arguments (.machine.install.extraKernelArgs does not combine with it);
# the documented way is an Image Factory schematic, whose ISO and installer
# carry the arguments in their UKI command line.
cat > "$d/schematic.yaml" <<'YAML'
customization:
  extraKernelArgs: [preempt=full, nohz_full=2-3, rcu_nocbs=2-3, "isolcpus=managed_irq,2-3", irqaffinity=0-1, skew_tick=1]
YAML
schematic=$(curl -fsSL --retry 5 -X POST --data-binary @"$d/schematic.yaml" https://factory.talos.dev/schematics | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
echo "$schematic" > "$d/schematic.id"
iso=/work/downloads/talos-$TALOS-$schematic-metal-amd64.iso
[ -s "$iso" ] || curl -fL --retry 5 -o "$iso" "https://factory.talos.dev/image/$schematic/$TALOS/metal-amd64.iso"
talosctl gen config rt-field https://10.79.0.11:6443 --install-disk /dev/vda \
  --talos-version "$TALOS" --kubernetes-version "$K8S" --additional-sans 127.0.0.1 --additional-sans 10.79.0.11 \
  --output "$d/config"
# kuberoot rt's kubelet settings, sysctls and a schedulable single node, the
# plant link's address by MAC, DHCP on the management link, the stand's
# registry as a plain-HTTP mirror: edits of the generated documents.
python3 "$RT_SCRIPTS/talos-config.py" "$d/config/controlplane.yaml" "factory.talos.dev/metal-installer/$schematic:$TALOS" "$lane"
talosctl validate --config "$d/config/controlplane.yaml" --mode metal
qemu-img create -q -f raw "$d/disk.raw" 32G
cp "$OVMF_VARS" "$d/vars.fd"
tc() { talosctl --talosconfig "$d/config/talosconfig" -e 127.0.0.1:15000 -n 10.79.0.11 "$@"; }
log "talos: boot the $TALOS ISO"
ISO=$iso vm_start dut "$d"
# In maintenance mode talosctl dials the node itself: host:port here.
until_ok 600 talosctl apply-config --insecure -n 127.0.0.1:15000 --file "$d/config/controlplane.yaml" || { echo 'apply-config failed' >&2; exit 1; }
# The installer reboots; the ISO is still attached, so wait until the
# configured system answers, then boot from the disk alone (as every run
# will) and bootstrap etcd there: a bootstrap before that reboot is lost.
until_ok 900 tc version || { echo 'installed Talos does not answer' >&2; exit 1; }
tc shutdown --wait=false || true
for _ in $(seq 1 60); do kill -0 "$(cat "$d/pid" 2>/dev/null)" 2>/dev/null || break; sleep 2; done
vm_stop "$d"
log "talos: boot from the installed disk"
vm_start dut "$d"
until_ok 900 tc version || { echo 'installed Talos does not answer' >&2; exit 1; }
until_ok 600 tc bootstrap || { echo 'bootstrap refused' >&2; exit 1; }
until_ok 600 tc kubeconfig --force "$d/kubeconfig"
kubectl --kubeconfig "$d/kubeconfig" config set-cluster rt-field --server=https://127.0.0.1:16443 >/dev/null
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
tc read /proc/cmdline > "$d/cmdline.txt"
k8s=$(kc version -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')
python3 -c 'import json,sys; print(json.dumps({"product":sys.argv[4],"os":"Talos "+sys.argv[1],"kernel":sys.argv[2],"kubernetes":"talos","kubernetes_version":sys.argv[3]}))' \
  "$TALOS" "$(tc read /proc/sys/kernel/osrelease | tr -d '\n')" "$k8s" "$name" > "$d/product.json"
tc shutdown --wait=false || true
for _ in $(seq 1 60); do kill -0 "$(cat "$d/pid")" 2>/dev/null || break; sleep 2; done
vm_stop "$d"
g=$RT_GOLDEN/$name
[ ! -d "$g" ] || mv "$g" "/work/trash/golden-$name-$(date +%s)"
mkdir -p "$g"
mv "$d/disk.raw" "$g/disk.raw"
cp -r "$d/vars.fd" "$d/kubeconfig" "$d/config" "$d/product.json" "$d/cmdline.txt" "$d/schematic.yaml" "$d/schematic.id" "$g/"
log "$name: golden image ready at $g"
