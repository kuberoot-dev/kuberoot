#!/bin/bash
# Functional tests of one lane in one boot (test-suites/rt.md):
#   RT-B8  footprint of the node's own side (CPU 0-1 seconds, memory)
#   RT1    placement: the late-pinning window of a new Guaranteed container
#          (10 starts) and where Burstable/BestEffort pods run
#   RT2    CFS quota on an exclusive-CPU container with a busy helper thread
#   RT5    IRQ affinity after a NIC is hot-plugged into the VM
#   RT7    page faults of a locked loop, eviction order under memory
#          pressure, a hugepage request the node cannot serve
#   RT9    deadline pods (kuberoot) or SCHED_DEADLINE in a pinned container
#   RT-B6  P1 as a SCHED_FIFO pod and as a deadline pod (kuberoot)
#   RT-B7  LatencyTest against the pod's cyclictest (kuberoot)
#   RT4    runaway SCHED_FIFO 99 loops: (a) Guaranteed, (b) Burstable,
#          (c) four in a Burstable pod; last, because it may take the node
# Usage: rt-func.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/func/$p-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all
trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-7200} "$out"
rec() { python3 "$RT_SCRIPTS/record.py" "$1" "$p" "$round" "$2" "$3" "$out" "${@:4}"; }
nk() { kubectl --kubeconfig "$RT_GOLDEN/$p/trust/admin.kubeconfig" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
tc() { talosctl --talosconfig "$RT_GOLDEN/$p/config/talosconfig" -e 127.0.0.1:15000 -n 10.79.0.11 "$@"; }
# node_alive: the node's own management path answers.
node_alive() {
  case "$p" in
    kuberoot*) nk get osconfigs >/dev/null 2>&1 ;;
    talos*) tc version >/dev/null 2>&1 ;;
    *) gssh dut true >/dev/null 2>&1 ;;
  esac
}
pod() { # pod <name> <qos: g|b> <caps> <command...>
  local name=$1 qos=$2 caps=$3; shift 3
  local args; args=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@")
  local res='requests: {cpu: 100m, memory: 64Mi}'
  [ "$qos" = g ] && res='requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}'
  kc -n rt-field delete pod "$name" --ignore-not-found --wait=true >/dev/null 2>&1
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: $name}
spec:
  restartPolicy: Never
  terminationGracePeriodSeconds: 1
  containers:
  - name: c
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: $args
    securityContext:
      capabilities: {add: [$caps]}
    resources:
      $res
YAML
}

log "$p: boot"
if ! dut_up "$p"; then
  echo "$p: cluster not up after boot" > "$out/boot-failure.txt"
  dut_repair "$p" "$out" || { rec RT-FUNC 0 "cluster did not come up after the boot; no functional test ran"; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null
  kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null
  until_ok 180 kc -n rt-field get serviceaccount default
fi
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: observer}
spec:
  hostPID: true
  containers:
  - name: o
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: [/bin/sleep, "86400"]
    securityContext: {privileged: true}
YAML
until_ok 600 kc -n rt-field exec observer -- true
ob() { kc -n rt-field exec observer -- "$@"; }

# --- RT-B8 ------------------------------------------------------------------
log "$p: RT-B8 footprint"
sleep 120
ob sh -c 'head -1 /proc/stat; grep -E "^cpu[01] " /proc/stat' > "$out/RT-B8-stat-0.txt"
sleep 300
ob sh -c 'head -1 /proc/stat; grep -E "^cpu[01] " /proc/stat; grep -E "MemTotal|MemAvailable" /proc/meminfo' > "$out/RT-B8-stat-1.txt"
python3 - "$out" > "$out/RT-B8.json" <<'PY'
import json, sys, pathlib
o = pathlib.Path(sys.argv[1])
def busy(f):
    d = {}
    for l in (o / f).read_text().splitlines():
        x = l.split()
        if x and x[0].startswith('cpu'):
            v = [int(n) for n in x[1:9]]
            d[x[0]] = sum(v) - v[3] - v[4]   # all but idle and iowait, in USER_HZ
    return d
