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
d=$RT_ROOT/prep/talos
vm_stop "$d" 2>/dev/null || true
[ ! -d "$d" ] || mv "$d" "/work/trash/prep-talos-$(date +%s)"
mkdir -p "$d"
# A failed step must not leave the VM holding the DUT's ports.
trap 'vm_stop "$d"' EXIT
{ cat <<'YAML'
machine:
  install:
    extraKernelArgs: [preempt=full, nohz_full=2-3, rcu_nocbs=2-3, irqaffinity=0-1, skew_tick=1]
  kubelet:
    nodeIP:
      validSubnets: [10.79.0.0/24]
    extraConfig:
YAML
  sed 's/^/      /' <<'YAML'
cpuManagerPolicy: static
cpuManagerPolicyOptions:
  full-pcpus-only: "true"
reservedSystemCPUs: "0-1"
memoryManagerPolicy: Static
reservedMemory:
- numaNode: 0
  limits:
    memory: 1124Mi
kubeReserved:
  memory: 512Mi
systemReserved:
  memory: 512Mi
evictionHard:
  memory.available: 100Mi
topologyManagerPolicy: single-numa-node
YAML
  cat <<'YAML'
  sysctls:
    kernel.sched_rt_runtime_us: "950000"
    kernel.timer_migration: "0"
    kernel.watchdog: "0"
  network:
    interfaces:
    - deviceSelector: {hardwareAddr: "52:54:00:79:01:01"}
      addresses: [10.79.0.11/24]
    - deviceSelector: {hardwareAddr: "52:54:00:79:00:01"}
      dhcp: true
  registries:
    mirrors:
      10.0.2.2:5000:
        endpoints: [http://10.0.2.2:5000]
---
apiVersion: v1alpha1
kind: KubeNodeConfig
taints:
  node-role.kubernetes.io/control-plane:
    $patch: delete
YAML
} > "$d/patch.yaml"
talosctl gen config rt-field https://10.79.0.11:6443 --install-disk /dev/vda \
  --talos-version "$TALOS" --kubernetes-version "$K8S" --additional-sans 127.0.0.1 --additional-sans 10.79.0.11 \
  --config-patch @"$d/patch.yaml" --output "$d/config"
talosctl validate --config "$d/config/controlplane.yaml" --mode metal
qemu-img create -q -f raw "$d/disk.raw" 32G
cp "$OVMF_VARS" "$d/vars.fd"
tc() { talosctl --talosconfig "$d/config/talosconfig" -e 127.0.0.1:15000 -n 10.79.0.11 "$@"; }
log "talos: boot the $TALOS ISO"
ISO=/work/downloads/talos-$TALOS-metal-amd64.iso vm_start dut "$d"
until_ok 600 talosctl apply-config --insecure -e 127.0.0.1:15000 -n 127.0.0.1 --file "$d/config/controlplane.yaml" || { echo 'apply-config failed' >&2; exit 1; }
until_ok 900 tc version || { echo 'installed Talos does not answer' >&2; exit 1; }
until_ok 600 tc bootstrap || { echo 'bootstrap refused' >&2; exit 1; }
until_ok 600 tc kubeconfig --force "$d/kubeconfig"
kubectl --kubeconfig "$d/kubeconfig" config set-cluster rt-field --server=https://127.0.0.1:16443 >/dev/null
# Boot once more from the disk alone, the way every run will.
tc shutdown --wait=false || true
for _ in $(seq 1 60); do kill -0 "$(cat "$d/pid")" 2>/dev/null || break; sleep 2; done
vm_stop "$d"
log "talos: boot from the installed disk"
vm_start dut "$d"
RUN=$d
until_ok 900 kc get nodes
kc wait --for=condition=Ready nodes --all --timeout=600s
good=0
for _ in $(seq 1 90); do
  if kc get pods -A --no-headers 2>/dev/null | awk '{n++} $4!="Running" && $4!="Completed"{bad=1} END{exit (bad || n==0)}'; then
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
python3 -c 'import json,sys; print(json.dumps({"product":"talos","os":"Talos "+sys.argv[1],"kernel":sys.argv[2],"kubernetes":"talos","kubernetes_version":sys.argv[3]}))' \
  "$TALOS" "$(tc read /proc/sys/kernel/osrelease | tr -d '\n')" "$k8s" > "$d/product.json"
tc shutdown --wait=false || true
for _ in $(seq 1 60); do kill -0 "$(cat "$d/pid")" 2>/dev/null || break; sleep 2; done
vm_stop "$d"
g=$RT_GOLDEN/talos
[ ! -d "$g" ] || mv "$g" "/work/trash/golden-talos-$(date +%s)"
mkdir -p "$g"
mv "$d/disk.raw" "$g/disk.raw"
cp -r "$d/vars.fd" "$d/kubeconfig" "$d/config" "$d/product.json" "$d/cmdline.txt" "$g/"
log "talos: golden image ready at $g"
