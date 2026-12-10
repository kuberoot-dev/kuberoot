#!/bin/bash
# Checks a deadline admission policy on a live kuberoot rt node: the policy
# file given replaces the node's kuberoot-rt-deadline, then pods are
# created with --dry-run=server, each expected to be admitted or refused.
# Usage: vap-check.sh <policy yaml>
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
pol=${1:?policy}
vm_stop_all; trap 'vm_stop_all' EXIT
dut_up kuberoot || exit 1
kc apply -f "$pol" || exit 1
sleep 15
fail=0
try() { # try <want: ok|deny> <annotation>
  local out
  out=$(kc -n rt-field apply --dry-run=server -f - 2>&1 <<YAML
apiVersion: v1
kind: Pod
metadata: {name: vap-$RANDOM, annotations: {deadline.rt.kuberoot.dev/c: "$2"}}
spec:
  containers:
  - {name: c, image: 10.0.2.2:5000/rt-probe:v2, command: [/bin/sleep, "1"], resources: {requests: {cpu: "1", memory: 64Mi}, limits: {cpu: "1", memory: 64Mi}}}
YAML
)
  local got=ok; echo "$out" | grep -q -i -E 'denied|forbidden|invalid' && got=deny
  printf '%-4s want %-4s %-40s %s\n' "$([ "$got" = "$1" ] && echo PASS || echo FAIL)" "$1" "$2" "$(echo "$out" | grep -v Warning | tail -1 | cut -c1-150)"
  [ "$got" = "$1" ] || fail=1
}
try ok   'runtime=200us,deadline=1ms,period=1ms'
try ok   'runtime=200us,period=1ms'
try ok   'runtime=200us,deadline=1ms'
try ok   'runtime=200µs,deadline=1ms'
try ok   'runtime=1.5ms, deadline=2ms, period=4s'
try deny 'runtime=2ms,deadline=1ms,period=1ms'
try deny 'runtime=200us,deadline=2ms,period=1ms'
try deny 'runtime=500ns,deadline=1ms'
try deny 'runtime=200us,period=5s'
try deny 'runtime=200us'
try deny 'runtime=fast'
exit $fail
