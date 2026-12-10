#!/bin/bash
# The stand's noise floor on its own: the null VM probe (noise_probe) plus
# the host's interrupts on the stand's CPUs over the same time, read from
# the host's /proc/interrupts (not namespaced), and the pod's CFS counters.
# Usage: floor.sh [seconds]
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_stand
secs=${1:-300}
out=$RT_RESULTS/floor/$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$out"
vm_stop_all
cat /proc/interrupts > "$out/interrupts-before.txt"
noise_probe "$secs" "$out"
cat /proc/interrupts > "$out/interrupts-after.txt"
python3 - "$out" "$(cat /sys/fs/cgroup/cpuset.cpus.effective)" <<'PY' | tee "$out/host-irqs-on-stand-cpus.txt"
import pathlib, sys
out, cpuset = pathlib.Path(sys.argv[1]), sys.argv[2]
def parse(s):
    r = []
    for p in s.split(','):
        a, _, b = p.partition('-'); r += range(int(a), int(b or a) + 1)
    return r
mine = parse(cpuset)
def read(f):
    # /proc/interrupts: a header of CPU names, then per line the IRQ, one
    # count per CPU and a description; ERR/MIS lines carry one count only.
    lines = f.read_text().splitlines()
    if not lines:  # the container runtime may hide the host's interrupts
        return {}
    ncpu = len(lines[0].split())
    d = {}
    for l in lines[1:]:
        f_ = l.split()
        if len(f_) < ncpu + 1 or not all(x.isdigit() for x in f_[1:1 + ncpu]):
            continue
        d[f_[0].rstrip(':') + ' ' + ' '.join(f_[1 + ncpu:])[:60]] = [int(x) for x in f_[1:1 + ncpu]]
    return d
a, b = read(out / 'interrupts-before.txt'), read(out / 'interrupts-after.txt')
if not b:
    print('host /proc/interrupts is empty in this pod: host interrupts not visible')
for k in b:
    if k not in a: continue
    delta = {c: b[k][c] - a[k][c] for c in mine if b[k][c] - a[k][c] > 0}
    if delta:
        print(k, ' '.join(f'cpu{c}:{n}' for c, n in sorted(delta.items())))
PY
python3 "$RT_SCRIPTS/ct-summary.py" "$out/cyclictest.json" | tee "$out/cyclictest-summary.json"
cat "$out/cpustat-delta.json"
tail -4 "$out/osnoise.txt"
# One results line per floor: the round it belongs to (second argument).
python3 - "$out" "${2:-0}" <<'PY'
import json, pathlib, sys
out, rnd = pathlib.Path(sys.argv[1]), int(sys.argv[2])
ct = json.loads((out / 'cyclictest-summary.json').read_text()) if (out / 'cyclictest-summary.json').exists() else None
cs = json.loads((out / 'cpustat-delta.json').read_text()) if (out / 'cpustat-delta.json').exists() else {}
rec = {'test_id': 'FLOOR', 'product': 'null', 'round': rnd, 'cyclictest': ct, 'samples': ((ct or {}).get('all') or {}).get('samples'),
       'osnoise': (out / 'osnoise.txt').read_text()[-1200:] if (out / 'osnoise.txt').exists() else None,
       'host_noise': {'pod_cpu_stat_delta': cs}, 'quota_throttled': cs.get('nr_throttled', 0) > 0, 'artifacts': str(out),
       'pass': ct is not None, 'reason': None if ct else 'no cyclictest result'}
with open('/work/field-rt/results/rt.jsonl', 'a') as f:
    f.write(json.dumps(rec, sort_keys=True) + '\n')
PY
