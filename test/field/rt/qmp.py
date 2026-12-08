#!/usr/bin/env python3
"""qmp.py <socket> <command> [json arguments]: one QMP call, prints the reply."""
import json, socket, sys

s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
f = s.makefile('rw')
json.loads(f.readline())
f.write(json.dumps({'execute': 'qmp_capabilities'}) + '\n'); f.flush(); json.loads(f.readline())
cmd = {'execute': sys.argv[2]}
if len(sys.argv) > 3:
    cmd['arguments'] = json.loads(sys.argv[3])
f.write(json.dumps(cmd) + '\n'); f.flush()
while True:
    reply = json.loads(f.readline())
    if 'event' not in reply:
        break
print(json.dumps(reply))
sys.exit(1 if 'error' in reply else 0)
