#!/bin/bash
# RT8: an upgrade that brings a latency regression, caught before it is
# kept, and the way back.
# The planted regression is the gross one on every lane: the upgrade brings
# a kernel that is not fully preemptible and boots without CPU isolation and
# without interrupt affinity, so device interrupts and their softirqs land
# on the real-time CPUs and run there without yielding. Dropping the
# isolation alone was tried first and is too weak: the kubelet's cpusets
# keep the load off the measured CPU anyway, and the gate saw nothing.
#   kuberoot: a LatencyTest with a limit (maxLatencyMicroseconds) on CPUs
#     2-3 gates the node: baseline on release A, Upgrade to the planted
#     release B (build-regressed.sh: PREEMPT_NONE, empty command line, slab
#     debugging on), the same LatencyTest on B, and if it fails, back to A
#     by marking A's boot entry preferred and rebooting, all through the
#     node API.
#   Linux lanes: the distribution's generic kernel is installed and made the
#     default, with preempt=none and without the isolation and affinity
#     arguments, as a package upgrade that switched kernel flavour does;
#     caught with the pod's cyclictest and the same limit; the way back
#     needs the boot loader's default and arguments restored over SSH,
#     which the harness does and records.
#   Talos lanes: talosctl upgrade to an installer whose kernel arguments are
#     preempt=none alone, then talosctl rollback (an API call).
# The gate runs under RT-B2's housekeeping load together with RT-B3's
# network and disk load, which is what a kernel that cannot preempt its
# interrupt work shows under. Its limit comes from the lane's own baseline: the
# gate on A only measures (a limit of RT8_PROBE_LIMIT_US, high enough to
# always finish), and the gate on B must catch RT8_FACTOR_NUM/_DEN times that
# maximum, never less than RT8_LIMIT_US. A fixed absolute limit would say
# nothing here: a VM's floor is an order of magnitude above a machine's, so
# every lane would fail on A before the regression was planted.
# Usage: rt8.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}
ABS_LIMIT=${RT8_LIMIT_US:-200}; GATE_S=${RT8_GATE_SECONDS:-300}
PROBE_LIMIT=${RT8_PROBE_LIMIT_US:-100000}
FACTOR_NUM=${RT8_FACTOR_NUM:-13}; FACTOR_DEN=${RT8_FACTOR_DEN:-10}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/rt8/$p-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all
trap 'vm_stop_all; [ -z "${HTTP:-}" ] || kill "$HTTP" 2>/dev/null' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-9000} "$out"
rec() { python3 "$RT_SCRIPTS/record.py" RT8 "$p" "$round" "$1" "$2" "$out" "${@:3}"; }
nk() { kubectl --kubeconfig "$RT_GOLDEN/kuberoot/trust/admin.kubeconfig" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
tc() { talosctl --talosconfig "$RT_GOLDEN/$p/config/talosconfig" -e 127.0.0.1:15000 -n 10.79.0.11 "$@"; }

up() {
  if ! dut_up "$p"; then
    echo "$p: cluster not up" > "$out/boot-failure.txt"
    dut_repair "$p" "$out" || { rec 0 "cluster did not come up after the first boot"; exit 1; }
    kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null
    kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null
    until_ok 180 kc -n rt-field get serviceaccount default
  fi
}
load() { # load on|off: RT-B2's housekeeping load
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
    # RT-B3's network and disk load: an iperf3 server on the node's network
    # fed from the plant, and fio writing to the node's disk. Small CPU
    # requests leave room for the gate's whole CPU on the smallest node.
    kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: iperf}
spec:
  hostNetwork: true
  containers:
  - name: iperf
    image: $PROBE_IMAGE
    command: [/usr/bin/iperf3, -s]
    resources: {requests: {cpu: 10m, memory: 64Mi}}
---
apiVersion: v1
kind: Pod
metadata: {name: fio}
spec:
  containers:
  - name: fio
    image: $PROBE_IMAGE
    command: [/usr/bin/fio, --name=rw, --filename=/data/fio.bin, --size=256M, --rw=randwrite, --bs=4k, --direct=1, --ioengine=psync, --time_based, --runtime=86400]
    resources: {requests: {cpu: 10m, memory: 128Mi}}
    volumeMounts: [{name: data, mountPath: /data}]
  volumes:
  - name: data
    hostPath: {path: /var/lib/rt-field-fio, type: DirectoryOrCreate}
YAML
    until_ok 300 kc -n rt-field exec iperf -- true
    until_ok 300 kc -n rt-field exec fio -- true
    plant_up
    gssh plant 'command -v iperf3 >/dev/null || sudo apt-get install -y -qq iperf3 >/dev/null' || true
    ( gssh plant "iperf3 -c 10.79.0.11 -t $((GATE_S + 120)) -b 1G" > "$out/iperf3-$(date +%s).txt" 2>&1 || true ) &
    IPERF=$!
  else
    [ -z "${IPERF:-}" ] || { kill "$IPERF" 2>/dev/null; wait "$IPERF" 2>/dev/null; IPERF=; }
    kc -n rt-field delete pod load iperf fio --grace-period=0 --wait=true >/dev/null 2>&1
  fi
}
# gate <label>: prints "pass|fail <max µs>" (LatencyTest on kuberoot, the
# pod's cyclictest elsewhere), under load.
gate() {
  local label=$1 maxus
  load on
  if [ "$p" = kuberoot ]; then
    nk delete latencytest "gate-$label" --ignore-not-found >/dev/null 2>&1
    nk create -f - >/dev/null <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: gate-$label}
