#!/bin/bash
# Shared helpers of the rt field stand. Everything runs inside the pod
# kr-rt-stand (KVM, /work on its own volume); nothing here runs on a
# workstation.
#
# Topology: one DUT VM (4 vCPU, 6 GiB) and one plant VM (1 vCPU, 1 GiB) at a
# time, or the null VM (the plant's image with the DUT's shape) for the noise
# floor. eth0 of every VM is QEMU user networking (management: SSH, the
# node API, the Kubernetes API, the stand's registry at 10.0.2.2:5000);
# eth1 is a socket-multicast L2 segment shared by DUT and plant only:
#   DUT 10.79.0.11/24, plant 10.79.0.2/24.
set -euo pipefail
export PATH=/work/bin:/work/go/bin:$PATH TMPDIR=/work/tmp
RT_ROOT=${RT_ROOT:-/work/field-rt}
RT_SCRIPTS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
RT_GOLDEN=$RT_ROOT/golden
RT_RESULTS=$RT_ROOT/results
RT_KEY=$RT_ROOT/ssh/id_ed25519
RT_L2=${RT_L2:-230.79.0.1:17901}
OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
OVMF_VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
# Kernel arguments that kuberoot rt builds into its kernel (CONFIG_CMDLINE,
# with N = the last CPU of a 4-CPU node); the other products get them on
# their boot loader's command line.
RT_KARGS="nohz_full=2-3 rcu_nocbs=2-3 isolcpus=managed_irq,2-3 irqaffinity=0-1 skew_tick=1"
# Management ports forwarded on the pod's loopback, per VM role.
declare -A SSH_PORT=([dut]=2222 [plant]=2223 [null]=2224)

require_stand() {
  [ "$(uname -s)" = Linux ] && [ -e /dev/kvm ] && [ -d "$RT_ROOT" ] || { echo 'run inside kr-rt-stand only' >&2; return 1; }
}
log() { echo "=== $(date -u +%FT%TZ) $*" >&2; }
ssh_key() {
  [ -f "$RT_KEY" ] || { mkdir -p "$(dirname "$RT_KEY")"; ssh-keygen -q -t ed25519 -N '' -f "$RT_KEY"; }
}

# Memory of the guests that already run plus the new one stays under 13 GiB
# of the pod's 14 GiB.
guest_memory_ok() {
  local want=$1 used=0 m
  for m in $(pgrep -a qemu-system | grep -o -- '-m [0-9]*' | awk '{print $2}'); do used=$((used + m)); done
  [ $((used + want)) -le 13312 ] || { echo "guest memory would reach $((used + want)) MiB" >&2; return 1; }
}

