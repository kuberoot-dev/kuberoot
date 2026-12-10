#!/usr/bin/env python3
"""mark-invalid.py <reason> <since ISO> <until ISO> <test_id...>: marks the
results lines of those tests whose evidence directory was made in that time
window as invalid fixtures (kept, with the reason, left out of tables)."""
import json, re, sys
reason, since, until, tests = sys.argv[1], sys.argv[2], sys.argv[3], set(sys.argv[4:])
p = '/work/field-rt/results/rt.jsonl'
out = []
n = 0
for l in open(p):
    r = json.loads(l)
    m = re.search(r'(\d{8}T\d{6}Z)', r.get('artifacts') or '')
    if r.get('test_id') in tests and m and since <= m.group(1) <= until and 'invalid_fixture' not in r:
        r['invalid_fixture'] = reason; n += 1
    out.append(json.dumps(r, sort_keys=True))
open(p, 'w').write('\n'.join(out) + '\n')
print('marked', n)
