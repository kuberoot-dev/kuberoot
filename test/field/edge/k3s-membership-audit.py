#!/usr/bin/env python3
"""Read embedded etcd's member list on healthy node 1 with etcdctl, over SSH.

k3s serves etcd's gRPC API on 127.0.0.1:2379 with its own client pair,
server-client.{crt,key}, and runs no JSON gateway there (HTTP answers 415).
The stand keeps a checksum-verified etcdctl in /work/bin; it is copied to the
node for each audit and the raw response and stderr are kept with the result.
"""
import json, os, pathlib, subprocess
h = pathlib.Path(os.environ['HA_ROOT']); out = pathlib.Path(os.environ['CASE_OUTPUT'])
field = pathlib.Path(os.environ.get('FIELD_ROOT', '/work/field-edge'))
etcdctl = pathlib.Path('/work/bin/etcdctl')
assert etcdctl.is_file(), 'etcdctl missing from /work/bin; see restore-stand.sh'
opts = ['-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', f'UserKnownHostsFile={h}/known_hosts',
        '-o', 'ConnectTimeout=5', '-i', str(field / 'gateway/key')]
subprocess.run(['scp', '-q', '-P', '22122', *opts, str(etcdctl), 'observer@127.0.0.1:/tmp/etcdctl'], check=True, timeout=120)
tls = '/var/lib/rancher/k3s/server/tls/etcd'
remote = (f"sudo /tmp/etcdctl --endpoints=https://127.0.0.1:2379 --cacert={tls}/server-ca.crt "
          f"--cert={tls}/server-client.crt --key={tls}/server-client.key --command-timeout=10s member list -w json")
r = subprocess.run(['ssh', *opts, '-p', '22122', 'observer@127.0.0.1', remote], text=True, capture_output=True, timeout=60)
(out / 'members-after.raw.txt').write_text(r.stdout + ('\n--- stderr ---\n' + r.stderr if r.stderr else ''))
if r.returncode:
    raise SystemExit(f'etcdctl member list over SSH failed ({r.returncode}): {r.stderr.strip()[:300]}')
value = json.loads(r.stdout)
assert 'members' in value, value
(out / 'members-after.json').write_text(json.dumps(value, indent=2))
print(json.dumps(value))
