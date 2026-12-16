#!/bin/bash
# RT-B1..RT-B5 of one lane in one boot (test-suites/rt.md), each a results
# line of its own:
#   RT-B1  idle node: cyclictest from a Guaranteed pod on one whole CPU
#   RT-B2  housekeeping load: stress-ng --cpu 2 --vm 1 --vm-bytes 256M --io 1
#          and hackbench in a loop, in a Burstable pod (where the kubelet's
#          shared pool puts it is recorded)
#   RT-B3  network and disk load: iperf3 from the plant to a pod on the
#          node's network, fio 4k random writes on the node's disk; device
#          interrupts on CPUs 2-3 counted over the test
#   RT-B4  Kubernetes churn: a pod created and deleted every second, a
#          ConfigMap patched in a loop, a new 100 MB image pulled each minute
#   RT-B5  P1 at 1 kHz and 4 kHz, idle and under the RT-B2 load
#   RT6    P1 at 1 kHz under the RT-B4 churn
# Measurement slots: BENCH_SECONDS (300) for cyclictest, P1_SECONDS (180).
# BENCH_UNTIL=RT-B3 stops after RT-B3.
# Usage: rt-bench.sh <lane> <round> <order>
set -euo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:?lane}; round=${2:-0}; order=${3:-0}
SECS=${BENCH_SECONDS:-300}; P1S=${P1_SECONDS:-180}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/bench/$p-r$round-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all
trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-9000} "$out"

log "$p: boot"
if ! dut_up "$p"; then
  echo "$p: cluster not up after boot" > "$out/boot-failure.txt"
  dut_repair "$p" "$out" || { log "$p: no cluster, nothing measured"; python3 "$RT_SCRIPTS/bench-record.py" "$p" "$out" "$round" "$order" RT-BOOT; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null
  kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null
  until_ok 180 kc -n rt-field get serviceaccount default
fi
cp "$RUN/pinning.json" "$out/dut-pinning.json" 2>/dev/null || true
cp "$RUN/product.json" "$out/product.json" 2>/dev/null || true

# The node's own view, read through a privileged pod with the host's PID
# namespace: interrupts per CPU and where tasks run.
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: observer}
spec:
  hostPID: true
  containers:
  - name: o
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: [/bin/sleep, "86400"]
    securityContext: {privileged: true}
YAML
until_ok 300 kc -n rt-field exec observer -- true
irqs() { kc -n rt-field exec observer -- cat /proc/interrupts > "$1" 2>/dev/null || true; }

