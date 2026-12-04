#!/usr/bin/env bash
# One node of a distribution without containers, router or iot, on a QEMU/KVM
# virtual machine: installed from its image, booted from its disk, then
# checked and measured through its own APIs (docs/generic-control-plane.md).
# Run on the image of kube-apiserver and on the image of kuberoot-apiserver
# to compare them.
#
#   - the cluster API is ready, the distribution's add-ons are applied and
#     the node API it aggregates (node.kuberoot.dev) is Available;
#   - router: an Interface and a Route applied through the API are on the
#     node: the address answers ping from the host, the Route reports Applied;
#   - iot: a Device applied through the API is read by kuberoot-devices;
#   - figures: resources served, the API server's memory (its cgroup, as the
#     node API reports it) and goroutines, objects in the store, and the time
#     from a restart of the API server to /readyz.
#
# Needs /dev/kvm, qemu-system-x86_64, OVMF, kubectl, go, python3 and the
# bridge of hack/e2e/bridge.sh. Writes <stand>/metrics.json, the resources
# served, the summary and the console log.
# Usage: hack/e2e/generic-plane.sh <artifacts> <stand dir> <router|iot>
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
ART=$(cd "${1:?artifacts required}" && pwd)
V=${2:?stand directory required}
DISTRO=${3:?distribution required}
mkdir -p "$V"
V=$(cd "$V" && pwd)
VERSION=$(cat "$ART/VERSION")
OVMF_CODE=${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}
IP=10.10.0.11

