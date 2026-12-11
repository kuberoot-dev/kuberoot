#!/bin/bash
# What stops the measuring thread under RT-B4's churn? Boots a lane, starts
# churn.sh, and runs cyclictest in a privileged Guaranteed pod on one whole
# CPU with the kernel's event tracing on (scheduler switches and wake-ups,
# migrations, hard and soft interrupts, work items, hrtimers, IPIs) and
# --breaktrace: the first wake-up later than RT_B4_BREAK_US (5000) stops
# the trace, whose last events on every CPU are kept with the tasks placed
# on the measured CPU. Diagnostic only: it records no result line.
# RT_TRACE_LOAD=io runs RT-B3's disk load (the fio pod) in place of the
# churn and adds the block layer's events, to see who issues I/O on the
# measured CPU. RT_MEMLOCK/RT_PREALLOC pass to the VM (lib.sh).
# Usage: rt-b4-trace.sh <lane> [seconds]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:?lane}; SECS=${2:-900}; BRK=${RT_B4_BREAK_US:-5000}; LOAD=${RT_TRACE_LOAD:-churn}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/b4-trace/$p-$LOAD${RT_MEMLOCK:+-memlock}-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all; pin_layout; trap '[ -z "${cp:-}" ] || kill $cp 2>/dev/null; vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-$((SECS + 3600))} "$out"
dut_up "$p" || { echo "$p: no cluster"; exit 1; }
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: trace}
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
      echo 0 > \$T/tracing_on; echo > \$T/trace; echo 16384 > \$T/buffer_size_kb
      for e in sched/sched_switch sched/sched_wakeup sched/sched_waking sched/sched_migrate_task irq/irq_handler_entry irq/irq_handler_exit irq/softirq_entry irq/softirq_exit workqueue/workqueue_execute_start workqueue/workqueue_execute_end timer/hrtimer_expire_entry timer/hrtimer_expire_exit ipi/ipi_send_cpu ipi/ipi_send_cpumask ipi/ipi_entry ipi/ipi_exit block/block_rq_issue block/block_rq_complete block/block_bio_queue; do
        echo 1 > \$T/events/\$e/enable 2>/dev/null || echo "no event \$e"
      done
      echo 1 > \$T/tracing_on
      cyclictest --mlockall --policy=fifo --priority=95 --interval=1000 -a \$c --mainaffinity=\$c --duration=${SECS}s -b $BRK --tracemark --quiet
      echo "cyclictest rc=\$? tracing_on=\$(cat \$T/tracing_on)"
      echo 0 > \$T/tracing_on
      echo '#TASKS'; ps -eo pid,psr,rtprio,ni,comm 2>/dev/null | awk -v c=\$c '\$2==c'
      echo '#INTERRUPTS'; cat /proc/interrupts
      echo '#CMDLINE'; cat /proc/cmdline
      echo '#WQ'; cat /sys/devices/virtual/workqueue/cpumask
      for i in 0 1 2 3; do echo "#TRACE cpu\$i"; tail -n 1500 \$T/per_cpu/cpu\$i/trace; done
    securityContext: {privileged: true}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
YAML
until_ok 300 sh -c "kubectl --kubeconfig $RUN/kubeconfig -n rt-field get pod trace -o jsonpath='{.status.phase}' | grep -q Running"
sleep 15
cp=
if [ "$LOAD" = io ]; then
  kc -n rt-field apply -f - >/dev/null <<YAML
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
else
  taskset -c "$PIN_LOAD" "$RT_SCRIPTS/churn.sh" "$RUN/kubeconfig" "$out/churn.log" & cp=$!
fi
cp /sys/fs/cgroup/memory.stat "$out/host-memory.stat.before"
pod_wait_done trace $((SECS + 300))
[ -z "$cp" ] || kill $cp 2>/dev/null
cp /sys/fs/cgroup/memory.stat "$out/host-memory.stat.after"
kc -n rt-field delete pod fio --grace-period=0 --wait=false >/dev/null 2>&1 || true
kc -n rt-field logs trace > "$out/trace.txt" 2>&1
grep -E "^measured|^cyclictest|^no event|^# Break|Thread" "$out/trace.txt" | head
grep -n "tracing_mark_write\|breaktrace\|hit latency" "$out/trace.txt" | head
awk '/#TRACE cpu2/{f=1} /#TRACE cpu3/{f=0} f && /block_rq_issue|block_bio_queue/' "$out/trace.txt" | awk '{print $1}' | sort | uniq -c | sort -rn | head > "$out/io-on-cpu2.txt"; cat "$out/io-on-cpu2.txt"
grep -E "^pgmajfault|^pgscan |^workingset_refault_file" "$out/host-memory.stat.before" "$out/host-memory.stat.after"
ls -la "$out"