# clone <golden dir> <run dir>: a fresh copy-on-write disk of a golden image
# (qcow2 overlay on the golden raw disk) and a fresh copy of its UEFI vars.
# trash <path...>: nothing on the stand is deleted; what is no longer
# needed moves to /work/trash, named by its path and the time.
trash() {
  local p
  mkdir -p /work/trash
  for p in "$@"; do
    [ ! -e "$p" ] || mv "$p" "/work/trash/$(echo "${p#/work/}" | tr / _)-$(date +%s%N)"
  done
}

# clone <golden dir> <run dir>: a fresh copy-on-write disk over the golden
# image. The run directory is reused from run to run: qemu-img writes the
# new overlay over the old one in place, so the disk does not fill with
# clones (serial.log keeps every boot).
clone() {
  local g=$1 d=$2
  mkdir -p "$d"
  qemu-img create -q -f qcow2 -F raw -b "$g/disk.raw" "$d/disk.qcow2"
  cp "$g/vars.fd" "$d/vars.fd"
  cp "$g/product.json" "$d/product.json" 2>/dev/null || true
}

# vm_start <role: dut|plant|null> <dir> [extra qemu args...]
# The disk is <dir>/disk.qcow2 (a clone) or <dir>/disk.raw (while a golden
# image is prepared). MEDIA adds a read-only boot medium, SEED a cloud-init
# seed, ISO a CD-ROM.
vm_start() {
  local role=$1 d=$2; shift 2
  # DUT_SMP changes the DUT's CPU count (RT3's topology change).
  local smp=${DUT_SMP:-4} mem=6144 mac=01
  case "$role" in
    dut) ;;
    plant) smp=2; mem=1024; mac=02 ;;
    null) mac=03 ;;
    *) echo "unknown role $role" >&2; return 1 ;;
  esac
  require_stand
  if [ -f "$d/pid" ] && kill -0 "$(cat "$d/pid")" 2>/dev/null; then echo "$d: already running" >&2; return 1; fi
  guest_memory_ok "$mem"
  local disk=$d/disk.qcow2 fmt=qcow2
  [ -f "$disk" ] || { disk=$d/disk.raw; fmt=raw; }
  [ -f "$d/vars.fd" ] || cp "$OVMF_VARS" "$d/vars.fd"
  local drives=()
  [ -z "${MEDIA:-}" ] || drives+=(-drive "file=$MEDIA,format=raw,if=virtio,snapshot=on,readonly=on")
  drives+=(-drive "file=$disk,format=$fmt,if=virtio,cache=none")
  [ -z "${SEED:-}" ] || drives+=(-drive "file=$SEED,format=raw,if=virtio,readonly=on")
  [ -z "${ISO:-}" ] || drives+=(-cdrom "$ISO")
  local fwd="hostfwd=tcp:127.0.0.1:${SSH_PORT[$role]}-:22"
  if [ "$role" = dut ]; then
    fwd="$fwd,hostfwd=tcp:127.0.0.1:16443-:6443,hostfwd=tcp:127.0.0.1:15000-:50000"
  fi
  # An empty PCIe root port on the DUT, so a NIC can be hot-plugged into it
  # (RT5); it comes after every device, so their addresses do not move.
  local hp=()
  # An explicit -device takes the next free slot before the -drive
  # if=virtio disks do, which would move the disks and break the firmware's
  # saved boot entry: the root port gets a fixed high slot instead.
  [ "$role" != dut ] || hp=(-device pcie-root-port,id=hp1,chassis=1,bus=pcie.0,addr=0x1e)
  local l2=()
  [ "$role" = null ] || l2=(-netdev "socket,id=l2,mcast=$RT_L2,localaddr=127.0.0.1" -device "virtio-net-pci,netdev=l2,mac=52:54:00:79:01:$mac")
  echo "=== boot $(date -u +%FT%TZ) role=$role" >> "$d/serial.log"
  # Every QEMU thread starts on the stand's housekeeping core (threads made
  # later, such as I/O workers, inherit it); pin_vcpus then moves the vCPU
  # threads to their own cores.
  local launch=(qemu-system-x86_64)
  [ "${RT_PIN:-1}" = 0 ] || { pin_layout; launch=(taskset -c "$PIN_HK" qemu-system-x86_64); }
  # With cpu-pm=on a guest's HLT/MWAIT stays in the guest: a halted vCPU
  # keeps its (dedicated) core instead of letting the host put it into
  # C2 (800 µs exit latency on this host), which made millisecond wake-ups
  # on idle vCPUs. Applies to every product alike (RT_CPU_PM=0 turns it off).
  local pm=()
  [ "${RT_CPU_PM:-1}" = 0 ] || pm=(-overcommit cpu-pm=on)
  # The guest's RAM is allocated when QEMU starts (RT_PREALLOC=0 turns it
  # off). Allocated lazily, a vCPU thread faulted host memory in while a
  # test ran, and under the pod's memory limit that fault waited for host
  # reclaim: the null VM's floor while the stand wrote churn images reached
  # 224 ms without it and 986 us with it (floor-load.sh, 2026-12-10/11).
  [ "${RT_PREALLOC:-1}" = 0 ] || pm+=(-mem-prealloc)
  # RT_MEMLOCK=1 also locks QEMU's memory; the stand pod may not lock
  # 7 GiB (mlockall: Cannot allocate memory), so it is off.
  [ "${RT_MEMLOCK:-0}" = 0 ] || pm+=(-overcommit mem-lock=on)
  "${launch[@]}" -name "rt-$role" -enable-kvm -cpu host -smp "$smp" -m "$mem" -machine q35 \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$d/vars.fd" \
    "${drives[@]}" \
    -netdev "user,id=mgmt,$fwd" -device "virtio-net-pci,netdev=mgmt,mac=52:54:00:79:00:$mac" \
    "${l2[@]}" "${hp[@]}" \
    -qmp "unix:$d/qmp.sock,server=on,wait=off" \
    -chardev "file,id=ser,path=$d/serial.log,append=on" -serial chardev:ser \
    -display none -daemonize -pidfile "$d/pid" "${pm[@]}" "$@"
  date -u +%FT%TZ > "$d/boot-start.txt"
  [ "${RT_PIN:-1}" = 0 ] || pin_vcpus "$role" "$d"
}

