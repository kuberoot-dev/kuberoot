#!/bin/bash
# A check that P1 runs on a product: the controller in a Guaranteed pod on
# one whole CPU (host network, SCHED_FIFO 80, memory locked), the plant VM
# driving the cart-pole over the eth1 L2 segment.
# Usage: p1-check.sh <product> [rate Hz] [seconds]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:?product}; rate=${2:-1000}; secs=${3:-600}
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out=$RT_RESULTS/P1-check/$p-${rate}hz-$stamp
mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all
# Whatever happens below, the DUT does not outlive the run.
trap 'vm_stop_all' EXIT
log "$p: boot the DUT"
dut_up "$p" || { dut_repair "$p" "$out" && echo "$p: needed a manual repair after boot" || exit 1; }
kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null
kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null
# A namespace made seconds after the controllers start has no service
# account yet, and pods in it are refused until it does.
until_ok 180 kc -n rt-field get serviceaccount default
log "$p: controller pod"
PROBE_HOSTNET=1 probe_pod p1-ctl 1 /usr/bin/p1 ctl --port 9000 --prio 80
kc -n rt-field wait --for=condition=Ready pod/p1-ctl --timeout=300s
sleep 5
kc -n rt-field logs p1-ctl | head -3
kc -n rt-field get pod p1-ctl -o json > "$out/p1-ctl-pod.json"
log "$p: plant"
plant_up
gssh plant 'ping -c 3 -W 1 10.79.0.11' || true
before=$(pod_cpustat)
log "$p: P1 at $rate Hz for $secs s"
gssh plant "sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate $rate --duration $secs --out /tmp/p1.json --trace /tmp/p1.csv" > "$out/p1.json"
after=$(pod_cpustat)
gssh plant 'cat /tmp/p1.csv' > "$out/p1-trace.csv"
cp "$RUN/pinning.json" "$out/dut-pinning.json" 2>/dev/null || true
cp "$RT_ROOT/run/plant/pinning.json" "$out/plant-pinning.json" 2>/dev/null || true
cp "$RT_ROOT/pinning.txt" "$out/pinning.txt" 2>/dev/null || true
gssh plant 'uname -r; cat /proc/cmdline' > "$out/plant-kernel.txt"
kc -n rt-field logs p1-ctl > "$out/p1-ctl.log" || true
kc -n rt-field delete pod p1-ctl --wait=true >/dev/null
cpustat_delta "$before" "$after" > "$out/cpustat-delta.json"
plant_down
dut_down
python3 - "$p" "$rate" "$secs" "$out" <<'PY' | tee "$out/record.json"
import json, pathlib, sys
p, rate, secs, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), pathlib.Path(sys.argv[4])
r = json.loads((out / 'p1.json').read_text())
cs = json.loads((out / 'cpustat-delta.json').read_text())
prod = json.loads((pathlib.Path('/work/field-rt/golden') / p / 'product.json').read_text())
ok = r['falls'] == 0 and r['valid']
print(json.dumps({'test_id': 'P1-check', 'product': p, 'os': prod.get('os'), 'kernel': prod.get('kernel'),
  'kubernetes_version': prod.get('kubernetes_version'), 'round': 0, 'order': 0, 'vcpu': 4, 'ram_mib': 6144,
  'load': 'none', 'fault': 'none', 'rate_hz': rate, 'seconds': secs, 'samples': r['periods'],
  'deadline_misses': r['late'], 'longest_miss_run': r['longest_miss_run'], 'watchdog_trips': r['watchdog_trips'],
  'pendulum_falls': r['falls'], 'rtt_us': r['rtt_us'], 'plant': {k: r[k] for k in ('plant_late', 'plant_worst_wake_us', 'plant_rt', 'valid')},
  'host_noise': {'pod_cpu_stat_delta': cs}, 'quota_throttled': cs.get('nr_throttled', 0) > 0,
  'pass': ok, 'reason': None if ok else ('plant run invalid' if not r['valid'] else f"{r['falls']} falls"),
  'artifacts': str(out)}, sort_keys=True))
PY
result "$(cat "$out/record.json")"
