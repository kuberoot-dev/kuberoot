#!/bin/bash
# Scene: an upgrade to a release that brings a latency regression, the
# node's LatencyTest catches it, and the node goes back to its previous
# release through the node API. Everything through kubectl.
source /work/field-rt/scripts/lib.sh
NA=$RT_GOLDEN/${SCENE_LANE:-kuberoot}/trust/admin.kubeconfig
nk() { kubectl --kubeconfig "$NA" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
k() { kubectl --kubeconfig "$SCENE_KUBECONFIG" --request-timeout=20s "$@"; }
gate() { # gate <name>: a 60 s LatencyTest with a 200 µs limit, under load
  nk create -f - >/dev/null <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: $1}
spec: {durationSeconds: 60, maxLatencyMicroseconds: 200}
YAML
  echo "# LatencyTest $1: 60 s, limit 200 us, with the housekeeping load running"
  while [ "$(nk get latencytest "$1" -o jsonpath='{.status.phase}')" = Running ] || [ -z "$(nk get latencytest "$1" -o jsonpath='{.status.phase}')" ]; do sleep 5; done
  show nk get latencytest "$1" -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,MAX_US:.status.maxMicroseconds,P9999_US:.status.p9999Microseconds,OVER_LIMIT:.status.overLimitCPUs
}
show nk get bootentries
show k -n rt-field get pod load
gate on-a
echo; echo "# upgrade to the next release"
show cat /work/tmp/upgrade.yaml
show nk create -f /work/tmp/upgrade.yaml
until nk get bootentries -o jsonpath='{range .items[?(@.status.booted==true)]}{.status.release}{end}' 2>/dev/null | grep -q regressed; do date -u +%T; sleep 20; done
show nk get bootentries
until k -n rt-field get pod load -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null | grep -q true; do sleep 10; done
gate on-b
# The scene tells what happened: it goes back only when B's test failed,
# and a run where A failed or B passed ends with exit 1 (not the story).
pa=$(nk get latencytest on-a -o jsonpath='{.status.phase}'); pb=$(nk get latencytest on-b -o jsonpath='{.status.phase}')
if [ "$pa" != Succeeded ] || [ "$pb" != Failed ]; then
  echo "# on-a $pa, on-b $pb: not the regression this scene shows"; exit 1
fi
echo; echo "# the limit was crossed: back to the previous release"
old=$(nk get bootentries --no-headers -o custom-columns=N:.metadata.name,B:.status.booted | awk '$2 != "true" {print $1}')
show nk patch bootentry "$old" --type merge -p '{"spec":{"preferred":true}}'
show nk patch osconfig "$(nk get osconfigs -o jsonpath='{.items[0].metadata.name}')" --type merge -p "{\"spec\":{\"rebootRequestedAt\":\"$(date -u +%FT%TZ)\"}}"
sleep 30
until nk get bootentries >/dev/null 2>&1; do date -u +%T; sleep 15; done
show nk get bootentries
