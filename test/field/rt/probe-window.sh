#!/bin/bash
# One-off probe: how long do shared-pool pods keep running on a CPU the
# kubelet has just given to a Guaranteed pod? With RT-B2's and RT-B3's load
# already running, an observer pod of the shared pool turns tracing on for
# CPU 2 alone, then a Guaranteed pod of one whole CPU is created. The trace
# covers the moment of the hand-over, which a trace started inside the new
# pod cannot. Diagnostic only.
# Usage: probe-window.sh <lane> [repeats]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:?lane}; N=${2:-3}; HOLD_S=${HOLD_S:-30}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/probe-window/$p-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all; pin_layout; trap 'vm_stop_all' EXIT
test_deadline ${RT_TEST_TIMEOUT:-3600} "$out"
dut_up "$p" || { echo "$p: no cluster"; exit 1; }
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: observer}
spec:
  hostPID: true
  containers:
  - {name: o, image: $PROBE_IMAGE, command: [/bin/sleep, "86400"], securityContext: {privileged: true}}
---
apiVersion: v1
kind: Pod
metadata: {name: load}
spec:
  containers:
  - name: load
    image: $PROBE_IMAGE
    command: [/bin/sh, -c, "stress-ng --cpu 2 --vm 1 --vm-bytes 256M --io 1 --timeout 0 >/dev/null 2>&1 & while :; do hackbench -l 2000 -g 4 >/dev/null 2>&1; done"]
    resources: {requests: {cpu: 100m, memory: 300Mi}}
---
apiVersion: v1
kind: Pod
metadata: {name: fio}
spec:
  containers:
  - name: fio
    image: $PROBE_IMAGE
    command: [/usr/bin/fio, --name=rw, --filename=/data/fio.bin, --size=256M, --rw=randwrite, --bs=4k, --direct=1, --ioengine=psync, --time_based, --runtime=86400]
    resources: {requests: {cpu: 100m, memory: 128Mi}}
    volumeMounts: [{name: data, mountPath: /data}]
  volumes:
  - name: data
    hostPath: {path: /var/lib/rt-field-fio, type: DirectoryOrCreate}
YAML
until_ok 300 kc -n rt-field exec observer -- true
until_ok 300 kc -n rt-field exec fio -- true
if [ -n "${IPERF:-}" ]; then
  # RT-B3's network load as well: an iperf3 server on the node, fed from the plant.
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: iperf}
spec:
  hostNetwork: true
  containers:
  - {name: iperf, image: $PROBE_IMAGE, command: [/usr/bin/iperf3, -s], resources: {requests: {cpu: 10m, memory: 64Mi}}}
YAML
  until_ok 300 kc -n rt-field exec iperf -- true
  plant_up
  ( gssh plant "iperf3 -c 10.79.0.11 -t $(( N * (HOLD_S + 120) + 120 )) -b 1G" > "$out/iperf3.txt" 2>&1 || true ) &
fi
sleep 20
# lib.sh sets -e: a probe step that finds nothing must not end the run.
ob() { kc -n rt-field exec observer -- sh -c "$1" 2>&1 || true; }
ob 'cat $(dirname $(grep -lx kubelet /proc/[0-9]*/comm | head -1))/cmdline | tr "\0" " "; echo; for f in /var/lib/kubelet/config.yaml /etc/kubernetes/kubelet.yaml $(ls /var/lib/kuberoot/*kubelet* 2>/dev/null); do [ -f $f ] && { echo "== $f"; grep -i -E "cpuManager|reserved" $f; }; done' > "$out/kubelet.txt"
for i in $(seq 1 "$N"); do
  ob 'T=/sys/kernel/tracing; [ -e $T/trace ] || mount -t tracefs nodev $T; echo 0 > $T/tracing_on; echo > $T/trace; echo 65536 > $T/buffer_size_kb; echo 4 > $T/tracing_cpumask
      for e in sched/sched_switch block/block_bio_queue irq/irq_handler_entry; do echo 1 > $T/events/$e/enable; done; echo 1 > $T/tracing_on; echo started $(cut -d" " -f1 /proc/uptime)'
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: hold}
spec:
  containers:
  - name: h
    image: $PROBE_IMAGE
    command: [/bin/sh, -c, "echo running \$(cut -d' ' -f1 /proc/uptime) cpus \$(awk '/Cpus_allowed_list/{print \$2}' /proc/self/status); exec sleep 3600"]
    resources: {requests: {cpu: "1", memory: 64Mi}, limits: {cpu: "1", memory: 64Mi}}
YAML
  until_ok 300 kc -n rt-field exec hold -- true
  sleep "$HOLD_S"
  ob 'T=/sys/kernel/tracing; echo 0 > $T/tracing_on; cat $T/per_cpu/cpu2/trace' > "$out/trace-$i.txt"
  kc -n rt-field logs hold > "$out/hold-$i.txt" 2>&1 || true
  kc -n rt-field delete pod hold --grace-period=0 --wait=true >/dev/null 2>&1 || true
  # The hand-over: from the first event of the hold pod's own process on
  # CPU 2 to the last switch to a load task there.
  python3 - "$out/trace-$i.txt" "$out/hold-$i.txt" <<'PY' | tee "$out/window-$i.txt"
import re, sys
ev = [l for l in open(sys.argv[1]) if not l.startswith('#')]
load = re.compile(r'next_comm=(fio|stress-ng\S*|hackbench)')
ts = lambda l: float(re.search(r'\s(\d+\.\d+):', l).group(1))
held = open(sys.argv[2]).read().split()
t0 = float(held[1]) if len(held) > 1 and held[0] == 'running' else None
lt = [ts(l) for l in ev if load.search(l)]
after = [t for t in lt if t0 is not None and t >= t0]
bios = sum(1 for l in ev if 'block_bio_queue' in l and (t0 is None or ts(l) >= t0))
irqs = sum(1 for l in ev if 'irq_handler_entry' in l and 'virtio2-req' in l and (t0 is None or ts(l) >= t0))
from collections import Counter
who = Counter(re.match(r'\s*(.+?)-\d+\s+\[', l).group(1) for l in ev if 'block_bio_queue' in l and (t0 is None or ts(l) >= t0))
late = [ts(l) for l in ev if 'irq_handler_entry' in l and 'virtio2-req' in l and t0 is not None and ts(l) >= t0 + 2]
print(f"submitters {dict(who.most_common(6))}; disk irqs later than 2 s after the start {len(late)}")
print(f"hold pod running at {t0}; load on CPU 2 until {max(after) if after else None}; "
      f"window {round(max(after) - t0, 3) if after else 0} s; bios from CPU 2 {bios}; disk irqs {irqs}")
PY
done
kc -n rt-field delete pod observer load fio iperf --grace-period=0 --wait=false >/dev/null 2>&1
log "$p: probe done ($out)"
