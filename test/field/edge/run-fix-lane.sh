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
# FIX_TESTS picks the trials to rerun on this build.
for tests in ${FIX_TESTS:-storage replacement fleet};do
 date -u
 case $tests in
  storage) LANES=$lane bash "$FIELD_SCRIPTS/run-storage-tests.sh";;
  replacement) LANES=$lane bash "$FIELD_SCRIPTS/run-replacement-tests.sh";;
  fleet) FLEET_LANE=$lane bash "$FIELD_SCRIPTS/run-fleet-tests.sh";;
  window) LANES=$lane bash "$FIELD_SCRIPTS/run-window-tests.sh";;
  upgrade)
   # E2 on this build, with the application health checks that the
   # pod-network and wrong-content faults need, and a healthy control.
   if ! test -f "$FIELD_ROOT/fault-build-$lane/done";then
    FAULT_MODES="healthy-control init-crash pod-network wrong-content incompatible-state" bash "$FIELD_SCRIPTS/build-fault-bundles.sh" "$FIELD_ROOT/build-$lane/out/amd64" "$lane"
    bash "$FIELD_SCRIPTS/prepare-negative-bundles.sh" "$lane"
    touch "$FIELD_ROOT/fault-build-$lane/done"
   fi
   HEALTH_CHECKS_FILE=$FIELD_SCRIPTS/application-health-checks.json UPGRADE_CASES="healthy-control init-crash pod-network wrong-content incompatible-state tampered untrusted" bash "$FIELD_SCRIPTS/run-upgrade-kuberoot.sh" "$lane";;
  *) printf 'Unknown FIX_TESTS entry: %s\n' "$tests" >&2; exit 2;;
 esac
done
date -u
printf 'Fix lane %s finished.\n' "$lane"