# Container runtimes mask /proc/interrupts, so the probe reads the same
# counts from /sys/kernel/irq in /proc/interrupts' layout: a line of one
# column per CPU, then "<irq>: <count per CPU> <first action>".
IRQSNAP="irqsnap() { tr , ' ' < /sys/kernel/irq/0/per_cpu_count; for d in /sys/kernel/irq/*; do a=\$(cut -d, -f1 \$d/actions); echo \${d##*/}: \$(tr , ' ' < \$d/per_cpu_count) \${a:--}; done; }"
# measure <test id>: cyclictest from a Guaranteed pod on one whole CPU,
# with kuberoot's LatencyTest arguments; JSON, the pod's CPU and the
# interrupts it saw while holding that CPU kept.
measure() {
  local t=$1
  irqs "$out/$t-irqs-before.txt"
  local before; before=$(pod_cpustat)
  probe_pod ct 1 /bin/sh -c "$IRQSNAP; c=\$(awk '/Cpus_allowed_list/{print \$2}' /proc/self/status); echo cpus=\$c >&2; irqsnap > /tmp/i0; cyclictest --mlockall --policy=fifo --priority=95 --interval=1000 --threads -a \$c --mainaffinity=\$c --duration=${SECS}s --histogram=10000 --quiet --json=/tmp/ct.json >/dev/null 2>/tmp/ct.err; echo rc=\$? >&2; irqsnap > /tmp/i1; cat /tmp/ct.err >&2; echo '#IRQ0'; cat /tmp/i0; echo '#IRQ1'; cat /tmp/i1; echo '#JSON'; cat /tmp/ct.json"
  # Where the load runs once the probe holds its CPU (the shared pool
  # shrinks when a CPU is given out).
  sleep 15
  kc -n rt-field get pod load >/dev/null 2>&1 && kc -n rt-field exec load -- sh -c 'for t in /proc/[0-9]*; do grep -h Cpus_allowed_list $t/status 2>/dev/null; done | sort | uniq -c' > "$out/$t-load-cpus.txt" 2>&1
  kc -n rt-field exec ct -- sh -c 'grep Cpus_allowed_list /proc/1/status' > "$out/$t-probe-cpus.txt" 2>&1 || true
  pod_wait_done ct $((SECS + 600)) > "$out/$t-phase.txt" || true
  cpustat_delta "$before" "$(pod_cpustat)" > "$out/$t-cpustat.json"
  irqs "$out/$t-irqs-after.txt"
  kc -n rt-field logs ct > "$out/$t-ct.log" 2>&1 || true
  sed -n '/^#JSON$/,$p' "$out/$t-ct.log" | tail -n +2 > "$out/$t-cyclictest.json"
  # Interrupts while the probe held its CPU, read by the probe itself: the
  # outer snapshots also count the time before the CPU was given to it and
  # after it gave the CPU back, when the shared pool runs there by right.
  sed -n '/^#IRQ0$/,/^#IRQ1$/p' "$out/$t-ct.log" | sed '1d;$d' > "$out/$t-irqs-held-before.txt"
  sed -n '/^#IRQ1$/,/^#JSON$/p' "$out/$t-ct.log" | sed '1d;$d' > "$out/$t-irqs-held-after.txt"
  kc -n rt-field delete pod ct --wait=true >/dev/null 2>&1 || true
}
# load_on: the housekeeping load pod (Burstable).
load_on() {
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: load}
spec:
  containers:
  - name: load
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: [/bin/sh, -c, "stress-ng --cpu 2 --vm 1 --vm-bytes 256M --io 1 --timeout 0 >/dev/null 2>&1 & while :; do hackbench -l 2000 -g 4 >/dev/null 2>&1; done"]
    resources:
      requests: {cpu: 100m, memory: 300Mi}
YAML
  until_ok 300 kc -n rt-field exec load -- true
  sleep 5
  kc -n rt-field exec load -- sh -c 'grep Cpus_allowed_list /proc/1/status; for t in /proc/[0-9]*; do grep -h Cpus_allowed_list $t/status 2>/dev/null; done | sort | uniq -c' > "$1" 2>&1 || true
}
load_off() { kc -n rt-field delete pod load --grace-period=0 --wait=true >/dev/null 2>&1 || true; }

# The probe image is pulled once before anything is measured.
probe_pod pull 1 /bin/true; pod_wait_done pull 900 >/dev/null || true; kc -n rt-field delete pod pull --wait=true >/dev/null

log "$p: RT-B1 idle"
measure RT-B1
python3 "$RT_SCRIPTS/bench-record.py" "$p" "$out" "$round" "$order" RT-B1

log "$p: RT-B2 housekeeping load"
load_on "$out/RT-B2-load-cpus-at-start.txt"
measure RT-B2
load_off
python3 "$RT_SCRIPTS/bench-record.py" "$p" "$out" "$round" "$order" RT-B2

log "$p: RT-B3 network and disk load"
plant_up
gssh plant 'command -v iperf3 >/dev/null || sudo apt-get install -y -qq iperf3 >/dev/null' || true
# The iperf3 server is a Burstable pod on the node's network: the only
# whole CPU a pod can get is the one cyclictest takes. The load pods ask for
# little CPU so that whole CPU fits on the smallest node (CentOS).
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: iperf}
spec:
  hostNetwork: true
  containers:
  - name: iperf
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: [/usr/bin/iperf3, -s]
    resources:
      requests: {cpu: 10m, memory: 64Mi}
