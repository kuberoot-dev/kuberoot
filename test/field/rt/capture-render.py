#!/usr/bin/env python3
"""capture-render.py <cast>: caps idle gaps at 1.5 s (long waits keep their
visible clock in the scene) and writes <name>.retimed.cast and <name>.txt."""
import json, pathlib, re, sys
src = pathlib.Path(sys.argv[1]); dst = src.with_suffix('.retimed.cast')
lines = src.read_text().splitlines(); header = json.loads(lines[0]); header.update(width=110, height=30)
out = [json.dumps(header)]; prev = 0.0; new = 0.0; text = []
for line in lines[1:]:
    ev = json.loads(line); new += min(ev[0] - prev, 1.5); prev = ev[0]; ev[0] = round(new, 6)
    out.append(json.dumps(ev))
    if ev[1] == 'o': text.append(ev[2])
dst.write_text('\n'.join(out) + '\n')
raw = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', ''.join(text))
# Lines rewritten in place with \r keep their last state in the transcript.
raw = '\n'.join(l.split('\r')[-1] for l in raw.replace('\r\n', '\n').split('\n'))
src.with_suffix('.txt').write_text(raw)
print(json.dumps({'original_seconds': prev, 'playback_seconds': new}))
