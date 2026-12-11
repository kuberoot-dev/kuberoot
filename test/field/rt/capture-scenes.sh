#!/bin/bash
# Boots kuberoot rt (and the plant) and records the article's scenes:
#   t-P1-hold-fall     the cart-pole held by the controller pod, then the
#                      pod deleted mid-run: watchdog, falls
#   t-latencytest      a LatencyTest through kubectl
#   t-runaway-fifo     a SCHED_FIFO 99 busy loop in a Burstable pod; the
#                      node stays Ready and the pod is deleted through the API
# Usage: capture-scenes.sh [lane]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
p=${1:-kuberoot}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
vm_stop_all
trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-5400} "$RT_ROOT/captures"
dut_up "$p" || { dut_repair "$p" "$RT_ROOT/captures" || exit 1; }
plant_up && gscp plant "$RT_ROOT/bin/p1" /tmp/p1
PROBE_HOSTNET=1 probe_pod p1-ctl 1 /usr/bin/p1 ctl --port 9000 --prio 80
kc -n rt-field wait --for=condition=Ready pod/p1-ctl --timeout=300s
export SCENE_KUBECONFIG=$RUN/kubeconfig SCENE_LANE=$p
# A scene's last command may fail on purpose (the deleted pod is gone):
# its exit code is kept in captures/, and the next scene still runs.
"$RT_SCRIPTS/capture.sh" "t-P1-hold-fall-$p" "$RT_SCRIPTS/scenes/p1-hold-fall.sh" || true
[[ $p != kuberoot* ]] || "$RT_SCRIPTS/capture.sh" t-latencytest "$RT_SCRIPTS/scenes/latencytest.sh" || true
"$RT_SCRIPTS/capture.sh" "t-runaway-fifo-$p" "$RT_SCRIPTS/scenes/runaway-fifo.sh" || true
