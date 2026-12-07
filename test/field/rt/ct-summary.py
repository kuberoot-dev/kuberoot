#!/usr/bin/env python3
"""Summarises cyclictest --json output (written with --histogram).

Prints one JSON object: per CPU and overall the samples, min, avg, p99,
p99.99 and max latency in µs, and the samples beyond the histogram
(overflows), whose exact values are then not in the percentiles.
"""
import json, sys

data = json.load(open(sys.argv[1]))
threads = data.get('thread', {})


def percentile(hist, total, q):
    want = q * total
    seen = 0
    for us in sorted(hist):
        seen += hist[us]
        if seen >= want:
            return us
    return None


def summary(hist, total, mn, mx, sum_us):
    covered = sum(hist.values())
    out = {'samples': total, 'min': mn, 'avg': round(sum_us / total, 2) if total else None,
           'max': mx, 'overflows': total - covered}
    for name, q in (('p99', 0.99), ('p9999', 0.9999)):
        out[name] = percentile(hist, total, q)
        # The percentile lies among the overflows: only a bound is known.
        if out[name] is None and total:
            out[name + '_beyond_histogram'] = True
    return out


per_cpu, all_hist, all_total, all_sum, mins, maxs = {}, {}, 0, 0.0, [], []
for t in threads.values():
    hist = {int(k): int(v) for k, v in t.get('histogram', {}).items()}
    total = int(t.get('cycles', sum(hist.values())))
    cpu = str(t.get('cpu', '?'))
    per_cpu[cpu] = summary(hist, total, t.get('min'), t.get('max'), float(t.get('avg', 0)) * total)
    for k, v in hist.items():
        all_hist[k] = all_hist.get(k, 0) + v
    all_total += total
    all_sum += float(t.get('avg', 0)) * total
    mins.append(t.get('min'))
    maxs.append(t.get('max'))
out = {'per_cpu': per_cpu, 'return_code': data.get('return_code'), 'version': data.get('rt_test_version', data.get('rt_test_version:'))}
if all_total:
    out['all'] = summary(all_hist, all_total, min(mins), max(maxs), all_sum)
print(json.dumps(out, sort_keys=True))