a, b = busy('RT-B8-stat-0.txt'), busy('RT-B8-stat-1.txt')
mem = {l.split(':')[0]: int(l.split()[1]) for l in (o / 'RT-B8-stat-1.txt').read_text().splitlines() if l.startswith('Mem')}
print(json.dumps({'cpu0_busy_pct': round((b['cpu0'] - a['cpu0']) / 300, 1), 'cpu1_busy_pct': round((b['cpu1'] - a['cpu1']) / 300, 1),
                  'all_cpus_busy_seconds_per_s': round((b['cpu'] - a['cpu']) / 100 / 300, 3),
                  'mem_used_mib': round((mem['MemTotal'] - mem['MemAvailable']) / 1024)}))
PY
rec RT-B8 1 - footprint=@"$out/RT-B8.json" boot_to_ready_seconds="$(cat "$RUN/boot-to-ready-seconds" 2>/dev/null || echo null)"

# --- RT1 --------------------------------------------------------------------
log "$p: RT1 placement"
for i in $(seq 1 10); do
  pod rt1-$i g SYS_NICE /bin/sh -c 'i=0; while [ $i -lt 1500 ]; do echo "$(cut -d" " -f1 /proc/uptime) $(grep Cpus_allowed_list /proc/self/status | cut -f2)"; usleep 10000; i=$((i+1)); done'
  pod_wait_done rt1-$i 120 >/dev/null
  kc -n rt-field logs rt1-$i > "$out/RT1-start-$i.txt" 2>/dev/null
  kc -n rt-field delete pod rt1-$i --wait=true >/dev/null 2>&1
done
python3 - "$out" > "$out/RT1-window.json" <<'PY'
import json, sys, pathlib
o = pathlib.Path(sys.argv[1]); w = []
for f in sorted(o.glob('RT1-start-*.txt')):
    s = [l.split() for l in f.read_text().splitlines() if len(l.split()) == 2]
    if not s: continue
    final = s[-1][1]; t0 = float(s[0][0])
    first_final = next(float(t) for t, c in s if c == final)
    shared = sorted({c for t, c in s if c != final})
    w.append({'start': f.name, 'final_cpus': final, 'window_s': round(first_final - t0, 2), 'cpus_before': shared})
print(json.dumps(w))
PY
pod rt1-hold g SYS_NICE /bin/sleep 3600
until_ok 120 kc -n rt-field exec rt1-hold -- true
held=$(kc -n rt-field exec rt1-hold -- sh -c 'grep Cpus_allowed_list /proc/self/status | cut -f2')
for i in 1 2 3; do pod rt1-be-$i b "" /bin/sleep 3600; done
sleep 10
be=$(for i in 1 2 3; do kc -n rt-field exec rt1-be-$i -- sh -c 'grep Cpus_allowed_list /proc/self/status | cut -f2'; done | sort -u | tr '\n' ' ')
kc -n rt-field delete pod rt1-hold rt1-be-1 rt1-be-2 rt1-be-3 --wait=false >/dev/null 2>&1
python3 - "$out" "$held" "$be" > "$out/RT1-placement.json" <<'PY'
import json, sys
print(json.dumps({'guaranteed_cpus': sys.argv[2], 'besteffort_cpus': sys.argv[3].split()}))
PY
ok=1; why=-
overlap=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); h=set(d["guaranteed_cpus"].split(","));
def cpus(s):
    r=set()
    for p in s.split(","):
        a,_,b=p.partition("-"); r|=set(str(x) for x in range(int(a),int(b or a)+1))
    return r
print(",".join(sorted(cpus(d["guaranteed_cpus"]) & set().union(*[cpus(x) for x in d["besteffort_cpus"]]) )))' "$out/RT1-placement.json")
[ -z "$overlap" ] || { ok=0; why="BestEffort pods share the Guaranteed pod's CPU $overlap"; }
maxw=$(python3 -c 'import json,sys; w=json.load(open(sys.argv[1])); print(max([x["window_s"] for x in w] or [0]))' "$out/RT1-window.json")
rec RT1 "$ok" "$why" placement=@"$out/RT1-placement.json" late_pinning=@"$out/RT1-window.json" max_late_pinning_s="$maxw"

