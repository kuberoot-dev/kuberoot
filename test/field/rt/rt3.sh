#!/bin/bash
# RT3: the control loop across kubelet restarts, reboots, power cuts and a
# change of the node's CPU count. The loop is P1's controller in a
# Guaranteed pod (restartPolicy Always, one whole CPU, host network); the
# plant drives it during each kubelet restart.
#   kubelet restart (kill -9 or the product's restart path) x5: P1 misses
#     across the restart, same CPU before and after;
#   clean reboot x3, power cut (QEMU killed) x2: time until the loop runs
#     again, whether anybody had to act (repairs are done and recorded);
#   CPU count 4 -> 6 -> 4: whether the kubelet starts on the new topology.
# Every event is one results line (RT3, label = event).
# Usage: rt3.sh <lane> [round]
set -uo pipefail
source "$(dirname "$0")/lib.sh"
source "$RT_SCRIPTS/dut.sh"
require_stand
set +e
p=${1:?lane}; round=${2:-1}
export PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v2}
out=$RT_RESULTS/rt3/$p-$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$out"
exec > >(stdbuf -oL -eL tee -a "$out/run.log") 2>&1
vm_stop_all
trap 'vm_stop_all' EXIT
# Hard limit on the whole test, so a hang fails this line only.
test_deadline ${RT_TEST_TIMEOUT:-5400} "$out"
rec() { python3 "$RT_SCRIPTS/record.py" RT3 "$p" "$round" "$1" "$2" "$out" "${@:3}"; }
nk() { kubectl --kubeconfig "$RT_GOLDEN/kuberoot/trust/admin.kubeconfig" --server https://127.0.0.1:15000 --request-timeout=20s "$@"; }
tc() { talosctl --talosconfig "$RT_GOLDEN/$p/config/talosconfig" -e 127.0.0.1:15000 -n 10.79.0.11 "$@"; }

if ! dut_up "$p"; then
  echo "$p: cluster not up after boot" > "$out/boot-failure.txt"
  dut_repair "$p" "$out" || { rec 0 "cluster did not come up after the first boot" label='"boot"'; exit 1; }
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null
  kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null
  until_ok 180 kc -n rt-field get serviceaccount default
  rec 0 "cluster did not come up after the first boot; repaired by hand" label='"first boot"' manual_repair=true
fi
cp "$RUN/product.json" "$out/product.json" 2>/dev/null
kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: loop}
spec:
  hostNetwork: true
  restartPolicy: Always
  containers:
  - name: probe
    image: $PROBE_IMAGE
    imagePullPolicy: IfNotPresent
    command: [/bin/sh, -c, "grep Cpus_allowed_list /proc/self/status; exec /usr/bin/p1 ctl --port 9000 --prio 80"]
    securityContext: {capabilities: {add: [SYS_NICE, IPC_LOCK]}}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
YAML
loop_ready() { [ "$(kc -n rt-field get pod loop -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null)" = true ]; }
loop_cpus() { kc -n rt-field exec loop -- sh -c 'grep Cpus_allowed_list /proc/1/status | cut -f2' 2>/dev/null; }
until_ok 300 loop_ready
plant_up && gscp plant "$RT_ROOT/bin/p1" /tmp/p1

restart_kubelet() {
  case "$p" in
    kuberoot) nk patch nodeservice kubelet --type merge -p "{\"spec\":{\"restartedAt\":\"$(date -u +%FT%TZ)\"}}" >/dev/null ;;
    talos*) tc service kubelet restart >/dev/null ;;
    debian*) gssh dut 'sudo systemctl kill -s KILL k3s' ;;
    ubuntu*) gssh dut 'sudo systemctl kill -s KILL snap.k8s.kubelet' ;;
    centos*) gssh dut 'sudo systemctl kill -s KILL kubelet' ;;
  esac
}
reboot_node() {
  case "$p" in
    kuberoot) nk patch osconfig "$(nk get osconfigs -o jsonpath='{.items[0].metadata.name}')" --type merge -p "{\"spec\":{\"rebootRequestedAt\":\"$(date -u +%FT%TZ)\"}}" >/dev/null ;;
    talos*) tc reboot --wait=false >/dev/null 2>&1 ;;
    *) gssh dut 'sudo systemctl reboot' ;;
  esac
}
# back <label> <t0>: waits up to 15 min for the loop to run again; if it
# does not, repairs where a shell exists (recorded) and waits once more.
back() {
  local label=$1 t0=$2 repaired=false
  DUT_BOOT=$(date -u +%FT%TZ -d "@$t0")
  if ! until_ok 900 loop_ready; then
    echo "$label: loop not back in 900 s" > "$out/boot-failure.txt"
    if dut_repair "$p" "$out"; then repaired=true; until_ok 600 loop_ready; else repaired=none; fi
    mv "$out/boot-failure.txt" "$out/boot-failure-cleared.txt"
  fi
  local dt=$((SECONDS - T0))
  local cpus; cpus=$(loop_cpus)
  if loop_ready && [ "$repaired" = false ]; then rec 1 - label="\"$label\"" seconds_to_loop=$dt cpus="\"$cpus\""
  elif loop_ready; then rec 0 "loop back only after removing the kubelet state by hand" label="\"$label\"" seconds_to_loop=$dt cpus="\"$cpus\"" manual_repair=true
  else rec 0 "loop not back; no repair possible without a shell" label="\"$label\"" manual_repair=false; fi
}

c0=$(loop_cpus); echo "loop cpus $c0"
for i in 1 2 3 4 5; do
  log "$p: kubelet restart $i"
  ( gssh plant "sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate 1000 --duration 60 --out /tmp/p1.json" > "$out/kubelet-$i-p1.json" 2>&1 ) &
  pp=$!
  sleep 20; restart_kubelet; wait_for "$pp" 600
  sleep 20
  until_ok 300 loop_ready
  c1=$(loop_cpus)
  r=$(cat "$out/kubelet-$i-p1.json")
  ok=1; why=
  [ "$c1" = "$c0" ] || { ok=0; why="loop moved from CPU $c0 to $c1; "; }
  falls=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("falls"))' "$r" 2>/dev/null)
  [ "$falls" = 0 ] || { ok=0; why="${why}falls=$falls; "; }
  rec "$ok" "${why:--}" label="\"kubelet restart $i\"" p1="$r" cpus_before="\"$c0\"" cpus_after="\"$c1\""
done
for i in 1 2 3; do
  log "$p: reboot $i"; T0=$SECONDS; reboot_node; sleep 30; back "reboot $i" "$(date +%s)"
done
for i in 1 2; do
  log "$p: power cut $i"; T0=$SECONDS; vm_stop "$RUN"; vm_start dut "$RUN"; back "power cut $i" "$(date +%s)"
done
for n in 6 4; do
  log "$p: CPU count -> $n"
  # A clean shutdown through the power button (ACPI), as an operator who
  # changes the VM's size would do; QEMU is stopped if it has not after 90 s.
  python3 "$RT_SCRIPTS/qmp.py" "$RUN/qmp.sock" system_powerdown >/dev/null 2>&1
  for _ in $(seq 1 45); do kill -0 "$(cat "$RUN/pid" 2>/dev/null)" 2>/dev/null || break; sleep 2; done
  T0=$SECONDS; vm_stop "$RUN"; DUT_SMP=$n vm_start dut "$RUN"; back "CPU count $n" "$(date +%s)"
done
plant_down
log "$p: RT3 done ($out)"
