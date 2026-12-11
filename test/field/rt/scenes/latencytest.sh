#!/bin/bash
# Scene: the node measures how late it wakes real-time tasks, through the
# node API, with a limit.
source /work/field-rt/scripts/lib.sh
export KUBECONFIG=$RT_GOLDEN/${SCENE_LANE:-kuberoot}/trust/admin.kubeconfig
k() { kubectl --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
cat > /work/tmp/lt.yaml <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: before-rollout-$(date +%H%M%S)}
spec: {durationSeconds: 60, maxLatencyMicroseconds: 200}
YAML
show cat /work/tmp/lt.yaml
show k create -f /work/tmp/lt.yaml
n=$(sed -n 's/.*name: \([^}]*\)}.*/\1/p' /work/tmp/lt.yaml)
for i in 1 2 3 4 5 6 7 8; do date -u +%T; k get latencytest "$n"; sleep 10; [ "$(k get latencytest "$n" -o jsonpath='{.status.phase}')" = Running ] || break; done
show k get latencytest "$n" -o jsonpath='{.status}'
echo