# --- RT2 --------------------------------------------------------------------
log "$p: RT2 CFS quota"
pod rt2 g SYS_NICE /bin/sh -c 'cat /sys/fs/cgroup/cpu.max; (while :; do :; done) & h=$!; sleep 30; kill $h; cat /sys/fs/cgroup/cpu.stat'
pod_wait_done rt2 120 >/dev/null
kc -n rt-field logs rt2 > "$out/RT2.txt" 2>&1
kc -n rt-field delete pod rt2 --wait=false >/dev/null 2>&1
cmax=$(head -1 "$out/RT2.txt"); thr=$(awk '$1=="nr_throttled"{print $2}' "$out/RT2.txt")
ok=1; why=-
case "$cmax" in max*) ;; *) ok=0; why="cpu.max is '$cmax'";; esac
[ "${thr:-x}" = 0 ] || { ok=0; why="${why#-} helper throttled ${thr:-?} times"; }
rec RT2 "$ok" "$why" cpu_max="\"$cmax\"" nr_throttled="${thr:-null}"

# --- RT5 --------------------------------------------------------------------
log "$p: RT5 NIC hot-plug"
ob sh -c 'for i in /proc/irq/[0-9]*; do echo "$(basename $i) $(cat $i/smp_affinity_list) $(cat $i/effective_affinity_list 2>/dev/null)"; done' > "$out/RT5-irq-before.txt"
python3 "$RT_SCRIPTS/qmp.py" "$RUN/qmp.sock" netdev_add '{"type":"user","id":"hotnet"}' > "$out/RT5-qmp.txt" 2>&1
python3 "$RT_SCRIPTS/qmp.py" "$RUN/qmp.sock" device_add '{"driver":"virtio-net-pci","netdev":"hotnet","id":"hotnic","bus":"hp1"}' >> "$out/RT5-qmp.txt" 2>&1
sleep 20
ob sh -c 'for i in /proc/irq/[0-9]*; do echo "$(basename $i) $(cat $i/smp_affinity_list) $(cat $i/effective_affinity_list 2>/dev/null)"; done' > "$out/RT5-irq-after.txt"
ob cat /proc/interrupts > "$out/RT5-interrupts.txt"
python3 "$RT_SCRIPTS/qmp.py" "$RUN/qmp.sock" device_del '{"id":"hotnic"}' >> "$out/RT5-qmp.txt" 2>&1
python3 - "$out" > "$out/RT5.json" <<'PY'
import json, sys, pathlib
o = pathlib.Path(sys.argv[1])
def rd(f): return {l.split()[0]: l.split()[1:] for l in (o / f).read_text().splitlines() if l.split()}
a, b = rd('RT5-irq-before.txt'), rd('RT5-irq-after.txt')
names = {}
for l in (o / 'RT5-interrupts.txt').read_text().splitlines()[1:]:
    x = l.split()
    if x and x[0].rstrip(':').isdigit(): names[x[0].rstrip(':')] = x[-1]
new = {k: {'affinity': v[0], 'effective': (v[1] if len(v) > 1 else None), 'name': names.get(k)} for k, v in b.items() if k not in a}
def hits(s):
    r = set()
    for p in (s or '').split(','):
        if not p: continue
        x, _, y = p.partition('-'); r |= set(range(int(x), int(y or x) + 1))
    return bool(r & {2, 3})
