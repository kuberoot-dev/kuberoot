#!/usr/bin/env python3
"""Markdown table of the RT-B0 records in a results file.

  b0-table.py [results/rt.jsonl]

One row per run: product, kernel, Kubernetes, whether the settings matched,
SCHED_FIFO in a Guaranteed pod, the probe pod's CPU, device interrupts on
CPUs 2-3, the pod's cyclictest (p99, p99.99 and max in µs, 5 minutes), the
same on the idle null VM of that run (the floor), and the pod's CFS
throttling during the pod's cyclictest.
"""
import json, sys

path = sys.argv[1] if len(sys.argv) > 1 else '/work/field-rt/results/rt.jsonl'
rows = [json.loads(l) for l in open(path) if l.strip()]


def ct(c):
    a = (c or {}).get('all') or {}
    if not a:
        return 'none'
    p9999 = a.get('p9999')
    p9999 = f'>{10000}' if p9999 is None and a.get('p9999_beyond_histogram') else p9999
    return f"{a.get('p99')} / {p9999} / {a.get('max')}"


print('| Product | Kernel | Kubernetes | Settings | FIFO in pod | Probe CPU | Device IRQs on 2-3 | Pod cyclictest p99/p99.99/max µs | Floor (null VM) p99/p99.99/max µs | Throttled periods | Result |')
print('|---|---|---|---|---|---|---|---|---|---|---|')
for r in rows:
    if r.get('test_id') != 'RT-B0':
        continue
    reason = r.get('reason') or ''
    settings_ok = 'match' if not any(k in reason for k in ('want', 'not on the command line', 'not set', 'not PREEMPT_RT')) else 'differ'
    irqs = r.get('device_irqs_on_rt_cpus') or []
    irq_text = '; '.join(' '.join(i.split('|')[0].split()[1:3]) + ' ' + i.split('|')[1].split()[-2] for i in irqs) if irqs else '0'
    throttled = (r.get('host_noise') or {}).get('pod_cpu_stat_delta', {}).get('nr_throttled')
    print(f"| {r['product']} | {r.get('kernel')} | {r.get('kubernetes')} {r.get('kubernetes_version')} | {settings_ok} | "
          f"{'yes' if r.get('fifo_in_pod') else 'no: ' + str(r.get('fifo_error'))} | {(r.get('probe_pod') or {}).get('cpus')} | {irq_text} | "
          f"{ct(r.get('cyclictest'))} | {ct((r.get('host_noise') or {}).get('floor_cyclictest'))} | {throttled} | "
          f"{'pass' if r.get('pass') else 'fail: ' + reason} |")
