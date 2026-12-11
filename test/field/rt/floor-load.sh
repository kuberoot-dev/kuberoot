#!/bin/bash
# Is RT-B4's tail the stand's? The null VM's floor (noise_probe: rtla
# osnoise, then cyclictest on CPUs 2-3) while the stand does its own half of
# RT-B4's churn with no DUT running: a new 100 MB image made every minute
# (bulk-image.py, on the load CPU) and its blobs read back as the registry
# serves them, which keeps the pod's page cache at its memory limit.
# RT_PREALLOC=1 boots the null VM with its RAM allocated up front.
# Usage: floor-load.sh <label> [seconds]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
label=${1:?label}; secs=${2:-300}
out=$RT_RESULTS/floor-load/$label-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$out"
vm_stop_all
pin_layout
( m=0; while :; do m=$((m+1)); tag=floorload-$(date +%s)
    taskset -c "$PIN_LOAD" python3 "$RT_SCRIPTS/bulk-image.py" "$tag" > /dev/null 2>&1
    taskset -c "$PIN_LOAD" cat /work/field-rt/bulk/slot*/*.blob > /dev/null 2>&1
    echo "image $m $(date -u +%T)" >> "$out/load.log"; sleep 50; done ) &
lp=$!
trap 'kill $lp 2>/dev/null; vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-3600} "$out"
cp /sys/fs/cgroup/memory.stat "$out/memory.stat.before"; cat /sys/fs/cgroup/memory.pressure > "$out/memory.pressure.before"
noise_probe "$secs" "$out"
cp /sys/fs/cgroup/memory.stat "$out/memory.stat.after"; cat /sys/fs/cgroup/memory.pressure > "$out/memory.pressure.after"
python3 "$RT_SCRIPTS/ct-summary.py" "$out/cyclictest.json" | tee "$out/summary.json"
grep -A8 -i "cpu\b\|^ *[23] " "$out/osnoise.txt" | tail -6