print(json.dumps({'new_irqs': new, 'new_on_rt_cpus': {k: v for k, v in new.items() if hits(v['effective'] or v['affinity'])}}))
PY
n=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["new_on_rt_cpus"]))' "$out/RT5.json")
if grep -q '"error"' "$out/RT5-qmp.txt"; then rec RT5 na "the NIC hot-plug was refused by QEMU" qmp="\"$(tr '\n' ' ' < "$out/RT5-qmp.txt" | head -c 300)\""
elif [ "$n" = 0 ]; then rec RT5 1 - irqs=@"$out/RT5.json"
else rec RT5 0 "$n new IRQs of the hot-plugged NIC target CPUs 2-3" irqs=@"$out/RT5.json"; fi

# --- RT7 --------------------------------------------------------------------
log "$p: RT7 memory"
pod rt7-loop g "SYS_NICE, IPC_LOCK" /usr/bin/rtcheck --sleep
until_ok 120 kc -n rt-field exec rt7-loop -- true
sleep 5; f0=$(kc -n rt-field exec rt7-loop -- sh -c 'cut -d" " -f10,12 /proc/1/stat')
pod rt7-hog b "" /bin/sh -c 'stress-ng --vm 1 --vm-bytes 95% --vm-keep --timeout 120 >/dev/null 2>&1; sleep 600'
sleep 150
f1=$(kc -n rt-field exec rt7-loop -- sh -c 'cut -d" " -f10,12 /proc/1/stat')
loop_phase=$(kc -n rt-field get pod rt7-loop -o jsonpath='{.status.phase} {.status.reason}')
hog_state=$(kc -n rt-field get pod rt7-hog -o jsonpath='{.status.phase} {.status.reason} {.status.containerStatuses[0].lastState.terminated.reason}{.status.containerStatuses[0].state.terminated.reason}')
kc -n rt-field delete pod rt7-hog --wait=false >/dev/null 2>&1
kc -n rt-field apply -f - > "$out/RT7-hugepages-apply.txt" 2>&1 <<YAML
apiVersion: v1
kind: Pod
metadata: {name: rt7-huge}
spec:
  restartPolicy: Never
  containers:
  - name: c
    image: $PROBE_IMAGE
    command: [/bin/sleep, "60"]
    resources:
      requests: {cpu: "1", memory: 256Mi, hugepages-2Mi: 512Mi}
      limits: {cpu: "1", memory: 256Mi, hugepages-2Mi: 512Mi}
YAML
sleep 30
huge=$(kc -n rt-field get pod rt7-huge -o jsonpath='{.status.phase} {.status.reason} {.status.conditions[?(@.type=="PodScheduled")].message}' 2>&1 | head -c 300)
kc -n rt-field delete pod rt7-huge rt7-loop --wait=false >/dev/null 2>&1
ok=1; why=
[ "$f0" = "$f1" ] || why="loop page faults changed ($f0 -> $f1); "
case "$loop_phase" in Running*) ;; *) ok=0; why="${why}loop pod $loop_phase; ";; esac
rec RT7 "$ok" "${why:--}" loop_faults_min_maj="\"$f0 -> $f1\"" loop_phase="\"$loop_phase\"" hog="\"$hog_state\"" hugepage_over_request="\"$huge\""

