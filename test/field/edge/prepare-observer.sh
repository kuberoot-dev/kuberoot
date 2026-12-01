#!/bin/bash
# The driver runs on the gateway's LAN, outside the DUT, with a strict kubeconfig.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
: "${KUBECONFIG:?}"
config=$FIELD_ROOT/observer-kubeconfig
kubectl config view --raw -o json | python3 -c 'import json,sys; x=json.load(sys.stdin); [(c["cluster"].update({"server":"https://10.78.0.11:6443","tls-server-name":"10.78.0.11"})) for c in x["clusters"]]; assert not any(c["cluster"].get("insecure-skip-tls-verify") for c in x["clusters"]); print(json.dumps(x))' > "$config"
chmod 600 "$config"
# A full gateway disk leaves the observer logs empty while the trial goes on;
# such a trial measures nothing. Stop before it starts instead.
avail=$("$FIELD_SCRIPTS/gateway-command.sh" "df --output=avail -k /home/observer | tail -n 1" | tr -d " ")
if [[ ! $avail =~ ^[0-9]+$ ]] || ((avail < ${GATEWAY_MIN_FREE_KIB:-524288})); then
 printf "Gateway has %s KiB free under /home/observer; archive and clear old observer logs first\n" "$avail" >&2;exit 2
fi
# A repeated attempt reuses the trial name. The observer never overwrites its
# output, and a stop file from the earlier attempt would end it at once, so
# move the earlier attempt's gateway files aside (kept, not deleted).
name=$(basename "${VM_DIR:-}")
if [[ $name =~ ^[A-Za-z0-9._-]+$ ]]; then
 "$FIELD_SCRIPTS/gateway-command.sh" "cd /home/observer && f=\$(ls -d -- $name.jsonl $name.jsonl.done $name.log $name.stop 2>/dev/null || true); if [ -n \"\$f\" ]; then d=superseded/$name-\$(date -u +%Y%m%dT%H%M%SZ); mkdir -p \$d && mv \$f \$d/ && echo moved earlier gateway files of $name to \$d; fi"
fi
scp -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=${GATEWAY_KNOWN_HOSTS:-$FIELD_ROOT/gateway/known_hosts}" \
 -i "$FIELD_ROOT/gateway/key" -P "${GATEWAY_SSH_PORT:-2222}" /work/bin/kubectl "$FIELD_SCRIPTS/observer.py" "$FIELD_SCRIPTS/upgrade_observations.py" observer@127.0.0.1:/home/observer/
scp -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=${GATEWAY_KNOWN_HOSTS:-$FIELD_ROOT/gateway/known_hosts}" \
 -i "$FIELD_ROOT/gateway/key" -P "${GATEWAY_SSH_PORT:-2222}" "$config" observer@127.0.0.1:/home/observer/kubeconfig
"$FIELD_SCRIPTS/gateway-command.sh" 'sudo install -m 755 /home/observer/kubectl /usr/local/bin/kubectl; chmod 600 /home/observer/kubeconfig'
if [[ ${1:-} != --config-only ]]; then
 "$FIELD_SCRIPTS/gateway-command.sh" 'KUBECONFIG=/home/observer/kubeconfig kubectl get nodes; curl --fail --max-time 5 http://10.78.0.11:30080/http | wc -c'
fi
