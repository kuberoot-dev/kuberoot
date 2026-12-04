#!/bin/bash
# Complete three-node topologies run one after another within the guest RAM cap.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
for lane in ${LANES:-main k3s talos}; do
 source "$FIELD_SCRIPTS/select-product.sh" "$lane"
 export HA_ROOT=$FIELD_ROOT/ha-$lane
 # E7 replaces a Talos node in ha-talos; E5 gets its own fresh cluster.
 [[ $lane != talos ]] || HA_ROOT=$FIELD_ROOT/ha-talos-e5
 test ! -f "$HA_ROOT/E5/published" || continue
 if test -e "$HA_ROOT/E5";then
  printf 'Review interrupted E5 trial before reuse: %s\n' "$HA_ROOT/E5" >&2;exit 2
 fi
 unset ETCD_LEADER
 if [[ $lane == main ]]; then
  export ARTIFACT_DIR=$FIELD_ROOT/build-main/out/amd64 KUBEROOT_VERSION=0.1.0-field-main.1b29543
  bash "$FIELD_SCRIPTS/prepare-ha-kuberoot.sh"
 elif [[ $lane == talos ]]; then
  if test -f "$HA_ROOT/prepared";then for id in 1 2 3;do bash "$FIELD_SCRIPTS/ha-vm.sh" start "$id";done
  else bash "$FIELD_SCRIPTS/prepare-ha-talos.sh";fi
  # Preparation ends with a reboot and waits only through node 1; E5 needs
  # every node's own API server to answer before the baseline.
  for id in 1 2 3;do
   for attempt in $(seq 1 120);do
    KUBECONFIG=$HA_ROOT/kubeconfig-$id kubectl --request-timeout=3s get --raw /readyz >/dev/null 2>&1 && break
    ((attempt < 120)) || { echo "node $id API server not ready" >&2; exit 1; }
    sleep 5
   done
  done
  # The etcd leader is the node whose member ID reappears as LEADER in etcd status.
  export ETCD_LEADER=$(TALOSCONFIG=$HA_ROOT/config/talosconfig talosctl --endpoints 127.0.0.1:25100 --nodes 10.79.0.11,10.79.0.12,10.79.0.13 etcd status | tee "$HA_ROOT/etcd-status.txt" | awk 'NR>1 {for(i=3;i<=NF;i++) if($i==$2){sub(/^10\.79\.0\.1/,"",$1); print $1; break}}')
  [[ $ETCD_LEADER =~ ^[123]$ ]] || { echo "no unique Talos etcd leader; see $HA_ROOT/etcd-status.txt" >&2; exit 1; }
 else
  # Preparation is not re-entrant; a finished one leaves observed-leader.json.
  test -f "$HA_ROOT/observed-leader.json" || bash "$FIELD_SCRIPTS/prepare-ha-k3s.sh"
  export ETCD_LEADER=$(python3 -c 'import json,os;print(json.load(open(os.environ["HA_ROOT"]+"/observed-leader.json"))["leader_node"])')
 fi
 name=t-E5-$PRODUCT
 bash "$FIELD_SCRIPTS/capture.sh" "$name" "$FIELD_SCRIPTS/E5-scene.sh"
 python3 "$FIELD_SCRIPTS/publish-case.py" "$HA_ROOT/E5" "$name"
 for id in 1 2 3; do bash "$FIELD_SCRIPTS/ha-vm.sh" stop "$id";done
 # Preserve exact node state as verified deltas. E7 materializes raw disks.
 for id in 1 2 3;do
  bash "$FIELD_SCRIPTS/preserve-failed-disk.sh" "$HA_ROOT/n$id/system.raw" "$VM_DIR"
 done
 touch "$HA_ROOT/E5/published"
done