log() { echo "=== $(date -u +%H:%M:%S) $*" | tee -a "$V/summary.log"; }
fail() {
  log "FAIL: $*"
  {
    for s in kube-apiserver kuberoot-node kube-controller-manager kuberoot-router kuberoot-devices; do
      echo "##### $s"
      nk get --raw "/apis/node.kuberoot.dev/v1alpha1/nodeservices/$s/log" 2>&1 | grep -v 'list nodes' | tail -200
    done
    echo "##### crds"; ck get crd -o yaml 2>&1 | grep -E '^  name:|^    name:|type:|status:|reason:|message:'
    echo "##### apiservices"; ck get apiservices 2>&1
    echo "##### api-resources"; ck api-resources 2>&1
    echo "##### /apis"; ck get --raw /apis 2>&1
    echo "##### workqueue metrics"; ck get --raw /metrics 2>&1 | grep -E 'workqueue_(adds_total|depth|retries_total|unfinished_work_seconds|longest_running_processor_seconds)\{name="(crdEstablishing|crd_naming_condition_controller|DiscoveryController|crd_autoregistration_controller)"'
    echo "##### readyz"; ck get --raw '/readyz?verbose' 2>&1
    echo "##### nudge"; ck annotate crd routes.router.kuberoot.dev e2e/nudge="$(date +%s)" --overwrite 2>&1; sleep 15
    ck get crd routes.router.kuberoot.dev -o jsonpath='{.status.conditions}' 2>&1; echo
    ck get --raw /metrics 2>&1 | grep -E 'workqueue_(adds_total|depth)\{name="crdEstablishing"' 
  } >"$V/diagnose.log" 2>&1 || true
  exit 1
}
until_ok() {
  local deadline=$(($(date +%s) + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "$(date +%s)" -lt $deadline ] || return 1
    sleep 5
  done
}
nk() { kubectl --kubeconfig "$V/trust/admin.kubeconfig" --server https://127.0.0.1:5010 --request-timeout=20s "$@"; }
ck() { kubectl --kubeconfig "$V/cluster.conf" --server https://127.0.0.1:6413 --tls-server-name "$IP" --request-timeout=10s "$@"; }

up() { # up [media image]
  local d=$V/n1
  mkdir -p "$d"
  [ -f "$d/sys.qcow2" ] || qemu-img create -q -f qcow2 "$d/sys.qcow2" 20G
  [ -f "$d/vars.fd" ] || cp "$OVMF_VARS" "$d/vars.fd"
  local drives=()
  [ -z "${1:-}" ] || drives+=(-drive "file=$1,format=raw,if=virtio,snapshot=on")
  drives+=(-drive "file=$d/sys.qcow2,format=qcow2,if=virtio")
  qemu-system-x86_64 -name n1 -enable-kvm -cpu host -smp 2 -m 2048 -machine q35 \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$d/vars.fd" \
    "${drives[@]}" \
    -netdev user,id=n0,hostfwd=tcp:127.0.0.1:5010-:50000,hostfwd=tcp:127.0.0.1:6413-:6443 \
    -device virtio-net-pci,netdev=n0,mac=52:54:00:00:01:01 \
    -netdev tap,id=n1,ifname=e2etap1,script=no,downscript=no -device virtio-net-pci,netdev=n1,mac=52:54:00:01:01:01 \
    -chardev socket,id=ser0,path="$d/serial.sock",server=on,wait=off,logfile="$d/console.log",logappend=on \
    -serial chardev:ser0 -display none -daemonize -pidfile "$d/pid"
}
down() {
  local d=$V/n1
  [ -f "$d/pid" ] && kill "$(cat "$d/pid" 2>/dev/null)" 2>/dev/null || true
  for _ in $(seq 30); do [ -f "$d/pid" ] && kill -0 "$(cat "$d/pid")" 2>/dev/null || break; sleep 1; done
  rm -f "$d/pid"
}
cleanup() { down; [ -z "${HTTP_PID:-}" ] || kill "$HTTP_PID" 2>/dev/null || true; }
trap cleanup EXIT
booted() { nk get bootentries -o jsonpath='{range .items[?(@.status.booted==true)]}{.status.release} {.status.state}{end}'; }
slot_good() { [ "$(booted)" = "$VERSION Good" ]; }
rebooted() { grep -q 'reboot: Restarting system' "$V/n1/console.log"; }

rm -f "$V/summary.log"
log "$DISTRO image $VERSION"
(cd "$ROOT" && go run ./cmd/mkimage -arch amd64 -artifacts "$ART" -version "$VERSION" -trust "$V/trust" \
  -out "$V/media.img" -args "kuberoot.nameserver=1.1.1.1 kuberoot.ip=eth1:$IP/24") >/dev/null
up "$V/media.img"
until_ok 600 nk get osconfigs || fail "no node API on the live system"
nk create -f - >/dev/null <<EOF
apiVersion: node.kuberoot.dev/v1alpha1
kind: Installation
metadata: {name: install}
spec: {disk: vdb, reboot: true}
EOF
until_ok 900 rebooted || fail "installation did not finish"
down
up
until_ok 600 slot_good || fail "did not boot its installed slot ($(booted || true))"
nk get kubeconfig admin -o jsonpath='{.kubeconfig}' >"$V/cluster.conf"
until_ok 600 ck get --raw /readyz || fail "cluster API not ready"
log "cluster API ready: $(ck version -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')"

case $DISTRO in router) group=router.kuberoot.dev ;; iot) group=devices.kuberoot.dev ;; *) fail "unknown distribution $DISTRO" ;; esac
until_ok 300 ck get crd "safeguards.$group" || fail "the add-ons were not applied"
available() { [ "$(ck get apiservice v1alpha1.node.kuberoot.dev -o jsonpath='{.status.conditions[?(@.type=="Available")].status}')" = True ]; }
until_ok 300 available || fail "node API not Available: $(ck get apiservice v1alpha1.node.kuberoot.dev -o jsonpath='{.status.conditions}')"
ck get --raw /apis/node.kuberoot.dev/v1alpha1/nodeservices >/dev/null || fail "node API not reachable through the cluster API"
log "add-ons applied; node.kuberoot.dev Available and served through the cluster API"

# --- the distribution's own work --------------------------------------------
if [ "$DISTRO" = router ]; then
  sudo ip addr add 192.168.77.2/24 dev e2ebr 2>/dev/null || true
  cat >"$V/router.yaml" <<EOF
