#!/usr/bin/env python3
"""record.py <test> <lane> <round> <pass: 1|0|na> <reason or -> <evidence dir> [k=v ...]

Appends one line to results/rt.jsonl for a functional test. k=v pairs are
added as fields; a value that parses as JSON is stored as JSON, and @file
reads the value from a JSON file. "na" means the product cannot run the
test at all: recorded as unsupported with the reason.
"""
import json, pathlib, sys

test, lane, rnd, ok, reason, out = sys.argv[1:7]
rec = {'test_id': test, 'product': lane, 'round': int(rnd), 'artifacts': out,
       'lane': 'vendor-default' if lane.endswith('-doc') else ('kuberoot' if lane.startswith('kuberoot') else 'equalised')}
for kv in sys.argv[7:]:
    k, _, v = kv.partition('=')
    if v.startswith('@'):
        try:
            v = json.loads(pathlib.Path(v[1:]).read_text())
        except Exception:
            v = None
    else:
        try:
            v = json.loads(v)
        except Exception:
            pass
    rec[k] = v
prod = pathlib.Path(out) / 'product.json'
if prod.exists():
    p = json.loads(prod.read_text())
    rec.update(os=p.get('os'), kernel=p.get('kernel'), kubernetes_version=p.get('kubernetes_version'))
if ok == 'na':
    rec['pass'] = None
    rec['unsupported'] = True
else:
    rec['pass'] = ok == '1'
rec['reason'] = None if reason == '-' else reason
with open('/work/field-rt/results/rt.jsonl', 'a') as f:
    f.write(json.dumps(rec, sort_keys=True) + '\n')
print(json.dumps({k: rec[k] for k in ('test_id', 'product', 'pass', 'reason')}))