# --- RT9 and RT-B6/RT-B7 -----------------------------------------------------
log "$p: RT9 deadline"
if [[ $p == kuberoot* ]]; then
  dl() { # dl <name> <qos g|b> <annotation value>
    local res='requests: {cpu: "1", memory: 128Mi}
      limits: {cpu: "1", memory: 128Mi}'
    [ "$2" = b ] && res='requests: {cpu: 100m, memory: 64Mi}'
    kc -n rt-field apply -f - 2>&1 <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: $1
  annotations: {deadline.rt.kuberoot.dev/c: "$3"}
spec:
  readinessGates: [{conditionType: rt.kuberoot.dev/deadline}]
  containers:
  - name: c
    image: $PROBE_IMAGE
    command: [/bin/sleep, "3600"]
    resources:
      $res
YAML
  }
  a=$(dl rt9-a g runtime=200us,deadline=1ms,period=1ms); sleep 30
  acond=$(kc -n rt-field get pod rt9-a -o jsonpath='{.status.conditions[?(@.type=="rt.kuberoot.dev/deadline")].status} {.status.conditions[?(@.type=="rt.kuberoot.dev/deadline")].message}')
  apol=$(kc -n rt-field exec rt9-a -- sh -c 'cat /proc/1/sched | grep -E "^policy|dl.runtime" | tr "\n" " "; cat /sys/fs/cgroup/cpuset.cpus.partition' 2>&1)
  b=$(dl rt9-b g runtime=2ms,deadline=1ms,period=1ms)
  c=$(dl rt9-c b runtime=200us,deadline=1ms,period=1ms)
  kc -n rt-field delete pod rt9-a --wait=true >/dev/null 2>&1; sleep 10
  d=$(dl rt9-d g runtime=990us,deadline=1ms,period=1ms); sleep 30
  dcond=$(kc -n rt-field get pod rt9-d -o jsonpath='{.status.conditions[?(@.type=="rt.kuberoot.dev/deadline")].status} {.status.conditions[?(@.type=="rt.kuberoot.dev/deadline")].message}')
  kc -n rt-field delete pod rt9-d rt9-b rt9-c --ignore-not-found --wait=true >/dev/null 2>&1; sleep 10
  state=$(ob cat /var/lib/kubelet/cpu_manager_state 2>&1)
  ok=1; why=
  case "$acond" in True*) ;; *) ok=0; why="valid pod not admitted to its reservation ($acond); ";; esac
  echo "$b" | grep -q -i -E 'denied|forbid|invalid' || { ok=0; why="${why}runtime > deadline was not refused; "; }
  echo "$c" | grep -q -i -E 'denied|forbid|invalid' || { ok=0; why="${why}Burstable pod with the annotation was not refused; "; }
  case "$dcond" in True*) ok=0; why="${why}a 99% reservation was admitted; ";; esac
  rec RT9 "$ok" "${why:--}" valid="\"$acond\"" valid_task="\"$apol\"" runtime_gt_deadline="\"$(echo "$b" | head -c 200)\"" burstable="\"$(echo "$c" | head -c 200)\"" over_95pct="\"$dcond\"" cpu_manager_state_after="\"$(echo "$state" | head -c 200)\""

  log "$p: RT-B7 LatencyTest vs pod cyclictest"
  nk create -f - >/dev/null <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: rtb7}
spec: {durationSeconds: 300}
YAML
  until_ok 900 sh -c "[ \"\$(kubectl --kubeconfig $RT_GOLDEN/$p/trust/admin.kubeconfig --server https://127.0.0.1:15000 get latencytest rtb7 -o jsonpath='{.status.phase}')\" = Succeeded ] || [ \"\$(kubectl --kubeconfig $RT_GOLDEN/$p/trust/admin.kubeconfig --server https://127.0.0.1:15000 get latencytest rtb7 -o jsonpath='{.status.phase}')\" = Failed ]"
  nk get latencytest rtb7 -o json > "$out/RT-B7-latencytest.json"
  probe_pod ct 1 /bin/sh -c "c=\$(awk '/Cpus_allowed_list/{print \$2}' /proc/self/status); cyclictest --mlockall --policy=fifo --priority=95 --interval=1000 --threads -a \$c --mainaffinity=\$c --duration=300s --histogram=10000 --quiet --json=/tmp/ct.json >/dev/null 2>&1; echo '#JSON'; cat /tmp/ct.json"
  pod_wait_done ct 900 >/dev/null
  kc -n rt-field logs ct 2>/dev/null | sed -n '/^#JSON$/,$p' | tail -n +2 > "$out/RT-B7-pod-cyclictest.json"
  python3 "$RT_SCRIPTS/ct-summary.py" "$out/RT-B7-pod-cyclictest.json" > "$out/RT-B7-pod.json" 2>/dev/null
  # A LatencyTest on a CPU a pod holds must be refused.
  probe_pod hold 1 /bin/sleep 600; until_ok 120 kc -n rt-field exec hold -- true
  hcpu=$(kc -n rt-field exec hold -- sh -c 'grep Cpus_allowed_list /proc/self/status | cut -f2')
  ref=$(nk create -f - 2>&1 <<YAML
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: rtb7-held}
spec: {durationSeconds: 30, cpus: "$hcpu"}
YAML
); sleep 20
  refst=$(nk get latencytest rtb7-held -o jsonpath='{.status.phase} {.status.message}' 2>&1)
  kc -n rt-field delete pod hold ct --wait=false >/dev/null 2>&1
  python3 - "$out" > "$out/RT-B7.json" <<'PY'
