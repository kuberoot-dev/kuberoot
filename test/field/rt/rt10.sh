#!/bin/bash
# RT10 (rig P5): PTP time sync under real-time load, and grandmaster loss.
# The plant runs ptp4l as grandmaster on the L2 segment (software
# timestamping: virtio-net has no hardware clock). The DUT follows it:
#   kuberoot: a PTPClock through the node API (ptp4l and phc2sys as node
#     processes on CPUs 0-1), offsets from its status;
#   Linux lanes: linuxptp from the distribution, ptp4l -S as a service on
#     the host, offsets from its log;
#   Talos: no linuxptp on the host: ptp4l (static, from the probe image)
#     in a privileged pod on the host network, the usual way on Talos.
# Phases, 300 s each: idle; RT-B2 load plus P1 at 1 kHz; grandmaster
# stopped; grandmaster back (time to re-lock below 10 µs).
# Usage: rt10.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}; PH=${RT10_PHASE_SECONDS:-300}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/rt10/$p-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
rec() { python3 "$RT_SCRIPTS/record.py" RT10 "$p" "$round" "$1" "$2" "$out" "${@:3}"; }
vm_stop_all
trap 'vm_stop_all' EXIT
test_deadline $((PH * 4 + 3600)) "$out"
nk() { kubectl --kubeconfig "$RT_GOLDEN/kuberoot/trust/admin.kubeconfig" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
dut_up "$p" || { echo boot > "$out/boot-failure.txt"; dut_repair "$p" "$out" || { rec 0 "cluster did not come up"; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null; kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null; until_ok 180 kc -n rt-field get serviceaccount default; }
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
plant_up && gscp plant "$RT_ROOT/bin/p1" /tmp/p1
# The plant image has no linuxptp and no package source to install it
# from: the grandmaster is the stand's own static ptp4l (build-tools.sh).
gscp plant "$RT_ROOT/bin/ptp4l" /tmp/ptp4l
gssh plant '/tmp/ptp4l -v' || { rec 0 "stand fault: ptp4l does not run on the plant" invalid_fixture='"no grandmaster"'; exit 1; }
gm_start() { gssh plant 'sudo pkill ptp4l; sudo nohup /tmp/ptp4l -i l2 -S -m --priority1 10 > /tmp/gm.log 2>&1 < /dev/null &'; }
gm_stop() { gssh plant 'sudo pkill ptp4l'; }
gm_start
# offsets <seconds> <file>: one "epoch offset_ns" line every 2 s.
if [ "$p" = kuberoot ]; then
  nk apply -f - >/dev/null <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: PTPClock
metadata: {name: plant}
spec: {interface: eth1, timestamping: software}
YAML
  offsets() { local end=$((SECONDS + $1)); while [ $SECONDS -lt $end ]; do
      echo "$(date +%s) $(nk get ptpclock plant -o jsonpath='{.status.offsetNanoseconds} {.status.portState} {.status.updatedAt}')" >> "$2"; sleep 2; done; }
elif [[ $p == talos* ]]; then
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: ptp4l}
spec:
  hostNetwork: true
  containers:
  - name: ptp4l
    image: ${PROBE_IMAGE_PTP:-10.0.2.2:5000/rt-probe:v2}
    command: [/usr/bin/ptp4l, -i, enp0s3, -S, -s, -m]
    securityContext: {privileged: true}
    resources: {requests: {cpu: 100m, memory: 64Mi}}
YAML
  until_ok 300 kc -n rt-field exec ptp4l -- true
  offsets() { local end=$((SECONDS + $1)); while [ $SECONDS -lt $end ]; do sleep 2; done
      kc -n rt-field logs ptp4l > "$out/ptp-full.log" 2>&1; }
else
  # linuxptp from the distribution when it installs; otherwise the stand's
  # static ptp4l (the same linuxptp release), recorded in ptp4l-source.txt.
  gssh dut 'command -v ptp4l >/dev/null || { command -v apt-get >/dev/null && sudo timeout 300 apt-get install -y -qq linuxptp >/dev/null || sudo timeout 300 dnf install -y -q linuxptp; } >/dev/null 2>&1; command -v ptp4l' > "$out/ptp4l-source.txt" 2>&1
  if [ ! -s "$out/ptp4l-source.txt" ]; then gscp dut "$RT_ROOT/bin/ptp4l" /tmp/ptp4l; echo "stand static /tmp/ptp4l" > "$out/ptp4l-source.txt"; ptp=/tmp/ptp4l; else ptp=ptp4l; fi
  gssh dut "sudo systemctl stop chrony chronyd systemd-timesyncd 2>/dev/null; sudo pkill ptp4l; sudo nohup $ptp -i l2 -S -s -m > /tmp/ptp.log 2>&1 < /dev/null &"
  offsets() { local end=$((SECONDS + $1)); : > "$out/.mark"; while [ $SECONDS -lt $end ]; do sleep 2; done
      gssh dut 'cat /tmp/ptp.log' > "$out/ptp-full.log"; }
fi
sleep 60
t_idle=$(date +%s); offsets "$PH" "$out/offsets-idle.txt"
# RT load: the housekeeping load pod and P1's controller on a whole CPU.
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
PROBE_HOSTNET=1 probe_pod p1-ctl 1 /usr/bin/p1 ctl --port 9000 --prio 80
kc -n rt-field wait --for=condition=Ready pod/p1-ctl --timeout=300s >/dev/null
( gssh plant "sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate 1000 --duration $PH --out /tmp/p1.json" > "$out/load-p1.json" ) &
pp=$!
t_load=$(date +%s); offsets "$PH" "$out/offsets-load.txt"; wait_for "$pp" 300
kc -n rt-field delete pod load p1-ctl --grace-period=0 --wait=true >/dev/null 2>&1
gm_stop; t_lost=$(date +%s); offsets "$PH" "$out/offsets-lost.txt"
gm_start; t_back=$(date +%s); offsets "$PH" "$out/offsets-back.txt"
[ "$p" = kuberoot ] && nk get --raw /apis/node.kuberoot.dev/v1alpha1/ptpclocks/plant/log > "$out/ptp-full.log" 2>/dev/null
gssh plant 'cat /tmp/gm.log' > "$out/gm.log"
python3 - "$out" "$p" "$t_idle" "$t_load" "$t_lost" "$t_back" "$PH" > "$out/RT10.json" <<'PY'
import json, pathlib, re, statistics, sys
o, lane = pathlib.Path(sys.argv[1]), sys.argv[2]
t = dict(idle=int(sys.argv[3]), load=int(sys.argv[4]), lost=int(sys.argv[5]), back=int(sys.argv[6])); ph = int(sys.argv[7])
samples = {k: [] for k in t}
if lane == 'kuberoot':
    for k in t:
        f = o / f'offsets-{k}.txt'
        for l in (f.read_text().splitlines() if f.exists() else []):
            x = l.split()
            if len(x) >= 3 and x[1].lstrip('-').isdigit():
                samples[k].append((int(x[0]), int(x[1]), x[2]))
else:
    # ptp4l -m lines: "ptp4l[<monotonic s>]: master offset <ns> s<state> freq ..."; times relative to the
    # log's first line, mapped to the wall clock by the phase starts.
    lines = (o / 'ptp-full.log').read_text().splitlines() if (o / 'ptp-full.log').exists() else []
    vals = [(float(m.group(1)), int(m.group(2)), 's' + m.group(3)) for m in
            (re.search(r'ptp4l\[([\d.]+)\]: master offset\s+(-?\d+) s(\d)', l) for l in lines) if m]
    if vals:
        # The log's clock is CLOCK_MONOTONIC: anchor its end at the end of the last phase.
        shift = (t['back'] + ph) - vals[-1][0]
        for ts, off, st in vals:
            w = ts + shift
            for k in ('back', 'lost', 'load', 'idle'):
                if w >= t[k]:
                    if w < t[k] + ph: samples[k].append((w, off, st))
                    break
def stats(xs):
    a = [abs(v) for _, v, _ in xs]
    if not a: return None
    a.sort()
    return {'n': len(a), 'median_abs_ns': statistics.median(a), 'p99_abs_ns': a[int(0.99 * (len(a) - 1))], 'max_abs_ns': a[-1]}
relock = None
for w, v, st in samples['back']:
    if abs(v) < 10000 and (lane != 'kuberoot' or st in ('Synchronized', 's2')):
        relock = round(w - t['back'], 1); break
res = {k: stats(v) for k, v in samples.items()}
res['relock_s'] = relock
print(json.dumps(res))
PY
j=$(cat "$out/RT10.json")
ok=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); i,l=d["idle"],d["load"]; print(1 if i and l and l["p99_abs_ns"] <= 2*max(i["p99_abs_ns"],1000) else 0)' "$j" 2>/dev/null || echo 0)
rec "$ok" "$([ "$ok" = 1 ] && echo - || echo "offset under load beyond 2x idle, or no offsets")" result="$j" p1_under_load=@"$out/load-p1.json"
plant_down