spec: {durationSeconds: $GATE_S, maxLatencyMicroseconds: $LIMIT, cpus: "2-3"}
YAML
    until_ok $((GATE_S + 600)) sh -c "kubectl --kubeconfig $RT_GOLDEN/kuberoot/trust/admin.kubeconfig --server https://127.0.0.1:15000 get latencytest gate-$label -o jsonpath='{.status.phase}' | grep -q -E 'Succeeded|Failed'"
    nk get latencytest "gate-$label" -o json > "$out/gate-$label.json"
    load off
    python3 - "$out/gate-$label.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])).get('status', {})
print(('fail' if s.get('overLimitCPUs') or s.get('phase') == 'Failed' else 'pass'), s.get('maxMicroseconds'))
PY
  else
    probe_pod ct 1 /bin/sh -c "c=\$(awk '/Cpus_allowed_list/{print \$2}' /proc/self/status); cyclictest --mlockall --policy=fifo --priority=95 --interval=1000 --threads -a \$c --mainaffinity=\$c --duration=${GATE_S}s --histogram=10000 --quiet --json=/tmp/ct.json >/dev/null 2>&1; echo '#JSON'; cat /tmp/ct.json"
    pod_wait_done ct $((GATE_S + 600)) >/dev/null
    kc -n rt-field logs ct > "$out/gate-$label-ct.log" 2>&1
    sed -n '/^#JSON$/,$p' "$out/gate-$label-ct.log" | tail -n +2 > "$out/gate-$label-ct.json"
    [ -s "$out/gate-$label-ct.json" ] || kc -n rt-field describe pod ct >> "$out/gate-$label-ct.log" 2>&1
    kc -n rt-field delete pod ct --wait=true >/dev/null 2>&1
    load off
    maxus=$(python3 "$RT_SCRIPTS/ct-summary.py" "$out/gate-$label-ct.json" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["all"]["max"])' 2>/dev/null)
    [ -n "$maxus" ] || { echo "fail none"; return; }
    [ "$maxus" -gt "$LIMIT" ] && echo "fail $maxus" || echo "pass $maxus"
  fi
}
booted() { nk get bootentries -o jsonpath='{range .items[?(@.status.booted==true)]}{.status.release} {.status.state}{end}'; }
cmdline() {
  case "$p" in
    kuberoot) kc -n rt-field exec observer -- cat /proc/cmdline 2>/dev/null ;;
    talos*) tc read /proc/cmdline 2>/dev/null ;;
    *) gssh dut 'cat /proc/cmdline' ;;
  esac
}

up
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: observer}
spec:
  hostPID: true
  containers:
  - {name: o, image: $PROBE_IMAGE, command: [/bin/sleep, "86400"], securityContext: {privileged: true}}
YAML
until_ok 300 kc -n rt-field exec observer -- true
cmdline > "$out/cmdline-A.txt"
[ "$p" != kuberoot ] || booted > "$out/booted-A.txt"
LIMIT=$PROBE_LIMIT
read -r gA mA <<<"$(gate A)"
case "$mA" in ''|none|None|*[^0-9]*) mA= ;; esac
if [ -n "$mA" ]; then
  LIMIT=$(( mA * FACTOR_NUM / FACTOR_DEN ))
  [ "$LIMIT" -ge "$ABS_LIMIT" ] || LIMIT=$ABS_LIMIT
