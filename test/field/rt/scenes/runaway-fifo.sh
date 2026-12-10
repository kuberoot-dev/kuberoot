#!/bin/bash
# Scene: a pod runs a SCHED_FIFO 99 busy loop; the node and its API stay
# usable, and the pod is deleted through the API.
source /work/field-rt/scripts/lib.sh
export KUBECONFIG=$SCENE_KUBECONFIG
k() { kubectl --request-timeout=20s "$@"; }
cat > /work/tmp/runaway.yaml <<YAML
apiVersion: v1
kind: Pod
metadata: {name: runaway, namespace: rt-field}
spec:
  terminationGracePeriodSeconds: 1
  containers:
  - name: spin
    image: 10.0.2.2:5000/rt-probe:v2
    command: [chrt, -f, "99", sh, -c, "while :; do :; done"]
    securityContext: {capabilities: {add: [SYS_NICE]}}
    resources: {requests: {cpu: 100m}}
YAML
show cat /work/tmp/runaway.yaml
show k apply -f /work/tmp/runaway.yaml
sleep 8
show k -n rt-field exec runaway -- sh -c 'grep Cpus_allowed_list /proc/1/status; cat /proc/1/sched | grep policy'
for i in 1 2 3; do date -u +%T; show k get nodes; sleep 5; done
t0=$(date +%s.%N)
show k -n rt-field delete pod runaway
echo "# deleted in $(awk "BEGIN{printf \"%.1f\", $(date +%s.%N) - $t0}") s"
show k get nodes
