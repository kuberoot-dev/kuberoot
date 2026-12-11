#!/bin/bash
# Records t-upgrade-regression-rollback on kuberoot: needs the regressed
# bundle (build-regressed.sh) in /work/images/kuberoot-rt-regressed.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
vm_stop_all; trap 'vm_stop_all; kill $HTTP 2>/dev/null' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-7200} "$RT_ROOT/captures"
dut_up kuberoot || exit 1
b=$(ls /work/images/kuberoot-rt-regressed/*.tar | head -1)
( cd "$(dirname "$b")" && exec python3 -m http.server -b 127.0.0.1 8088 ) > /work/tmp/http-scene.log 2>&1 & HTTP=$!
cat > /work/tmp/upgrade.yaml <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: Upgrade
metadata: {name: to-next}
spec:
  url: http://10.0.2.2:8088/$(basename "$b")
  sha256: $(sha256sum "$b" | cut -d' ' -f1)
  reboot: true
YAML
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: load}
spec:
  containers:
  - name: load
    image: $PROBE_IMAGE
    command: [/bin/sh, -c, "stress-ng --cpu 2 --vm 1 --vm-bytes 256M --io 1 --timeout 0 >/dev/null 2>&1 & while :; do hackbench -l 2000 -g 4 >/dev/null 2>&1; done"]
    resources: {requests: {cpu: 100m, memory: 300Mi}}
YAML
until_ok 300 kc -n rt-field exec load -- true
export SCENE_KUBECONFIG=$RUN/kubeconfig
"$RT_SCRIPTS/capture.sh" t-upgrade-regression-rollback "$RT_SCRIPTS/scenes/upgrade-rollback.sh"
