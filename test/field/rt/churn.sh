#!/bin/bash
# RT-B4's Kubernetes churn against a DUT until killed:
#   a BestEffort pod created and deleted every second,
#   a ConfigMap patched as fast as one client manages (logged as a rate),
#   a new 100 MB image pulled every minute (made on the stand, unique
#   content each time, served by the stand's registry).
# The plan asks for 500 MB pulls and 50 ConfigMap writes per second; the
# image is 100 MB (the stand's volume and the user-mode network), the
# ConfigMap rate is whatever one kubectl loop reaches, both recorded.
# Usage: churn.sh <kubeconfig> <log>
set -uo pipefail
kcfg=$1; logf=$2
S=$(cd "$(dirname "$0")" && pwd)
k() { kubectl --kubeconfig "$kcfg" --request-timeout=20s -n rt-field "$@"; }
k create configmap churn --from-literal=n=0 >/dev/null 2>&1 || true
img=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
pids=()
( i=0; while :; do i=$((i+1)); k run "churn-$i" --image="$img" --labels=churn=1 --restart=Never --command -- /bin/true >/dev/null 2>&1; k delete pod "churn-$((i-3))" --wait=false >/dev/null 2>&1; sleep 1; done ) & pids+=($!)
( n=0; t0=$SECONDS; while :; do n=$((n+1)); k patch configmap churn --type merge -p "{\"data\":{\"n\":\"$n\"}}" >/dev/null 2>&1; [ $((n % 50)) -ne 0 ] || echo "configmap patches $n in $((SECONDS-t0)) s" >> "$logf"; done ) & pids+=($!)
( m=0; while :; do m=$((m+1)); tag=bulk-$(date +%s)
    python3 "$S/bulk-image.py" "$tag" >> "$logf" 2>&1 && \
    k run "pull-$m" --image="10.0.2.2:5000/rt-bulk:$tag" --labels=churn=1 --restart=Never --command -- /bin/true >/dev/null 2>&1
    echo "pull $m $tag $(date -u +%T)" >> "$logf"; sleep 60; done ) & pids+=($!)
trap 'kill ${pids[*]} 2>/dev/null; exit 0' TERM INT
wait