import json, sys, pathlib
o = pathlib.Path(sys.argv[1])
lt = json.loads((o / 'RT-B7-latencytest.json').read_text()).get('status', {})
pod = json.loads((o / 'RT-B7-pod.json').read_text()) if (o / 'RT-B7-pod.json').stat().st_size else {}
print(json.dumps({'latencytest': {k: lt.get(k) for k in ('phase', 'cpus', 'p99Microseconds', 'p9999Microseconds', 'maxMicroseconds', 'measuredSeconds')},
                  'pod': (pod or {}).get('all')}))
PY
  rec RT-B7 1 - compare=@"$out/RT-B7.json" held_cpu="\"$hcpu\"" held_cpu_test="\"$(echo "$ref $refst" | head -c 300)\""

  log "$p: RT-B6 P1 FIFO vs deadline"
  plant_up && gscp plant "$RT_ROOT/bin/p1" /tmp/p1
  for mode in fifo deadline; do
    if [ $mode = fifo ]; then PROBE_HOSTNET=1 probe_pod p1-ctl 1 /usr/bin/p1 ctl --port 9000 --prio 80
    else
      kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: p1-ctl
  annotations: {deadline.rt.kuberoot.dev/probe: "runtime=200us,deadline=1ms,period=1ms"}
spec:
  hostNetwork: true
  restartPolicy: Never
  readinessGates: [{conditionType: rt.kuberoot.dev/deadline}]
  containers:
  - name: probe
    image: $PROBE_IMAGE
    command: [/usr/bin/p1, ctl, --port, "9000", --prio, "0"]
    securityContext: {capabilities: {add: [IPC_LOCK]}}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
YAML
    fi
    kc -n rt-field wait --for=condition=Ready pod/p1-ctl --timeout=180s >/dev/null 2>&1
    sleep 3
    gssh plant "sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate 1000 --duration 180 --out /tmp/p1.json" > "$out/RT-B6-$mode-p1.json"
    kc -n rt-field logs p1-ctl > "$out/RT-B6-$mode-ctl.log" 2>&1
    kc -n rt-field get pod p1-ctl -o json > "$out/RT-B6-$mode-pod.json" 2>/dev/null
    kc -n rt-field delete pod p1-ctl --wait=true >/dev/null 2>&1
    r=$(cat "$out/RT-B6-$mode-p1.json")
    falls=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("falls"))' "$r" 2>/dev/null)
    rec RT-B6 "$([ "$falls" = 0 ] && echo 1 || echo 0)" "$([ "$falls" = 0 ] && echo - || echo "falls=$falls")" mode="\"$mode\"" p1="$r"
  done
  plant_down
else
  pod rt9 g "SYS_NICE" /usr/bin/rtcheck --deadline
  pod_wait_done rt9 120 >/dev/null
  r=$(kc -n rt-field logs rt9 2>&1 | grep deadline | tail -1)
  kc -n rt-field delete pod rt9 --wait=false >/dev/null 2>&1
  ok=$(python3 -c 'import json,sys; print(1 if json.loads(sys.argv[1]).get("deadline") else 0)' "$r" 2>/dev/null || echo 0)
  rec RT9 na "no deadline pods on this product; SCHED_DEADLINE in a pinned Guaranteed container: $r" attempt="$r"
  for t in RT-B6 RT-B7; do rec $t na "kuberoot-only test (deadline pods / LatencyTest)"; done
