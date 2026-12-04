#!/bin/bash
# Reruns on main after the field-test fixes (lane "fix"): the rows where the
# 1b29543 lane found kuberoot defects. Golden disk preparation follows the
# main lane: install, idle baseline, image cache, forensic base, cached W.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
lane=${FIX_LANE:-fix}
source "$FIELD_SCRIPTS/select-product.sh" "$lane"
export PRODUCT_DIR=$FIELD_ROOT/kuberoot-$lane
if ! test -f "$VM_DIR/golden-ready"; then
 if test -e "$VM_DIR" || test -e "$PRODUCT_DIR"; then printf 'Review interrupted fix-lane preparation: %s\n' "$VM_DIR" >&2; exit 2; fi
 date -u
 bash "$FIELD_SCRIPTS/prepare-kuberoot.sh"
 source "$FIELD_SCRIPTS/select-product.sh" "$lane"
 bash "$FIELD_SCRIPTS/run-baseline.sh"
 bash "$FIELD_SCRIPTS/stop-dut.sh" "$VM_DIR"
 bash "$FIELD_SCRIPTS/prepare-boot-baseline.sh"
 qemu-img convert -c -f raw -O qcow2 "$VM_DIR/system.raw" "$VM_DIR/cold-boot-forensic-base.qcow2"
 qemu-img compare -f raw -F qcow2 "$VM_DIR/system.raw" "$VM_DIR/cold-boot-forensic-base.qcow2"
 sha256sum "$VM_DIR/cold-boot-forensic-base.qcow2" > "$VM_DIR/cold-boot-forensic-base.qcow2.sha256"
 bash "$FIELD_SCRIPTS/prepare-workload-golden.sh"
 touch "$VM_DIR/golden-ready"
fi
date -u
LANES=$lane bash "$FIELD_SCRIPTS/run-storage-tests.sh"
date -u
LANES=$lane bash "$FIELD_SCRIPTS/run-replacement-tests.sh"
date -u
FLEET_LANE=$lane bash "$FIELD_SCRIPTS/run-fleet-tests.sh"
date -u
printf 'Fix lane %s finished.\n' "$lane"
