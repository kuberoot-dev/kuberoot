#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/lib.sh"
for lane in ${LANES:-main talos k3s};do
 source "$FIELD_SCRIPTS/select-product.sh" "$lane"
 export HA_ROOT=$FIELD_ROOT/ha-$lane
 # Three 4 GiB nodes: stop them however the lane ends, or the next lane cannot boot.
 trap 'for id in 1 2 3;do bash "$FIELD_SCRIPTS/ha-vm.sh" stop "$id" >/dev/null 2>&1 || true;done' EXIT
 test ! -f "$HA_ROOT/E7/published" || continue
 if test -e "$HA_ROOT/E7";then
  printf 'Review interrupted E7 trial before reuse: %s\n' "$HA_ROOT/E7" >&2;exit 2
 fi
 if [[ $lane == fix* ]];then
  # A fresh cluster of the fix build; preparation leaves its nodes running.
  if test -f "$HA_ROOT/prepared";then for id in 1 2 3;do bash "$FIELD_SCRIPTS/ha-vm.sh" start "$id";done
  else bash "$FIELD_SCRIPTS/prepare-ha-kuberoot.sh";touch "$HA_ROOT/prepared";fi
 elif [[ $lane == talos ]];then
  # A finished preparation leaves the nodes stopped after a later trial; start them.
  if test -f "$HA_ROOT/prepared";then for id in 1 2 3;do bash "$FIELD_SCRIPTS/ha-vm.sh" start "$id";done
  else bash "$FIELD_SCRIPTS/prepare-ha-talos.sh";fi
 else
  for id in 1 2 3;do bash "$FIELD_SCRIPTS/ha-vm.sh" start "$id";done
 fi
 export KUBECONFIG=$HA_ROOT/kubeconfig-1
 wait_nodes_ready 600
 export WORKLOAD_NODE=$(kubectl get nodes -o json | python3 -c 'import json,sys;print(next(n["metadata"]["name"] for n in json.load(sys.stdin)["items"] if any(a["address"]=="10.79.0.11" for a in n["status"]["addresses"])))')
 bash "$FIELD_SCRIPTS/deploy-workload.sh"
 # Only the guest cluster's diagnostic namespace, never workshop tenant labels.
 kubectl label namespace field pod-security.kubernetes.io/enforce=privileged --overwrite
 case $lane in
  main|fix*) export REPLACE_HOOK=$FIELD_SCRIPTS/replace-kuberoot-node.sh;;
  talos) export REPLACE_HOOK=$FIELD_SCRIPTS/replace-talos-node.sh;;
  k3s) export REPLACE_HOOK=$FIELD_SCRIPTS/replace-k3s-node.sh;;
 esac
 name=t-E7-$PRODUCT
 bash "$FIELD_SCRIPTS/capture.sh" "$name" "$FIELD_SCRIPTS/E7-scene.sh"
 python3 "$FIELD_SCRIPTS/publish-case.py" "$HA_ROOT/E7" "$name"
 for id in 1 2 3;do bash "$FIELD_SCRIPTS/ha-vm.sh" stop "$id";done
 for id in 1 2 3;do
  PRESERVED_DISK_OUTPUT=$HA_ROOT/n$id/after-E7.qcow2 bash "$FIELD_SCRIPTS/preserve-failed-disk.sh" "$HA_ROOT/n$id/system.raw" "$VM_DIR"
 done
 if test -f "$HA_ROOT/n3-retired/system.raw";then
  PRESERVED_DISK_OUTPUT=$HA_ROOT/n3-retired/retired-E7.qcow2 bash "$FIELD_SCRIPTS/preserve-failed-disk.sh" "$HA_ROOT/n3-retired/system.raw" "$VM_DIR"
 fi
 touch "$HA_ROOT/E7/published"
done
