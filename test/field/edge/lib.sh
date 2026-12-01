#!/bin/bash
# All runtime paths are in the owned PVC. Never run VM commands on the Mac.
set -euo pipefail
export PATH=/work/bin:$PATH TMPDIR=/work/tmp
export FIELD_UBUNTU_MIRROR=${FIELD_UBUNTU_MIRROR-http://de.archive.ubuntu.com/ubuntu}
FIELD_ROOT=${FIELD_ROOT:-/work/field-edge}
FIELD_SCRIPTS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
require_stand() {
  test "$(uname -s)" = Linux || { echo 'Run inside kr-edge-stand only' >&2; return 1; }
  test "$FIELD_ROOT" = /work/field-edge || { echo 'Unexpected field root' >&2; return 1; }
  python3 "$FIELD_SCRIPTS/preflight.py"
}
show() {
  python3 - "$@" <<'PY'
import sys,time,shlex
print('$ ',end='',flush=True)
for ch in shlex.join(sys.argv[1:]):
    print(ch,end='',flush=True); time.sleep(.012)
print()
PY
  "$@"
}
# All L2 forwarding uses unprivileged multicast. Gateway guests own NAT/netem.
network_create() { require_stand; }
vm_start() {
  local id=$1 media=${2:-${SEED_MEDIA:-}} d="${VM_DIR:-$FIELD_ROOT/vm-$1}"
  [[ $id =~ ^[123]$ ]] || return 1
  require_stand
  [[ $d == "$FIELD_ROOT/"* ]] || return 1
  python3 - "$id" <<'CHECK'
import pathlib,sys
memory=4096
for path in pathlib.Path('/proc').glob('[0-9]*/cmdline'):
    try: args=path.read_bytes().decode().split('\0')
    except (OSError,UnicodeError): continue
    if not args or not args[0].endswith('qemu-system-x86_64'): continue
    if '-name' in args and args[args.index('-name')+1]=='field-edge-'+sys.argv[1]:
        raise SystemExit('DUT with this ID is still running; stop it explicitly first')
    if '-m' in args: memory+=int(args[args.index('-m')+1])
if memory>13312: raise SystemExit('Guest RAM would exceed 13 GiB; reduce topology before launching')
CHECK
  mkdir -p "$d"
  test -f "$d/system.raw" || qemu-img create -f raw "$d/system.raw" 32G
  test -f "$d/vars.fd" || cp /usr/share/OVMF/OVMF_VARS_4M.fd "$d/vars.fd"
  local drives=()
  [[ ${FAULT_FIXTURE:-0} != 1 ]] || drives+=(-smbios type=1,serial=field-edge-fault-test)
  test -z "${BOOT_ISO:-}" || drives+=(-cdrom "$BOOT_ISO")
  test -z "$media" || drives+=(-drive "file=$media,format=raw,if=virtio,snapshot=on")
  local systemdrive=(-drive "file=$d/system.raw,format=raw,if=virtio,cache=none")
  if [[ ${BLOCK_FAULTS:-0} == 1 ]]; then
    systemdrive=(-blockdev "driver=file,filename=$d/system.raw,node-name=physical,cache.direct=on,cache.no-flush=off"
      -blockdev driver=raw,file=physical,node-name=disk
      -object throttle-group,id=field-throttle
      -blockdev driver=throttle,file=disk,throttle-group=field-throttle,node-name=throttled
      -device virtio-blk-pci,drive=throttled,id=system,addr=0x3,werror=report,rerror=report)
    # Keep the slot a plain -drive if=virtio gets after the NIC. The golden
    # NVRAM boot entry names PciRoot(0x0)/Pci(0x3,0x0); an explicit -device
    # would take 0x2 and OVMF would fall through to the UEFI shell.
  fi
  # QEMU 7.2 can merge guest writes into one request whose 4 KiB-padded
  # vector exceeds IOV_MAX on the cache=none raw file, and then fails it with
  # EINVAL without any host write; keep virtio-blk request merging off.
  # A UNIX socket path is limited to 107 bytes. Long trial directories get
  # their QMP sockets in a short per-directory path, linked from the trial.
  local sockdir=$d
  if (( ${#d} > 90 )); then
    sockdir=$FIELD_ROOT/qmp/$(printf %s "$d" | md5sum | cut -c1-12)
    mkdir -p "$sockdir"
    ln -sfn "$sockdir/qmp.sock" "$d/qmp.sock"
    ln -sfn "$sockdir/qmpe.sock" "$d/qmpe.sock"
  fi
  local launch=(qemu-system-x86_64)
  if [[ ${FIELD_IO_TRACE:-0} == 1 ]];then
    test -f "$FIELD_ROOT/io-observation/qemu-io-observation.so"
    launch=(env "LD_PRELOAD=${FIELD_IO_EXTRA_PRELOAD:+$FIELD_IO_EXTRA_PRELOAD:}$FIELD_ROOT/io-observation/qemu-io-observation.so" "FIELD_IO_DIAGNOSTIC_LOG=$d/host-io-syscalls.jsonl" qemu-system-x86_64)
  fi
  "${launch[@]}" -name "field-edge-$id" -enable-kvm -cpu host -smp 2 -m 4096 -machine q35 -rtc "base=${RTC_BASE:-utc}" \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
    -drive "if=pflash,format=raw,file=$d/vars.fd" "${drives[@]}" \
    "${systemdrive[@]}" -global virtio-blk-pci.request-merging=${FIELD_VIRTIO_BLK_MERGE:-off} ${FIELD_QEMU_EXTRA:-} \
    -netdev "socket,id=lan,mcast=230.78.0.1:17801,localaddr=127.0.0.1" \
    -device "virtio-net-pci,netdev=lan,mac=52:54:00:78:00:0$id" \
    -qmp "unix:$sockdir/qmp.sock,server=on,wait=off" \
    -qmp "unix:$sockdir/qmpe.sock,server=on,wait=off" \
    -serial "file:$d/serial.log" -display none -daemonize -pidfile "$d/pid"
  date -u +%FT%TZ > "$d/boot-start.txt"
}

# kubectl wait --all fails at once when no node has registered yet, which is
# normal right after the API answers; wait for a node first, then for Ready.
wait_nodes_ready() {
  local timeout=${1:-300} deadline=$((SECONDS+${1:-300}))
  until [ -n "$(kubectl get nodes -o name --request-timeout=5s 2>/dev/null)" ]; do
    [ $SECONDS -lt $deadline ] || { echo "no node registered within ${timeout}s" >&2; return 1; }
    sleep 3
  done
  kubectl wait --for=condition=Ready nodes --all --timeout=$((deadline-SECONDS>30?deadline-SECONDS:30))s
}
