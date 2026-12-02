#!/usr/bin/env python3
"""Read embedded etcd's member list on healthy node 1, over SSH.

k3s serves etcd's JSON gateway on 127.0.0.1:2379 with its own client pair,
server-client.{crt,key}. An earlier version read it from a host-network Pod;
that Pod's failures left no trace once it was deleted. Reading it over the
same SSH path the HA preparation uses keeps the request and its error output.
"""
import json, os, pathlib, subprocess
h = pathlib.Path(os.environ['HA_ROOT']); out = pathlib.Path(os.environ['CASE_OUTPUT'])
field = pathlib.Path(os.environ.get('FIELD_ROOT', '/work/field-edge'))
tls = '/var/lib/rancher/k3s/server/tls/etcd'
remote = (f"sudo curl --fail --silent --show-error --max-time 10 --cacert {tls}/server-ca.crt "
          f"--cert {tls}/server-client.crt --key {tls}/server-client.key "
          "-H 'Content-Type: application/json' -d '{}' https://127.0.0.1:2379/v3/cluster/member/list")
ssh = ['ssh', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', f'UserKnownHostsFile={h}/known_hosts',
       '-o', 'ConnectTimeout=5', '-i', str(field / 'gateway/key'), '-p', '22122', 'observer@127.0.0.1', remote]
r = subprocess.run(ssh, text=True, capture_output=True, timeout=30)
(out / 'members-after.raw.txt').write_text(r.stdout + ('\n--- stderr ---\n' + r.stderr if r.stderr else ''))
if r.returncode:
    raise SystemExit(f'etcd member list over SSH failed ({r.returncode}): {r.stderr.strip()[:300]}')
value = json.loads(r.stdout)
assert 'members' in value, value
(out / 'members-after.json').write_text(json.dumps(value, indent=2))
print(json.dumps(value))