YAML
until_ok 300 kc -n rt-field exec iperf -- true
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: fio}
spec:
  containers:
  - name: fio
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: [/usr/bin/fio, --name=rw, --filename=/data/fio.bin, --size=256M, --rw=randwrite, --bs=4k, --direct=1, --ioengine=psync, --time_based, --runtime=86400]
    resources:
      requests: {cpu: 10m, memory: 128Mi}
    volumeMounts: [{name: data, mountPath: /data}]
  volumes:
  - name: data
    hostPath: {path: /var/lib/rt-field-fio, type: DirectoryOrCreate}
YAML
until_ok 300 kc -n rt-field exec fio -- true
( gssh plant "iperf3 -c 10.79.0.11 -t $SECS -b 1G -J" > "$out/RT-B3-iperf3.json" 2>&1 || true ) &
ip=$!
measure RT-B3
wait $ip || true
kc -n rt-field delete pod fio iperf --grace-period=0 --wait=true >/dev/null 2>&1 || true
python3 "$RT_SCRIPTS/bench-record.py" "$p" "$out" "$round" "$order" RT-B3
# BENCH_UNTIL=RT-B3 re-measures RT-B1..RT-B3 alone.
[ "${BENCH_UNTIL:-}" != RT-B3 ] || { log "$p: stopped after RT-B3 (BENCH_UNTIL)"; exit 0; }

log "$p: RT-B4 Kubernetes churn"
taskset -c "$PIN_LOAD" "$RT_SCRIPTS/churn.sh" "$RUN/kubeconfig" "$out/RT-B4-churn.log" &
cp=$!
measure RT-B4
kill "$cp" 2>/dev/null || true; wait "$cp" 2>/dev/null || true
kc -n rt-field delete pod -l churn=1 --grace-period=0 --wait=false >/dev/null 2>&1 || true
python3 "$RT_SCRIPTS/bench-record.py" "$p" "$out" "$round" "$order" RT-B4

log "$p: RT-B5 P1"
gscp plant "$RT_ROOT/bin/p1" /tmp/p1
p1run() { # p1run <test label> <rate>
  local t=$1 rate=$2 before
  PROBE_HOSTNET=1 probe_pod p1-ctl 1 /usr/bin/p1 ctl --port 9000 --prio 80
  kc -n rt-field wait --for=condition=Ready pod/p1-ctl --timeout=300s >/dev/null
  sleep 3
  before=$(pod_cpustat)
  gssh plant "sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate $rate --duration $P1S --out /tmp/p1.json --trace /tmp/p1.csv" > "$out/$t-p1.json" || true
  cpustat_delta "$before" "$(pod_cpustat)" > "$out/$t-cpustat.json"
  gssh plant 'cat /tmp/p1.csv' > "$out/$t-p1-trace.csv" || true
  kc -n rt-field logs p1-ctl > "$out/$t-p1-ctl.log" 2>&1 || true
  kc -n rt-field delete pod p1-ctl --wait=true >/dev/null 2>&1 || true
  python3 "$RT_SCRIPTS/bench-record.py" "$p" "$out" "$round" "$order" "${P1_TEST:-RT-B5}" "$t" "$rate"
}
p1run RT-B5-1k-idle 1000
p1run RT-B5-4k-idle 4000
load_on "$out/RT-B5-load-cpus-at-start.txt"
p1run RT-B5-1k-load 1000
p1run RT-B5-4k-load 4000
load_off
# RT6: P1 at 1 kHz under RT-B4's churn.
taskset -c "$PIN_LOAD" "$RT_SCRIPTS/churn.sh" "$RUN/kubeconfig" "$out/RT6-churn.log" &
cp=$!
P1_TEST=RT6 p1run RT6-1k-churn 1000
kill "$cp" 2>/dev/null || true; wait "$cp" 2>/dev/null || true
kc -n rt-field delete pod -l churn=1 --grace-period=0 --wait=false >/dev/null 2>&1 || true
plant_down
kc get events -A --sort-by=.lastTimestamp > "$out/events.txt" 2>/dev/null || true
log "$p: bench done ($out)"