# pin_layout: the stand pod is Guaranteed with whole CPUs, so its cpuset is
# its own. Group the cpuset into physical cores (SMT siblings) and give:
#   core 0: housekeeping (QEMU main and I/O threads, the pod's tools);
#           its sibling runs the stand's load generators (churn);
#   core 1: DUT/null vCPUs 0 and 1 (one per sibling);
#   core 2: DUT/null vCPU 2, its sibling left idle;
#   core 3: DUT/null vCPU 3, its sibling left idle;
#   core 4: the plant's vCPU 1 (its control loop), vCPU 0 on the sibling.
# Needs five cores (ten CPUs); written to $RT_ROOT/pinning.txt.
pin_layout() {
  [ -z "${PIN_HK:-}" ] || return 0
  local cores
  mapfile -t cores < <(python3 - <<'PY'
import pathlib
def parse(s):
    out = []
    for part in s.strip().split(','):
        if '-' in part:
            a, b = part.split('-'); out += range(int(a), int(b) + 1)
        elif part:
            out.append(int(part))
    return out
mine = set(parse(pathlib.Path('/sys/fs/cgroup/cpuset.cpus.effective').read_text()))
seen, cores = set(), []
for c in sorted(mine):
    if c in seen:
        continue
    sib = [x for x in parse(pathlib.Path(f'/sys/devices/system/cpu/cpu{c}/topology/thread_siblings_list').read_text()) if x in mine]
    seen.update(sib)
    cores.append(' '.join(map(str, sib)))
print('\n'.join(cores))
PY
)
  [ ${#cores[@]} -ge 5 ] || { echo "pinning needs 5 whole cores, the pod has: ${cores[*]}" >&2; return 1; }
  local c0=(${cores[0]}) c1=(${cores[1]}) c2=(${cores[2]}) c3=(${cores[3]}) c4=(${cores[4]})
  PIN_HK=${c0[0]}
  # The housekeeping core's sibling runs the stand's own load generators
  # (RT-B4's churn, image builds), away from QEMU's I/O threads.
  PIN_LOAD=${c0[1]:-${c0[0]}}
  PIN_PLANT0=${c4[1]:-${c4[0]}}
  PIN_DUT0=${c1[0]}; PIN_DUT1=${c1[1]:-${c1[0]}}
  PIN_DUT2=${c2[0]}; PIN_DUT3=${c3[0]}; PIN_PLANT1=${c4[0]}
  PIN_IDLE="${c2[1]:-} ${c3[1]:-}"
  printf 'cores: %s\nhousekeeping %s; plant vCPU0 %s, vCPU1 %s; DUT vCPU0 %s, vCPU1 %s, vCPU2 %s, vCPU3 %s; idle siblings %s\n' \
    "$(printf '[%s] ' "${cores[@]}")" "$PIN_HK" "$PIN_PLANT0" "$PIN_PLANT1" "$PIN_DUT0" "$PIN_DUT1" "$PIN_DUT2" "$PIN_DUT3" "$PIN_IDLE" > "$RT_ROOT/pinning.txt"
  echo "stand load generators $PIN_LOAD" >> "$RT_ROOT/pinning.txt"
  # The pod's own shells and tools stay on the housekeeping core too.
  taskset -pc "$PIN_HK" $$ >/dev/null
}

# pin_vcpus <role> <dir>: each vCPU thread (from QMP query-cpus-fast) to its
# CPU; the result goes to <dir>/pinning.json.
pin_vcpus() {
  local role=$1 d=$2 map
  case "$role" in
    plant) map="$PIN_PLANT0 $PIN_PLANT1" ;;
    # vCPUs past 3 (DUT_SMP) go on the idle siblings.
    *) map="$PIN_DUT0 $PIN_DUT1 $PIN_DUT2 $PIN_DUT3 $PIN_IDLE" ;;
  esac
  for _ in $(seq 1 50); do [ -S "$d/qmp.sock" ] && break; sleep 0.2; done
  python3 "$RT_SCRIPTS/qmp.py" "$d/qmp.sock" query-cpus-fast > "$d/cpus.json"
  python3 - "$d/cpus.json" $map > "$d/pinning.json" <<'PY'
import json, os, sys
cpus = json.load(open(sys.argv[1]))['return']
want = [int(x) for x in sys.argv[2:]]
out = []
for c in cpus:
    i, tid = c['cpu-index'], c['thread-id']
    os.sched_setaffinity(tid, {want[i]})
    out.append({'vcpu': i, 'thread': tid, 'host_cpu': want[i], 'affinity': sorted(os.sched_getaffinity(tid))})
print(json.dumps(out))
PY
}

