#!/usr/bin/env python3
"""One results line of rt-bench.sh, appended to results/rt.jsonl.

  bench-record.py <lane> <evidence dir> <round> <order> <test> [label rate]

Tests: RT-BOOT (the cluster did not come up), RT-B1..RT-B4 (cyclictest from
a Guaranteed pod on one whole CPU, under the test's load), RT-B5 (one P1
run). Every line carries the stand's own CFS counters over the run and the
device interrupts that fired on CPUs 2-3 (from the node's /proc/interrupts).
Pass rules from test-suites/rt.md:
  RT-B2, RT-B4: p99.99 within 2x the same boot's RT-B1;
  RT-B3: no device interrupts on the CPU the probe held (the real-time
         CPU of the test; with one whole CPU per probe the other CPU of 2-3
         is in the shared pool, where the load itself runs, and its
         interrupts are recorded but not judged);
  RT-B5: 0 falls (and the run valid: the plant did not wake late);
  RT-B1: measured, no gate.
"""
import json, pathlib, subprocess, sys

lane, out, rnd, order, test = sys.argv[1], pathlib.Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
label = sys.argv[6] if len(sys.argv) > 6 else test
rate = int(sys.argv[7]) if len(sys.argv) > 7 else None
scripts = pathlib.Path(__file__).parent
results = pathlib.Path('/work/field-rt/results/rt.jsonl')


def load(p, default=None):
    try:
        return json.loads((out / p).read_text())
    except Exception:
        return default


def ct(t):
    f = out / f'{t}-cyclictest.json'
    if not f.exists() or f.stat().st_size == 0:
        return None
    # The pod's log interleaves its stderr (rc=, cyclictest's warnings)
    # with the report: keep the JSON object alone.
    text = f.read_text()
    try:
        obj, _ = json.JSONDecoder().raw_decode(text[text.index('{'):])
        f.write_text(json.dumps(obj))
    except ValueError:
        return None
    try:
        r = subprocess.run([sys.executable, str(scripts / 'ct-summary.py'), str(f)], capture_output=True, text=True, check=True)
        return json.loads(r.stdout)
    except Exception:
        return None


def irq_delta(t, kind=''):
    """Device interrupts (numbered IRQs) on CPU 2 and CPU 3 during the test."""
    def read(name):
        f = out / name
        if not f.exists():
            return None
        lines = f.read_text().splitlines()
        if not lines:
            return None
        ncpu = len(lines[0].split())
        d = {}
        for l in lines[1:]:
            x = l.split()
            if len(x) < ncpu + 1 or not x[0].rstrip(':').isdigit():
                continue
            d[x[0].rstrip(':') + ' ' + x[-1]] = [int(v) for v in x[1:1 + ncpu]]
        return d
    a, b = read(f'{t}-irqs{kind}-before.txt'), read(f'{t}-irqs{kind}-after.txt')
    if a is None or b is None:
        return None
    out_ = {}
    for k, v in b.items():
        if k in a and len(v) > 3:
            d2, d3 = v[2] - a[k][2], v[3] - a[k][3]
            if d2 or d3:
                out_[k] = [d2, d3]
    return out_


product = load('product.json', {}) or {}
rec = {'test_id': test, 'label': label, 'product': lane, 'lane': 'vendor-default' if lane.endswith('-doc') else ('kuberoot' if lane.startswith('kuberoot') else 'equalised'),
       'os': product.get('os'), 'kernel': product.get('kernel'), 'kubernetes_version': product.get('kubernetes_version'),
       'round': rnd, 'order': order, 'vcpu': 4, 'ram_mib': 6144, 'artifacts': str(out),
       'manual_repair': (out / 'manual-repair.txt').read_text().strip() if (out / 'manual-repair.txt').exists() else None,
       'boot_failure': (out / 'boot-failure.txt').exists()}
reasons = []
if test == 'RT-BOOT':
    rec.update(load='none', fault='reboot', **{'pass': False})
    reasons.append('cluster did not come up after the boot; nothing measured')