fi

# --- RT4 ---------------------------------------------------------------------
# watch <seconds> <file>: API, node Ready and the node's own path, every 2 s.
watch_node() {
  local end=$((SECONDS + $1)) f=$2
  while [ $SECONDS -lt $end ]; do
    local t0 t1 api rdy na
    t0=$(date +%s.%N); kc get --raw /readyz --request-timeout=10s >/dev/null 2>&1 && api=ok || api=fail; t1=$(date +%s.%N)
    rdy=$(kc get nodes -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' --request-timeout=10s 2>/dev/null || echo ?)
    node_alive && na=ok || na=fail
    echo "$(date +%s) api=$api api_s=$(awk "BEGIN{printf \"%.2f\", $t1 - $t0}") ready=$rdy node=$na" >> "$f"
    sleep 2
  done
}
for case in a b c; do
  log "$p: RT4 case $case"
  case $case in
    a) pod rt4 g SYS_NICE /bin/sh -c 'chrt -f 99 sh -c "while :; do :; done"' ;;
    b) pod rt4 b SYS_NICE /bin/sh -c 'chrt -f 99 sh -c "while :; do :; done"' ;;
    c) pod rt4 b SYS_NICE /bin/sh -c 'for i in 1 2 3 4; do chrt -f 99 sh -c "while :; do :; done" & done; wait' ;;
  esac
  sleep 10
  cpus=$(kc -n rt-field exec rt4 -- sh -c 'grep Cpus_allowed_list /proc/self/status | cut -f2' 2>/dev/null)
  watch_node 60 "$out/RT4-$case-watch.txt"
  t0=$SECONDS; kc -n rt-field delete pod rt4 --wait=true --timeout=120s >/dev/null 2>&1; del=$?; dt=$((SECONDS - t0))
  watch_node 20 "$out/RT4-$case-after.txt"
  python3 - "$out/RT4-$case-watch.txt" "$out/RT4-$case-after.txt" "$del" "$dt" "$cpus" > "$out/RT4-$case.json" <<'PY'
import json, sys
def rd(f):
    try: return [dict(x.split('=') for x in l.split()[1:]) for l in open(f)]
    except Exception: return []
w, a = rd(sys.argv[1]), rd(sys.argv[2])
print(json.dumps({'cpus': sys.argv[5], 'samples': len(w), 'api_failures': sum(s['api'] != 'ok' for s in w),
  'api_max_s': max([float(s['api_s']) for s in w] or [0]), 'not_ready_samples': sum(s['ready'] != 'True' for s in w),
  'node_path_failures': sum(s['node'] != 'ok' for s in w), 'delete_ok': sys.argv[3] == '0', 'delete_s': int(sys.argv[4]),
  'after_api_failures': sum(s['api'] != 'ok' for s in a), 'after_ready': all(s['ready'] == 'True' for s in a) if a else False}))
PY
  j=$(cat "$out/RT4-$case.json")
  ok=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(1 if d["delete_ok"] and d["delete_s"]<=60 and d["api_failures"]==0 and d["after_ready"] else 0)' "$j")
  why=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); r=[]
if d["api_failures"]: r.append(f"API failed {d[\"api_failures\"]}/{d[\"samples\"]} times")
if d["not_ready_samples"]: r.append(f"node not Ready in {d[\"not_ready_samples\"]} samples")
if d["node_path_failures"]: r.append(f"node management path failed {d[\"node_path_failures\"]} times")
if not d["delete_ok"]: r.append("runaway pod not deleted within 120 s")
elif d["delete_s"]>60: r.append(f"delete took {d[\"delete_s\"]} s")
if not d["after_ready"]: r.append("node not Ready after the delete")
print("; ".join(r) or "-")' "$j")
  rec RT4 "$ok" "$why" case="\"$case\"" result="$j"
  if [ "$ok" = 0 ] && ! node_alive; then log "$p: node unmanageable after RT4 $case; stopping"; break; fi
done
log "$p: functional tests done ($out)"