# vm_stop <dir>: stops the QEMU of a run directory: the pid in its pidfile
# and any other QEMU whose command line names the directory (a pidfile can
# be gone while the VM still runs and holds the forwarded ports).
vm_stop() {
  local d=${1%/} p pids
  pids=$( { [ -f "$d/pid" ] && cat "$d/pid"; for p in $(pgrep -f '^qemu-system-x86_64 ' || true); do
            tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q -- "$d/" && echo "$p"; done; } | sort -u)
  for p in $pids; do kill "$p" 2>/dev/null || true; done
  for p in $pids; do
    for _ in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 1; done
    kill -9 "$p" 2>/dev/null || true
  done
  [ ! -f "$d/pid" ] || mv "$d/pid" "$d/pid.stopped"
}
# vm_stop_all: every VM of the stand, whatever directory it runs from.
vm_stop_all() {
  local p
  for p in $(pgrep -f '^qemu-system-x86_64 -name rt-' || true); do kill "$p" 2>/dev/null || true; done
  for p in $(pgrep -f '^qemu-system-x86_64 -name rt-' || true); do
    for _ in $(seq 1 30); do kill -0 "$p" 2>/dev/null || break; sleep 1; done
    kill -9 "$p" 2>/dev/null || true
  done
  return 0
}

# gssh <role> <command...>: SSH into a Linux guest as the field user.
gssh() {
  local role=$1; shift
  ssh -i "$RT_KEY" -p "${SSH_PORT[$role]}" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR field@127.0.0.1 "$@"
}
gscp() { # gscp <role> <local> <remote>
  scp -i "$RT_KEY" -P "${SSH_PORT[$1]}" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$2" "field@127.0.0.1:$3"
}
# wait_for <pid> <seconds>: waits for one background job, at most that
# long, then kills it. A bare `wait` also waits for the script's own
# `exec > >(tee ...)`, which never ends: never use it.
wait_for() {
  local pid=$1 deadline=$((SECONDS + $2))
  while kill -0 "$pid" 2>/dev/null; do
    if [ $SECONDS -ge $deadline ]; then
      echo "wait_for: job $pid still running after $2 s, killed" >&2
      kill "$pid" 2>/dev/null; sleep 5; kill -9 "$pid" 2>/dev/null; return 124
    fi
    sleep 2
  done
  wait "$pid" 2>/dev/null
}

