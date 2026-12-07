#!/bin/bash
# RT-B0 preflight of one product (test-suites/rt.md):
#   1. the round's noise floor: 5 minutes of rtla osnoise and cyclictest on
#      an idle null VM (noise_probe), with the pod's CFS throttling;
#   2. a fresh clone of the product's golden disk boots as the DUT;
#   3. the node's settings, read by one inspector pod on every product:
#      kernel and command line, nohz_full/isolated, IRQ affinity, sysctls,
#      clocksource, CONFIG_RT_GROUP_SCHED, CPU and memory manager state, and
#      the kubelet's own configuration (/configz);
#   4. whether a Guaranteed pod with CAP_SYS_NICE may run SCHED_FIFO;
#   5. cyclictest for 5 minutes from a Guaranteed pod on 2 whole CPUs,
#      with kuberoot's LatencyTest arguments, on the idle node.
# One line per product goes to results/rt.jsonl; the evidence stays in
# results/RT-B0/<product>-<time>/.
# Usage: rt-b0-preflight.sh <product> [round] [order]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:?product}; round=${2:-0}; order=${3:-0}
SECS=${PREFLIGHT_SECONDS:-300}
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out=$RT_RESULTS/RT-B0/$p-$stamp
mkdir -p "$out"
exec > >(tee -a "$out/run.log") 2>&1
vm_stop_all

log "$p: noise floor (${SECS}s osnoise + ${SECS}s cyclictest on the null VM)"
noise_probe "$SECS" "$out/floor" || echo "noise probe failed" > "$out/floor/error"

log "$p: boot the DUT"
dut_up "$p"
kc get nodes -o wide > "$out/nodes.txt"
node=$(kc get nodes -o jsonpath='{.items[0].metadata.name}')
kc get --raw "/api/v1/nodes/$node/proxy/configz" > "$out/configz.json"
kc version -o json > "$out/version.json" || true

log "$p: settings"
kc -n rt-field create configmap inspect --from-file=inspect.sh="$RT_SCRIPTS/inspect.sh" --dry-run=client -o yaml | kc apply -f - >/dev/null
kc -n rt-field delete pod inspect --ignore-not-found --wait=true >/dev/null
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: inspect}
spec:
  restartPolicy: Never
  hostPID: true
  hostNetwork: true
  containers:
  - name: inspect
    image: ${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v1}
    imagePullPolicy: IfNotPresent
    command: [/bin/sh, /scripts/inspect.sh]
    securityContext: {privileged: true}
    volumeMounts:
    - {name: host, mountPath: /host, readOnly: true}
    - {name: scripts, mountPath: /scripts}
  volumes:
  - name: host
    hostPath: {path: /}
  - name: scripts
    configMap: {name: inspect}
YAML
pod_wait_done inspect 300 > "$out/inspect.phase"
kc -n rt-field logs inspect > "$out/settings.tsv" || true
kc -n rt-field delete pod inspect --wait=false >/dev/null

log "$p: SCHED_FIFO in a Guaranteed pod"
probe_pod rtcheck 2 /usr/bin/rtcheck
pod_wait_done rtcheck 300 > "$out/rtcheck.phase"
kc -n rt-field logs rtcheck > "$out/rtcheck.json" || true
kc -n rt-field get pod rtcheck -o json > "$out/rtcheck-pod.json"
kc -n rt-field delete pod rtcheck --wait=true >/dev/null

log "$p: cyclictest ${SECS}s on the pod's CPUs, idle node"
probe_pod cyclictest 2 /bin/sh -c "c=\$(awk '/Cpus_allowed_list/{print \$2}' /proc/self/status); echo cpus=\$c >&2; cyclictest --mlockall --policy=fifo --priority=95 --interval=1000 --threads -a \$c --mainaffinity=\$c --duration=${SECS}s --histogram=10000 --quiet --json=/tmp/ct.json >&2 && cat /tmp/ct.json"
before=$(pod_cpustat)
pod_wait_done cyclictest $((SECS + 600)) > "$out/cyclictest.phase"
after=$(pod_cpustat)
cpustat_delta "$before" "$after" > "$out/cyclictest-cpustat-delta.json"
kc -n rt-field logs cyclictest > "$out/cyclictest.json" 2>/dev/null || true
kc -n rt-field logs cyclictest 2>&1 >/dev/null | head -5 > "$out/cyclictest.err" || true
kc -n rt-field delete pod cyclictest --wait=true >/dev/null
kc get events -A --sort-by=.lastTimestamp > "$out/events.txt" || true

dut_down
cp "$RUN/serial.log" "$out/serial.log" 2>/dev/null || true
cp "$RUN/product.json" "$out/product.json" 2>/dev/null || true
cp "$RUN/boot-to-ready-seconds" "$out/" 2>/dev/null || true
python3 "$RT_SCRIPTS/b0-record.py" "$p" "$out" "$round" "$order" | tee "$out/record.json"
result "$(cat "$out/record.json")"
log "$p: RT-B0 done ($out)"
