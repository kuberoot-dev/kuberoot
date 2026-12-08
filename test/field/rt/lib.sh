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
clone() {
  local g=$1 d=$2
  mkdir -p "$d"
  rm -f "$d/disk.qcow2"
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
  local smp=4 mem=6144 mac=01
  case "$role" in
    dut) ;;
    plant) smp=1; mem=1024; mac=02 ;;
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
  local l2=()
  [ "$role" = null ] || l2=(-netdev "socket,id=l2,mcast=$RT_L2,localaddr=127.0.0.1" -device "virtio-net-pci,netdev=l2,mac=52:54:00:79:01:$mac")
  echo "=== boot $(date -u +%FT%TZ) role=$role" >> "$d/serial.log"
  qemu-system-x86_64 -name "rt-$role" -enable-kvm -cpu host -smp "$smp" -m "$mem" -machine q35 \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$d/vars.fd" \
    "${drives[@]}" \
    -netdev "user,id=mgmt,$fwd" -device "virtio-net-pci,netdev=mgmt,mac=52:54:00:79:00:$mac" \
    "${l2[@]}" \
    -qmp "unix:$d/qmp.sock,server=on,wait=off" \
    -chardev "file,id=ser,path=$d/serial.log,append=on" -serial chardev:ser \
    -display none -daemonize -pidfile "$d/pid" "$@"
  date -u +%FT%TZ > "$d/boot-start.txt"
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
  rm -f "$d/pid"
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
  [ ! -d "$d" ] || mv "$d" "/work/trash/run-plant-$(date +%s)"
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