# test_deadline <seconds> [evidence dir]: a hard limit on the whole test
# script. When it passes, the script gets SIGTERM (its EXIT trap stops the
# VMs), the evidence directory gets a stand-fault.txt, and the queue moves
# to its next line.
test_deadline() {
  local secs=$1 dir=${2:-} me=$$
  # The watchdog ends with the script (checked every 10 s), so it never
  # signals a later process that got the same PID.
  ( end=$((SECONDS + secs))
    while [ $SECONDS -lt $end ]; do kill -0 "$me" 2>/dev/null || exit 0; sleep 10; done
    [ -z "$dir" ] || echo "stand fault: the test passed its hard limit of $secs s and was stopped at $(date -u +%FT%TZ)" > "$dir/stand-fault.txt"
    # SIGTERM runs the script's EXIT trap, which stops its VMs; the queue
    # may start the next test right after, so nothing here touches VMs.
    kill -TERM "$me" 2>/dev/null
    for _ in 1 2 3 4 5 6; do kill -0 "$me" 2>/dev/null || exit 0; sleep 5; done
    kill -9 "$me" 2>/dev/null ) > /dev/null 2>&1 &
  RT_DEADLINE_PID=$!
}

until_ok() { # until_ok <seconds> <command...>
  local deadline=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do [ $SECONDS -lt $deadline ] || return 1; sleep 5; done
}

# CFS bandwidth of this pod's cgroup: a vCPU thread throttled here is a
# stall the guest cannot avoid, so every run records the delta.
pod_cpustat() { awk '$1=="nr_periods"||$1=="nr_throttled"||$1=="throttled_usec"{printf "%s\"%s\":%s", (n++?",":"{"), $1, $2} END{print "}"}' /sys/fs/cgroup/cpu.stat; }
cpustat_delta() { # cpustat_delta <before json> <after json>
  python3 -c 'import json,sys; a,b=json.loads(sys.argv[1]),json.loads(sys.argv[2]); print(json.dumps({k:b[k]-a[k] for k in b}))' "$1" "$2"
}

# kc: kubectl against the DUT's cluster (kubeconfig of the run directory).
# Inside a pod, kubectl falls back to the pod's own namespace when the
# kubeconfig names none; default_ns pins the DUT's kubeconfig to default.
kc() { kubectl --kubeconfig "$RUN/kubeconfig" --request-timeout=30s "$@"; }
default_ns() { kubectl --kubeconfig "$1" config set-context --current --namespace=default >/dev/null; }

# noise_probe <seconds> <out dir>: the round's host-noise floor. Boots a
# clone of the null image (Debian 13, linux-image-rt-amd64, kuberoot's
# kernel arguments, no Kubernetes) with the DUT's shape, runs rtla osnoise
# and then cyclictest on CPUs 2-3 for <seconds> each, and records the pod's
# throttling over the probe.
noise_probe() {
  local secs=$1 out=$2 d=$RT_ROOT/run/null
  mkdir -p "$out"
  clone "$RT_GOLDEN/null" "$d"
  local before after
  vm_start null "$d"
  until_ok 300 gssh null true || { echo 'null VM: no SSH' >&2; vm_stop "$d"; return 1; }
  sleep 30
  before=$(pod_cpustat)
  gssh null "sudo rtla osnoise top -c 2-3 -d ${secs}s -q" > "$out/osnoise.txt" 2>&1 || true
  gssh null "sudo cyclictest --mlockall --policy=fifo --priority=95 --interval=1000 --threads -a 2,3 --mainaffinity=0 --duration=${secs}s --histogram=10000 --quiet --json=/tmp/ct.json >/dev/null && cat /tmp/ct.json" > "$out/cyclictest.json" 2>"$out/cyclictest.err" || true
  after=$(pod_cpustat)
  gssh null 'uname -r; cat /proc/cmdline' > "$out/null-kernel.txt" 2>&1 || true
  cp "$d/pinning.json" "$out/null-pinning.json" 2>/dev/null || true
  cp "$RT_ROOT/pinning.txt" "$out/pinning.txt" 2>/dev/null || true
  vm_stop "$d"
  cpustat_delta "$before" "$after" > "$out/cpustat-delta.json"
}

