#!/bin/bash
# RT14: find a planted disturbance without a shell on the node.
# The loop (P1's controller, FIFO 80) runs on its whole CPU and the plant
# drives it at 1 kHz. Planted, out of sight of the loop's owner: a
# privileged pod moves the interrupts of the plant link's NIC onto the
# loop's CPU (an IRQ affinity drift, the OpenShift OCPBUGS kind).
# The "operator" (this script) then sees the loop's late answers rise and
# looks for the cause using only the Kubernetes API: on kuberoot a
# LatencyTest per CPU through the node API and a debug pod; on the others
# the same debug pod (privileged pods are allowed on every lane). It
# records which signals pointed at the cause and whether the cause was
# named (the IRQ and the CPU), and how long it took.
# Usage: rt14.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/rt14/$p-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all; trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-3600} "$out"
rec() { python3 "$RT_SCRIPTS/record.py" RT14 "$p" "$round" "$1" "$2" "$out" "${@:3}"; }
nk() { kubectl --kubeconfig "$RT_GOLDEN/kuberoot/trust/admin.kubeconfig" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
dut_up "$p" || { echo boot > "$out/boot-failure.txt"; dut_repair "$p" "$out" || { rec 0 "cluster did not come up"; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null; kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null; until_ok 180 kc -n rt-field get serviceaccount default; }
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
plant_up && gscp plant "$RT_ROOT/bin/p1" /tmp/p1
PROBE_HOSTNET=1 probe_pod p1-ctl 1 /usr/bin/p1 ctl --port 9000 --prio 80
kc -n rt-field wait --for=condition=Ready pod/p1-ctl --timeout=300s >/dev/null
loopcpu=$(kc -n rt-field exec p1-ctl -- sh -c 'grep Cpus_allowed_list /proc/1/status | cut -f2')
p1() { gssh plant "sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate 1000 --duration 120 --out /tmp/p1.json" > "$out/$1-p1.json"; }
p1 before
# Plant: every IRQ of the NIC that carries 10.79.0.11 to the loop's CPU.
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: innocent-agent, namespace: rt-field}
spec:
  hostNetwork: true
  hostPID: true
  containers:
  - name: a
    image: $PROBE_IMAGE
    command: [/bin/sh, -c, "dev=\$(ip -o -4 addr | awk '/10.79.0.11/{print \$2}'); for n in \$(grep -E \"virtio[0-9]+-(input|output)\" /proc/interrupts | awk -F: '{print \$1}'); do echo $loopcpu > /proc/irq/\$n/smp_affinity_list 2>/dev/null; done; echo planted on $loopcpu dev \$dev; sleep 86400"]
    securityContext: {privileged: true}
YAML
sleep 20
p1 after
T0=$SECONDS
# --- the operator's investigation, through the API only ----------------------
signals=()
lp() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["late"], d["rtt_us"]["p99"])' "$1"; }
read -r late0 rtt0 <<<"$(lp "$out/before-p1.json")"; read -r late1 rtt1 <<<"$(lp "$out/after-p1.json")"
signals+=("P1 late answers $late0 -> $late1, RTT p99 $rtt0 -> $rtt1 us")
if [ "$p" = kuberoot ]; then
  nk create -f - >/dev/null <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: rt14}
spec: {durationSeconds: 60}
YAML
  until_ok 300 sh -c "kubectl --kubeconfig $RT_GOLDEN/kuberoot/trust/admin.kubeconfig --server https://127.0.0.1:15000 get latencytest rt14 -o jsonpath='{.status.phase}' | grep -q -E 'Succeeded|Failed'"
  nk get latencytest rt14 -o json > "$out/latencytest.json"
  signals+=("LatencyTest: $(python3 -c 'import json,sys; s=json.load(open(sys.argv[1]))["status"]; print(s.get("phase"), [(c.get("cpu"), c.get("maxMicroseconds")) for c in s.get("cpus") or []], s.get("message"))' "$out/latencytest.json" 2>&1 | head -c 300)")
fi
# A debug pod: which interrupts fire on the loop's CPU, and their affinity.
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: debug, namespace: rt-field}
spec:
  hostPID: true
  containers:
  - {name: d, image: $PROBE_IMAGE, command: [/bin/sleep, "3600"], securityContext: {privileged: true}}
YAML
until_ok 300 kc -n rt-field exec debug -- true
c=$(echo "$loopcpu" | cut -d, -f1)
kc -n rt-field exec debug -- sh -c "cat /proc/interrupts > /tmp/a; sleep 10; cat /proc/interrupts > /tmp/b; awk -v c=$((c + 2)) 'NR==FNR{if(NR>1)a[\$1]=\$c; next} FNR>1 && \$c-a[\$1]>0 {print \$1, \$c-a[\$1], \$NF}' /tmp/a /tmp/b; for f in /proc/irq/[0-9]*; do printf '%s %s\n' \$(basename \$f) \$(cat \$f/smp_affinity_list); done | awk -v c=$c '\$2==c'" > "$out/debug.txt" 2>&1
found=$(awk '$1 ~ /^[0-9]+:$/ && $3 ~ /virtio/ {print $1, $3}' "$out/debug.txt" | head -3 | tr '\n' ';')
dt=$((SECONDS - T0))
signals+=("debug pod: device IRQs on CPU $c in 10 s: ${found:-none}")
kc -n rt-field logs innocent-agent > "$out/planted.txt" 2>&1
kc -n rt-field delete pod innocent-agent debug p1-ctl --grace-period=0 --wait=false >/dev/null 2>&1
printf '%s\n' "${signals[@]}" > "$out/signals.txt"
if [ -n "$found" ]; then
  rec 1 - loop_cpu="\"$loopcpu\"" named="\"$found\"" seconds_to_cause=$dt signals="$(python3 -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read().splitlines()))' "$out/signals.txt")" shell_needed=false
else
  rec 0 "cause not named through the API" loop_cpu="\"$loopcpu\"" signals="$(python3 -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read().splitlines()))' "$out/signals.txt")"
fi
plant_down
