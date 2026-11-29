#!/usr/bin/env python3
"""Development-only checks between completed E1 measurements; not a DUT result."""
import datetime,json,pathlib,subprocess
root=pathlib.Path('/work/field-edge/health-gate-draft')
start=datetime.datetime.now(datetime.timezone.utc).isoformat()
with (root/'check.log').open('w') as log:
 result=subprocess.run(['bash',str(root/'check.sh')],stdout=log,stderr=subprocess.STDOUT)
record={'started_utc':start,'finished_utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'exit_code':result.returncode,'scope':'uncommitted application-health draft codegen/unit checks; not a field outcome'}
(root/'check-result.json').write_text(json.dumps(record,indent=2));print(json.dumps(record),flush=True)
# The unmodified product matrix continues even if this development draft fails.
