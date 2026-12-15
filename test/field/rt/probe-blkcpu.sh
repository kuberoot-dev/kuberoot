#!/bin/bash
# One-off probe: who issues block I/O on the measured real-time CPU while
# RT-B2/RT-B3 load runs? The idle test shows no disk interrupts on that CPU,
# the loaded tests show thousands. Traces only the measured CPU: block
# events with stacks, work items, context switches. Diagnostic only.
# Usage: probe-blkcpu.sh <lane> [seconds]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:?lane}; SECS=${2:-300}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/probe-blkcpu/$p${LOAD_FIRST:+-loadfirst}-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all; pin_layout; trap 'vm_stop_all' EXIT
test_deadline ${RT_TEST_TIMEOUT:-$((SECS + 2400))} "$out"
dut_up "$p" || { echo "$p: no cluster"; exit 1; }
log "$p: node is up"
start_trace() {
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: blktrace}
spec:
  restartPolicy: Never
  hostPID: true
  containers:
  - name: t
    image: $PROBE_IMAGE
    command:
    - /bin/sh
    - -c
    - |
      T=/sys/kernel/tracing
      [ -e \$T/trace ] || mount -t tracefs nodev \$T
      c=\$(awk '/Cpus_allowed_list/{print \$2}' /proc/self/status)
      echo "measured cpu \$c"
      echo 0 > \$T/tracing_on; echo > \$T/trace; echo 32768 > \$T/buffer_size_kb
      printf '%x' \$((1 << c)) > \$T/tracing_cpumask
      for e in block/block_bio_queue block/block_rq_issue block/block_rq_complete block/block_plug block/block_unplug irq/irq_handler_entry workqueue/workqueue_execute_start sched/sched_switch sched/sched_migrate_task; do
        echo 1 > \$T/events/\$e/enable 2>/dev/null || echo "no event \$e"
      done
      echo stacktrace > \$T/events/block/block_bio_queue/trigger 2>/dev/null || echo "no stacktrace trigger"
      echo stacktrace > \$T/events/block/block_rq_issue/trigger 2>/dev/null || true
      echo 1 > \$T/tracing_on
      sleep $SECS
      echo 0 > \$T/tracing_on
      echo '#INTERRUPTS'; grep -E 'CPU0|virtio' /proc/interrupts
      echo '#TASKS'; ps -eo pid,psr,rtprio,ni,comm 2>/dev/null | awk -v c=\$c '\$2==c'
      echo '#WQ'; cat /sys/devices/virtual/workqueue/cpumask
      echo '#DM'; ls /sys/block; for d in /sys/block/dm-*; do [ -e \$d/dm/name ] && echo "\$d \$(cat \$d/dm/name)"; done; dmsetup table 2>/dev/null
      echo '#TRACE'; cat \$T/per_cpu/cpu\$c/trace
    securityContext: {privileged: true}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
YAML
until_ok 300 sh -c "kubectl --kubeconfig $RUN/kubeconfig -n rt-field get pod blktrace -o jsonpath='{.status.phase}' | grep -q Running"
sleep 5
}
start_load() {
# The RT-B2 housekeeping load and the RT-B3 disk load together.
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: load}
spec:
  containers:
  - name: load
    image: $PROBE_IMAGE
    command: [/bin/sh, -c, "stress-ng --cpu 2 --vm 1 --vm-bytes 256M --io 1 --timeout 0 >/dev/null 2>&1 & while :; do hackbench -l 2000 -g 4 >/dev/null 2>&1; done"]
    resources:
      requests: {cpu: 100m, memory: 300Mi}
---
apiVersion: v1
kind: Pod
metadata: {name: fio}
spec:
  containers:
  - name: fio
    image: $PROBE_IMAGE
    command: [/usr/bin/fio, --name=rw, --filename=/data/fio.bin, --size=256M, --rw=randwrite, --bs=4k, --direct=1, --ioengine=psync, --time_based, --runtime=86400]
    resources:
      requests: {cpu: 100m, memory: 128Mi}
    volumeMounts: [{name: data, mountPath: /data}]
  volumes:
  - name: data
    hostPath: {path: /var/lib/rt-field-fio, type: DirectoryOrCreate}
YAML
}
if [ "${LOAD_FIRST:-0}" = 1 ]; then start_load; until_ok 300 kc -n rt-field exec fio -- true; sleep 20; start_trace; else start_trace; start_load; fi
pod_wait_done blktrace $((SECS + 600))
kc -n rt-field logs blktrace > "$out/trace.txt" 2>&1
kc -n rt-field delete pod load fio blktrace --grace-period=0 --wait=false >/dev/null 2>&1 || true
sed -n '/^#TRACE/,$p' "$out/trace.txt" | grep -E 'block_bio_queue|block_rq_issue' | awk '{print $1}' | sort | uniq -c | sort -rn | head -20 | tee "$out/issuers.txt" || true
sed -n '/^#TRACE/,$p' "$out/trace.txt" | grep -E 'workqueue_execute_start' | grep -o 'function=[^ ]*' | sort | uniq -c | sort -rn | head -20 | tee "$out/work.txt" || true
log "$p: probe done ($out)"