else LIMIT=$ABS_LIMIT; fi
log "$p: baseline A: max ${mA:-none} us; the gate on B must catch $LIMIT us"
T0=$SECONDS
case "$p" in
  kuberoot)
    b=$(ls /work/images/kuberoot-rt-regressed/*.tar | head -1)
    rel=$(basename "$b" -amd64.tar); rel=${rel#kuberoot-}
    ( cd "$(dirname "$b")" && exec python3 -m http.server -b 127.0.0.1 8088 ) > "$out/http.log" 2>&1 & HTTP=$!
    sha=$(sha256sum "$b" | cut -d' ' -f1)
    nk create -f - >/dev/null <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: Upgrade
metadata: {name: to-regressed}
spec: {url: "http://10.0.2.2:8088/$(basename "$b")", sha256: "$sha", reboot: true}
YAML
    until_ok 1800 sh -c "kubectl --kubeconfig $RT_GOLDEN/kuberoot/trust/admin.kubeconfig --server https://127.0.0.1:15000 get bootentries -o jsonpath='{range .items[?(@.status.booted==true)]}{.status.release}{end}' | grep -qx '$rel'"
    ;;
  talos*)
    s=$(curl -fsSL -X POST --data-binary $'customization:\n  extraKernelArgs: [preempt=none]\n' https://factory.talos.dev/schematics | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    tc upgrade --image "factory.talos.dev/metal-installer/$s:v1.14.7" --wait=false > "$out/talos-upgrade.txt" 2>&1
    sleep 60
    # The upgrade sequence stops after the install when the node cannot
    # cordon itself, so the new image needs a reboot of its own.
    until_ok 300 tc version
    cmdline | grep -qw preempt=none || { tc reboot --wait=false >> "$out/talos-upgrade.txt" 2>&1; sleep 60; }
    ;;
  *)
    gssh dut 'sudo bash -s regress' < "$RT_SCRIPTS/rt8-linux.sh" > "$out/regress.txt" 2>&1
    gssh dut 'sudo systemctl reboot' >/dev/null 2>&1
    sleep 60
    ;;
esac
until_ok 900 kc get --raw /readyz
until_ok 600 kc -n rt-field exec observer -- true
DUT_BOOT=$(date -u +%FT%TZ -d "-10 min"); DUT_NODE=$(kc get nodes -o jsonpath='{.items[0].metadata.name}')
until_ok 600 fresh || { dut_repair "$p" "$out" && echo repaired-after-upgrade >> "$out/manual-repair.txt"; }
up_s=$((SECONDS - T0))
cmdline > "$out/cmdline-B.txt"
read -r gB mB <<<"$(gate B)"
log "$p: gate on B: $gB (max $mB us)"
T1=$SECONDS; how=none
if [ "$gB" = fail ]; then
  case "$p" in
    kuberoot)
      old=$(nk get bootentries --no-headers -o custom-columns=N:.metadata.name,B:.status.booted | awk '$2 != "true" {print $1}')
      nk patch bootentry "$old" --type merge -p '{"spec":{"preferred":true}}' >/dev/null
      nk patch osconfig "$(nk get osconfigs -o jsonpath='{.items[0].metadata.name}')" --type merge -p "{\"spec\":{\"rebootRequestedAt\":\"$(date -u +%FT%TZ)\"}}" >/dev/null
      how="node API: BootEntry $old preferred, OSConfig reboot"; sleep 60 ;;
    talos*) tc rollback > "$out/talos-rollback.txt" 2>&1; how="talosctl rollback"; sleep 60 ;;
    *)
      gssh dut 'sudo bash -s back' < "$RT_SCRIPTS/rt8-linux.sh" > "$out/rollback.txt" 2>&1
      how="SSH: boot loader default and arguments restored by hand, reboot"
      gssh dut 'sudo systemctl reboot'; sleep 60 ;;
  esac
  until_ok 900 kc get --raw /readyz
  until_ok 600 kc -n rt-field exec observer -- true
fi
back_s=$((SECONDS - T1))
cmdline > "$out/cmdline-after.txt"
[ "$p" != kuberoot ] || booted > "$out/booted-after.txt"
python3 - "$out" > "$out/RT8.json" <<PY
import json, pathlib, sys
o = pathlib.Path(sys.argv[1])
r = lambda f: (o / f).read_text().strip() if (o / f).exists() else None
print(json.dumps({'limit_us': $LIMIT, 'absolute_limit_us': $ABS_LIMIT, 'baseline_factor': $FACTOR_NUM / $FACTOR_DEN,
  'gate_A': '$gA', 'max_A_us': '$mA', 'gate_B': '$gB', 'max_B_us': '$mB',
  'upgrade_s': $up_s, 'back_s': $back_s, 'back_by': '$how', 'cmdline_A': r('cmdline-A.txt'), 'cmdline_B': r('cmdline-B.txt'),
  'cmdline_after': r('cmdline-after.txt'), 'kuberoot_booted_after': r('booted-after.txt')}))
PY
ok=0; why=
if [ -z "$mA" ]; then why="the baseline gate measured nothing"
elif [ "$gB" = pass ]; then why="regression not caught: B passed the gate (max $mB us, limit $LIMIT)"
else
  case "$p" in
    kuberoot) a=$(awk '{print $1}' "$out/booted-A.txt" 2>/dev/null)
      [ -n "$a" ] && grep -q "^$a " "$out/booted-after.txt" 2>/dev/null && { ok=1; why=-; } || why="did not return to A" ;;
    talos*) grep -q 'nohz_full=2-3' "$out/cmdline-after.txt" && { ok=1; why=-; } || why="did not return to A" ;;
    *) grep -q 'nohz_full=2-3' "$out/cmdline-after.txt" && { ok=0; why="caught, but the way back needed SSH (boot loader restored by hand)"; } || why="did not return to A" ;;
  esac
fi
rec "$ok" "$why" result=@"$out/RT8.json"
log "$p: RT8 done ($out)"
