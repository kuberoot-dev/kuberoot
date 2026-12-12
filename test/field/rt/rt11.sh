#!/bin/bash
# RT11 (rig P2): a virtual EtherCAT segment. The plant runs KickCAT's
# network_simulator with one emulated CiA 402 drive (its
# slave_configs/ecat402-drive.json) on the L2 segment; the DUT runs the
# master, p2's ecat_master (SOEM's ec_sample with counters), in a
# Guaranteed pod on one whole CPU (host network, raw socket, SOEM's RT
# thread). Per run: cycles, working-counter errors, their longest run, late
# wake-ups of the cyclic thread, worst wake-up. At 1 kHz and 4 kHz, idle
# and under RT-B2's housekeeping load; RT11_SECONDS each (120).
# A software slave does not process frames on the fly as an ESC does and
# distributed clocks are not emulated: this checks the master's cycle
# discipline on each product, not EtherCAT timing.
# Usage: rt11.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}; SECS=${RT11_SECONDS:-120}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/rt11/$p-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all; trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-5400} "$out"
rec() { python3 "$RT_SCRIPTS/record.py" RT11 "$p" "$round" "$1" "$2" "$out" "${@:3}"; }
dut_up "$p" || { echo boot > "$out/boot-failure.txt"; dut_repair "$p" "$out" || { rec 0 "cluster did not come up"; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null; kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null; until_ok 180 kc -n rt-field get serviceaccount default; }
log "$p: the node is up"
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
case "$p" in kuberoot) ifc=eth1 ;; talos*) ifc=enp0s3 ;; *) ifc=l2 ;; esac
log "$p: starting the plant"
plant_up
log "$p: copying the slave simulator to the plant"
gscp plant "$RT_ROOT/bin/network_simulator" /tmp/network_simulator
gssh plant 'mkdir -p /tmp/ec'
for f in ecat402-drive.json ecat402-drive.xml; do gscp plant "$RT_ROOT/ethercat/slave_configs/$f" "/tmp/ec/$f"; done
log "$p: starting the slave simulator"
gssh plant 'cd /tmp/ec && sudo nohup taskset -c 1 chrt -f 80 /tmp/network_simulator -i l2 -s ecat402-drive.json > /tmp/ec/sim.log 2>&1 < /dev/null & sleep 2; tail -3 /tmp/ec/sim.log'
log "$p: the slave simulator is running"
master() { # master <label> <cycle us>
  log "$p: master $1 at $2 us: starting"
  kc -n rt-field delete pod ecm --ignore-not-found --wait=true >/dev/null 2>&1
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: ecm}
spec:
  hostNetwork: true
  restartPolicy: Never
  containers:
  - name: ecm
    image: $PROBE_IMAGE
    command: [/usr/bin/ecat_master, $ifc, "$2", "$SECS"]
    securityContext: {privileged: true}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
YAML
  local before; before=$(pod_cpustat)
  pod_wait_done ecm $((SECS + 300)) >/dev/null
  cpustat_delta "$before" "$(pod_cpustat)" > "$out/$1-cpustat.json"
  kc -n rt-field logs ecm > "$out/$1.log" 2>&1
  local j; j=$(grep '^{' "$out/$1.log" | tail -1)
  if [ -z "$j" ]; then rec 0 "master did not reach OP with the simulated slave: $(grep -v '^$' "$out/$1.log" | tail -2 | tr '\n' ' ' | head -c 200)" label="\"$1\""; return; fi
  local ok why
  ok=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(1 if d["wkc_errors"]==0 else 0)' "$j")
  why=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(f"{d[\"wkc_errors\"]} WKC errors in {d[\"cycles\"]} cycles (longest run {d[\"longest_wkc_error_run\"]})" if d["wkc_errors"] else "-")' "$j")
  rec "$ok" "$why" label="\"$1\"" result="$j" host_noise=@"$out/$1-cpustat.json"
}
load() {
  if [ "$1" = on ]; then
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
  else kc -n rt-field delete pod load --grace-period=0 --wait=true >/dev/null 2>&1; fi
}
master 1k-idle 1000
master 4k-idle 250
load on
master 1k-load 1000
master 4k-load 250
load off
gssh plant 'cat /tmp/ec/sim.log' > "$out/simulator.log" 2>&1
plant_down
