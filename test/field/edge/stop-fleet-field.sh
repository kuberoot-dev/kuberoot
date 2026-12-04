#!/bin/bash
# Stop what prepare-fleet-field.sh started: the manager supervisors first, so
# that they do not restart the managers, then the managers and the fleet VMs.
# The disks stay; later lanes need the guest memory back.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
F=$FIELD_ROOT/fleet-field
test -d "$F" || exit 0
for id in 1 2; do
 for p in "$F/manager-$id-supervisor.pid" "$F/manager-$id.pid"; do
  pid=$(cat "$p" 2>/dev/null) || continue
  kill "$pid" 2>/dev/null || true
 done
done
for vm in site-1 site-2 site-3 center-0 gateway-1 gateway-2 gateway-3; do
 D=$F/$vm
 test -S "$D/qmp.sock" && test -f "$D/pid" || continue
 python3 "$FIELD_SCRIPTS/qmp.py" "$D/qmp.sock" quit >/dev/null 2>&1 || true
done
# QEMU removes its pidfile when it exits cleanly.
for _ in $(seq 1 60); do
 left=$(for vm in site-1 site-2 site-3 center-0 gateway-1 gateway-2 gateway-3; do if test -f "$F/$vm/pid";then echo "$vm";fi; done)
 test -z "$left" && exit 0
 sleep 1
done
printf 'Fleet VMs still running: %s\n' $left >&2
exit 1
