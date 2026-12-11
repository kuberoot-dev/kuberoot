#!/usr/bin/env python3
"""rescore.py <why>: scores the RT-B1..RT-B4 lines of results/rt.jsonl
again from their evidence with the current bench-record.py, in place.
A line whose result changes keeps its earlier pass and reason under
"rescored" with <why>; the evidence itself is not touched."""
import json, os, pathlib, subprocess, sys

why = sys.argv[1]
p = pathlib.Path('/work/field-rt/results/rt.jsonl')
script = pathlib.Path(__file__).with_name('bench-record.py')
out, changed = [], 0
for l in p.read_text().splitlines():
    r = json.loads(l)
    art = r.get('artifacts') or ''
    if r.get('test_id') in ('RT-B1', 'RT-B2', 'RT-B3', 'RT-B4') and pathlib.Path(art).is_dir() and 'bench' in art:
        res = subprocess.run([sys.executable, str(script), r['product'], art, str(r['round']), str(r.get('order', 0)), r['test_id']],
                             capture_output=True, text=True, env=dict(os.environ, BENCH_RECORD_PRINT='1'))
        try:
            n = json.loads(res.stdout.strip().splitlines()[-1])
        except Exception:
            n = None
        if n and (n.get('pass') != r.get('pass') or n.get('reason') != r.get('reason') or n.get('cyclictest') != r.get('cyclictest')):
            prev = {'pass': r.get('pass'), 'reason': r.get('reason')}
            for k in ('cyclictest', 'samples', 'pass', 'reason', 'probe_cpu', 'device_irqs_probe_cpu', 'vs_idle_p9999'):
                if k in n:
                    r[k] = n[k]
            r.setdefault('rescored', []).append({'from': prev, 'why': why})
            changed += 1
    out.append(json.dumps(r, sort_keys=True))
p.write_text('\n'.join(out) + '\n')
print('rescored', changed)
