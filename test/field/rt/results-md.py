#!/usr/bin/env python3
"""Tables for RESULTS.md from results/rt.jsonl.

  results-md.py [rt.jsonl]

For each latency test (RT-B1..RT-B4): per lane, the number of runs, the
median and the range across rounds of each run's p99, p99.99 and max (µs),
and the runs that failed with their reasons. For RT-B5: per lane and
variant, falls, late answers per million, longest miss run, watchdog trips
and how many runs were valid. The round's noise floors come first. Other
tests are listed run by run.
"""
import collections, json, statistics, sys

path = sys.argv[1] if len(sys.argv) > 1 else '/work/field-rt/results/rt.jsonl'
rows = [json.loads(l) for l in open(path) if l.strip()]
# Round 0 is the harness's smoke runs (shortened slots): not results.
rows = [r for r in rows if r.get('round') != 0 or r.get('test_id') in ('RT-B0', 'P1-check')]
# Runs spoiled by a fault of the stand itself are kept in the file, not here.
rows = [r for r in rows if not r.get('invalid_fixture')]


def med(xs):
    xs = [x for x in xs if isinstance(x, (int, float))]
    if not xs:
        return '–'
    m = statistics.median(xs)
    return f'{m:g} ({min(xs):g}–{max(xs):g})' if len(xs) > 1 else f'{m:g}'


def pct(r, k):
    a = ((r.get('cyclictest') or {}).get('all') or {})
    v = a.get(k)
    if v is None and a.get(k + '_beyond_histogram'):
        return 10000
    return v


floors = [r for r in rows if r.get('test_id') == 'FLOOR']
if floors:
    print('### Noise floor per round (null VM, cyclictest 300 s on vCPUs 2-3)\n')
    print('| Round | p99 | p99.99 | max | throttled periods |')
    print('|---|---|---|---|---|')
    for r in sorted(floors, key=lambda r: r.get('round', 0)):
        print(f"| {r.get('round')} | {pct(r, 'p99')} | {pct(r, 'p9999')} | {pct(r, 'max')} | "
              f"{(r.get('host_noise') or {}).get('pod_cpu_stat_delta', {}).get('nr_throttled')} |")
    print()

names = {'RT-B1': 'RT-B1 idle', 'RT-B2': 'RT-B2 housekeeping load', 'RT-B3': 'RT-B3 network and disk load',
         'RT-B4': 'RT-B4 Kubernetes churn'}
for t, title in names.items():
    rs = [r for r in rows if r.get('test_id') == t]
    if not rs:
        continue
    print(f'### {title} (cyclictest, µs; median and range across rounds)\n')
    print('| Lane | Runs | p99 | p99.99 | max | Passed | Failures |')
    print('|---|---|---|---|---|---|---|')
    by = collections.defaultdict(list)
    for r in rs:
        by[r['product']].append(r)
    for lane in sorted(by):
        g = by[lane]
        fails = collections.Counter(r.get('reason') for r in g if not r.get('pass'))
        print(f"| {lane} | {len(g)} | {med([pct(r, 'p99') for r in g])} | {med([pct(r, 'p9999') for r in g])} | "
              f"{med([pct(r, 'max') for r in g])} | {sum(1 for r in g if r.get('pass'))}/{len(g)} | "
              f"{'; '.join(f'{k} (×{v})' for k, v in fails.items()) or '–'} |")
    print()

b5 = [r for r in rows if r.get('test_id') in ('RT-B5', 'RT6')]
if b5:
    print('### RT-B5 and RT6, P1 cart-pole (per lane and variant; median and range across rounds)\n')
    print('| Lane | Variant | Runs | Falls (total) | Late per million | Longest miss run | Watchdog trips (total) | Valid runs |')
    print('|---|---|---|---|---|---|---|---|')
    by = collections.defaultdict(list)
    for r in b5:
        by[(r['product'], r.get('label'))].append(r)
    for (lane, label), g in sorted(by.items()):
        lpm = [1e6 * (r.get('deadline_misses') or 0) / r['samples'] for r in g if r.get('samples')]
        print(f"| {lane} | {label.replace('RT-B5-', '')} | {len(g)} | {sum(r.get('pendulum_falls') or 0 for r in g)} | "
              f"{med([round(x, 1) for x in lpm])} | {med([r.get('longest_miss_run') for r in g])} | "
              f"{sum(r.get('watchdog_trips') or 0 for r in g)} | {sum(1 for r in g if (r.get('plant') or {}).get('valid'))}/{len(g)} |")
    print()

other = [r for r in rows if r.get('test_id') not in set(names) | {'RT-B5', 'RT6', 'FLOOR', 'RT-B0', 'P1-check'}]
if other:
    print('### Other tests, run by run\n')
    print('| Test | Lane | Round | Result | Reason / note |')
    print('|---|---|---|---|---|')
    for r in other:
        print(f"| {r.get('test_id')} {r.get('label') or ''} | {r.get('product')} | {r.get('round')} | "
              f"{'n/a' if r.get('unsupported') else ('pass' if r.get('pass') else 'fail')} | {r.get('reason') or r.get('note') or ''} |")