elif test in ('RT-B1', 'RT-B2', 'RT-B3', 'RT-B4'):
    c = ct(test)
    rec['load'] = {'RT-B1': 'none', 'RT-B2': 'stress-ng+hackbench (Burstable)', 'RT-B3': 'iperf3 1G + fio 4k randwrite',
                   'RT-B4': 'pod/s churn, ConfigMap patches, 100 MB pull/min'}[test]
    rec['fault'] = 'none'
    rec['cyclictest'] = c
    a = (c or {}).get('all') or {}
    rec['samples'] = a.get('samples')
    rec['host_noise'] = {'pod_cpu_stat_delta': load(f'{test}-cpustat.json', {})}
    rec['quota_throttled'] = (rec['host_noise']['pod_cpu_stat_delta'] or {}).get('nr_throttled', 0) > 0
    # While the probe held its CPU (read by the probe), and around the
    # probe's whole life (read by the observer), which also counts the
    # shared pool running there before and after.
    held = irq_delta(test, '-held')
    rec['device_irqs_cpu2_cpu3_around'] = irq_delta(test)
    rec['device_irqs_cpu2_cpu3'] = held if held is not None else rec['device_irqs_cpu2_cpu3_around']
    rec['device_irqs_window'] = 'held' if held is not None else 'around' 
    lf = out / f'{test}-load-cpus.txt'
    if lf.exists():
        rec['load_cpus'] = lf.read_text().strip()
    if not a:
        reasons.append('cyclictest produced no result')
    elif test in ('RT-B2', 'RT-B4'):
        base = (ct('RT-B1') or {}).get('all') or {}
        if base.get('p9999') and a.get('p9999') is not None:
            rec['vs_idle_p9999'] = round(a['p9999'] / base['p9999'], 2)
            if a['p9999'] > 2 * base['p9999']:
                reasons.append(f"p99.99 {a['p9999']} us > 2x idle {base['p9999']} us")
        else:
            reasons.append('p99.99 not comparable (beyond the histogram or no idle baseline)')
    elif test == 'RT-B3':
        d = rec['device_irqs_cpu2_cpu3']
        pc = out / 'RT-B3-probe-cpus.txt'
        probe = None
        if pc.exists():
            try:
                probe = int(pc.read_text().split()[-1].split(',')[0].split('-')[0])
            except (ValueError, IndexError):
                probe = None
        rec['probe_cpu'] = probe
        if d is None:
            reasons.append('interrupts not readable')
        elif probe not in (2, 3):
            reasons.append(f'probe CPU unknown ({probe}); {sum(sum(v) for v in d.values())} device interrupts on CPUs 2-3')
        else:
            on = sum(v[probe - 2] for v in d.values())
            rec['device_irqs_probe_cpu'] = on
            if on:
                reasons.append(f'{on} device interrupts on the probe CPU {probe}')
        ip = out / 'RT-B3-iperf3.json'
        try:
            rec['iperf3_gbps'] = round(json.loads(ip.read_text())['end']['sum_received']['bits_per_second'] / 1e9, 3)
        except Exception:
            rec['iperf3_gbps'] = None
    rec['pass'] = not reasons
elif test in ('RT-B5', 'RT6'):
    r = load(f'{label}-p1.json', {}) or {}
    rec.update(load='RT-B2 load' if label.endswith('load') else ('RT-B4 churn' if label.endswith('churn') else 'none'), fault='none', rate_hz=rate,
               samples=r.get('periods'), deadline_misses=r.get('late'), longest_miss_run=r.get('longest_miss_run'),
               watchdog_trips=r.get('watchdog_trips'), pendulum_falls=r.get('falls'), rtt_us=r.get('rtt_us'),
               plant={k: r.get(k) for k in ('plant_late', 'plant_worst_wake_us', 'valid')},
               host_noise={'pod_cpu_stat_delta': load(f'{label}-cpustat.json', {})})
    if not r:
        reasons.append('no P1 result')
    else:
        if r.get('falls'):
            reasons.append(f"{r['falls']} falls")
        if not r.get('valid'):
            reasons.append('plant run invalid (the plant woke late)')
    rec['pass'] = not reasons
rec['reason'] = '; '.join(reasons) or None
import os
if os.environ.get('BENCH_RECORD_PRINT'):
    # rescore.py: the record on stdout, nothing appended.
    print(json.dumps(rec, sort_keys=True))
    sys.exit(0)
results.parent.mkdir(parents=True, exist_ok=True)
with results.open('a') as f:
    f.write(json.dumps(rec, sort_keys=True) + '\n')
print(json.dumps({k: rec.get(k) for k in ('test_id', 'label', 'product', 'pass', 'reason')}))