apiVersion: v1
kind: List
items:
- {apiVersion: router.kuberoot.dev/v1alpha1, kind: Interface, metadata: {name: lan}, spec: {link: eth1, addresses: [$IP/24, 192.168.77.1/24]}}
- {apiVersion: router.kuberoot.dev/v1alpha1, kind: Route, metadata: {name: lab}, spec: {destination: 198.51.100.0/24, gateway: 192.168.77.2, link: eth1}}
EOF
  # The CRDs may be created but not yet in discovery.
  until_ok 120 ck apply -f "$V/router.yaml" || fail "router configuration refused: $(ck apply -f "$V/router.yaml" 2>&1)"
  until_ok 120 ping -c 1 -W 1 192.168.77.1 || fail "the address applied through the API does not answer"
  route_ready() { [ "$(ck get route.router.kuberoot.dev lab -o jsonpath='{.status.conditions[?(@.type=="Applied")].status}')" = True ]; }
  until_ok 120 route_ready || fail "Route lab not Applied: $(ck get route.router.kuberoot.dev lab -o jsonpath='{.status}')"
  log "router: 192.168.77.1 answers ping, Route lab Applied"
else
  mkdir -p "$V/www" && echo ok >"$V/www/index.html"
  python3 -m http.server -d "$V/www" -b 127.0.0.1 8088 >"$V/http.log" 2>&1 &
  HTTP_PID=$!
  cat >"$V/device.yaml" <<EOF
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: web}
spec: {protocol: http, address: "http://10.0.2.2:8088/", every: 2s}
EOF
  until_ok 120 ck apply -f "$V/device.yaml" || fail "device refused: $(ck apply -f "$V/device.yaml" 2>&1)"
  read_ok() { [ -n "$(ck get device.devices.kuberoot.dev web -o jsonpath='{.status.lastRead}')" ]; }
  until_ok 120 read_ok || fail "Device web has no status"
  status=$(ck get device.devices.kuberoot.dev web -o jsonpath='{.status}')
  log "iot: Device web read: ${status:0:300}"
fi

# --- figures ------------------------------------------------------------------
sleep 60
ck api-resources --no-headers >"$V/api-resources.txt"
mem=$(nk get nodeservice kube-apiserver -o jsonpath='{.status.memoryBytes}')
# Read whole first: head would cut kubectl off with SIGPIPE under pipefail.
profile=$(ck get --raw '/debug/pprof/goroutine?debug=1')
gor=$(awk 'NR == 1 {print $NF}' <<<"$profile")
objects=0
while read -r r; do
  n=$(ck get "$r" -A --no-headers 2>/dev/null | grep -c . || true)
  objects=$((objects + n))
done < <(ck api-resources --verbs=list -o name)
before=$(date +%s.%N)
nk patch nodeservice kube-apiserver --type merge -p "{\"spec\":{\"restartedAt\":\"$(date -u +%FT%TZ)\"}}" >/dev/null
# The old process answers until it stops: wait for it to go, then for /readyz.
for _ in $(seq 300); do ck get --raw /readyz >/dev/null 2>&1 || break; sleep 0.1; done
for _ in $(seq 1200); do ck get --raw /readyz >/dev/null 2>&1 && break; sleep 0.1; done
after=$(date +%s.%N)
cat >"$V/metrics.json" <<EOF
{"distro": "$DISTRO", "version": "$VERSION", "api_resources": $(wc -l <"$V/api-resources.txt"),
 "apiserver_memory_bytes": ${mem:-null}, "goroutines": ${gor:-null}, "objects": $objects,
 "restart_to_ready_seconds": $(echo "$after - $before" | bc)}
EOF
log "figures: $(cat "$V/metrics.json" | tr -d '\n')"
[ -z "${SCENE:-}" ] || "$SCENE" "$V"
log "PASS"
