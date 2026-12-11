#!/bin/bash
# RT13 (rig P4): protection-relay shape. The plant is a merging unit
# publishing IEC 61850-9-2 sampled values at 4000 frames/s (50 Hz, 80
# samples per cycle) with a fault every 10 s; the relay (p4/sv61850.c on
# libiec61850) runs in a Guaranteed pod on one whole CPU (host network,
# raw sockets, SCHED_FIFO 80) and trips by GOOSE. The plant measures
# fault-to-trip time on its own clock and counts missed trips; RT-B4's
# churn runs meanwhile. RT13_REPS runs of RT13_SECONDS (3 x 300).
# Usage: rt13.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}; REPS=${RT13_REPS:-3}; SECS=${RT13_SECONDS:-300}
export PROBE_IMAGE=${PROBE_IMAGE_RIG:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/rt13/$p-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all; trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-7200} "$out"
rec() { python3 "$RT_SCRIPTS/record.py" RT13 "$p" "$round" "$1" "$2" "$out" "${@:3}"; }
dut_up "$p" || { echo boot > "$out/boot-failure.txt"; dut_repair "$p" "$out" || { rec 0 "cluster did not come up"; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null; kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null; until_ok 180 kc -n rt-field get serviceaccount default; }
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
case "$p" in kuberoot) ifc=eth1 ;; talos*) ifc=enp0s3 ;; *) ifc=l2 ;; esac
plant_up && gscp plant "$RT_ROOT/bin/sv61850" /tmp/sv61850
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: relay}
spec:
  hostNetwork: true
  containers:
  - name: relay
    image: $PROBE_IMAGE
    command: [/usr/bin/sv61850, relay, --iface, $ifc]
    securityContext: {privileged: true}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
YAML
kc -n rt-field wait --for=condition=Ready pod/relay --timeout=600s >/dev/null || { kc -n rt-field describe pod relay > "$out/relay-describe.txt"; rec 0 "relay pod did not start"; exit 1; }
taskset -c "$PIN_LOAD" "$RT_SCRIPTS/churn.sh" "$RUN/kubeconfig" "$out/churn.log" & cp=$!
for i in $(seq 1 "$REPS"); do
  before=$(pod_cpustat)
  gssh plant "sudo taskset -c 1 /tmp/sv61850 plant --iface l2 --rate 4000 --duration $SECS --fault-every 10 --out /tmp/sv.json" > "$out/rep-$i.json"
  cpustat_delta "$before" "$(pod_cpustat)" > "$out/rep-$i-cpustat.json"
  r=$(cat "$out/rep-$i.json")
  ok=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(1 if d["missed"]==0 and d["trips"]>0 else 0)' "$r" 2>/dev/null || echo 0)
  why=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); r=[]
if d["missed"]: r.append(f"{d[\"missed\"]} of {d[\"faults\"]} faults not tripped within 100 ms")
if d["over_3ms"]: r.append(f"{d[\"over_3ms\"]} trips later than 3 ms (reported, not judged)")
if not d["valid"]: r.append("plant woke late (run invalid)")
print("; ".join(r) or "-")' "$r" 2>/dev/null || echo "no result")
  rec "$ok" "$why" rep=$i result="$r" host_noise=@"$out/rep-$i-cpustat.json"
done
kill "$cp" 2>/dev/null; wait "$cp" 2>/dev/null
kc -n rt-field logs relay > "$out/relay.log" 2>&1
plant_down