# ct_summary <cyclictest json>: per CPU min/avg/p99/p99.99/max in µs and
# overflows, from the histogram cyclictest writes with --json.
ct_summary() { python3 "$RT_SCRIPTS/ct-summary.py" "$1"; }

# result <json fields...>: append one line to results/rt.jsonl.
result() {
  mkdir -p "$RT_RESULTS"
  python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1]),sort_keys=True))' "$1" >> "$RT_RESULTS/rt.jsonl"
}

# plant_up: the plant VM, a clone of the null image with a seed of its own
# (new instance ID, so cloud-init configures the plant's interfaces: eth0
# DHCP, eth1 10.79.0.2/24), and p1 copied in.
plant_up() {
  local d=$RT_ROOT/run/plant
  vm_stop "$d" 2>/dev/null || true
  clone "$RT_GOLDEN/null" "$d"
  # Fresh firmware variables: the null image's saved boot entry names the
  # disk at the null VM's PCI address, and the plant's differs. Without
  # entries the firmware boots the disk's removable-media path.
  cp "$OVMF_VARS" "$d/vars.fd"
  printf 'instance-id: rt-plant-%s\nlocal-hostname: rt-plant\n' "$(date +%s)" > "$d/meta-data"
  printf '#cloud-config\nusers:\n  - name: field\n    sudo: ALL=(ALL) NOPASSWD:ALL\n    shell: /bin/bash\n    ssh_authorized_keys: [%s]\n' "$(cat "$RT_KEY.pub")" > "$d/user-data"
  cat > "$d/network-config" <<'YAML'
version: 2
ethernets:
  mgmt:
    match: {macaddress: "52:54:00:79:00:02"}
    set-name: mgmt
    dhcp4: true
  l2:
    match: {macaddress: "52:54:00:79:01:02"}
    set-name: l2
    addresses: [10.79.0.2/24]
YAML
  genisoimage -quiet -output "$d/seed.iso" -volid cidata -joliet -rock "$d/user-data" "$d/meta-data" "$d/network-config"
  SEED=$d/seed.iso vm_start plant "$d"
  until_ok 600 gssh plant true || { echo 'plant: no SSH' >&2; return 1; }
  gssh plant 'sudo cloud-init status --wait >/dev/null 2>&1 || true'
  gscp plant "$RT_ROOT/bin/p1" /tmp/p1
}
plant_down() { vm_stop "$RT_ROOT/run/plant"; }

# Inside the stand pod, whatever sources this file runs on the housekeeping
# core from the start (RT_PIN=0 turns pinning off).
if [ "${RT_PIN:-1}" != 0 ] && [ -r /sys/fs/cgroup/cpuset.cpus.effective ] && [ -d "$RT_ROOT" ]; then
  pin_layout || true
fi

# show <command...>: types the command after a "$ " prompt, then runs it
# (for scenes recorded with capture.sh).
show() {
  python3 - "$@" <<'PY'
import shlex, sys, time
print('$ ', end='', flush=True)
for ch in shlex.join(sys.argv[1:]):
    print(ch, end='', flush=True); time.sleep(0.03)
print()
PY
  "$@"
}
