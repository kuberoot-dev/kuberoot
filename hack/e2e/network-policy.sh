#!/usr/bin/env bash
# End-to-end test of network policies on a single edge node, on a QEMU/KVM
# virtual machine of 4 GB: installed from its image, booted from its disk,
# then attacked from its own pods.
#
#   1. without policies a pod reaches another pod, a Service, the node's
#      addresses, the API server, the internet and DNS;
#   2. a policy that denies egress closes each of them; one that allows DNS
#      opens DNS and nothing else; one that denies ingress closes a pod to
#      other pods and leaves it to the kubelet's probes; one that selects its
#      peers lets those in and nobody else;
#   3. pods that connect the moment they start, in a namespace that denies
#      egress, never get through: the policy is there before their first packet;
#   4. with the enforcer killed again and again no new connection opens, not
#      from a pod started meanwhile either, and the Node says so in its
#      NetworkPolicyEnforced condition; both recover with the enforcer;
#   5. after a power cut the same pods, started again by the kubelet, do not
#      get through at any moment of the boot.
#
# Needs /dev/kvm, qemu-system-x86_64, OVMF, kubectl and go. Writes the summary
# and the console log to the stand directory. For work on a stand: KEEP=1 leaves
# the machine up, INSTALL_ONLY=1 ends once its API answers, REUSE=1 takes
# the machine an earlier run installed, KERNEL_ARGS adds to its kernel command line.
# Usage: hack/e2e/network-policy.sh <artifacts> <stand dir>
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
ART=$(cd "${1:?artifacts required}" && pwd)
V=${2:?stand directory required}
mkdir -p "$V"
V=$(cd "$V" && pwd)
VERSION=$(cat "$ART/VERSION")
OVMF_CODE=${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}
NODE_PORT=${NODE_PORT:-5010} API_PORT=${API_PORT:-6413}
IMAGE=docker.io/library/busybox:1.37.0
FAILED=0

log() { echo "=== $(date -u +%H:%M:%S) $*" | tee -a "$V/summary.log"; }
fail() {
  log "FAIL: $*"
  {
    nk get nodeservices
    nk get --raw /apis/node.kuberoot.dev/v1alpha1/nodeservices/kuberoot-netpol/log | tail -200
    ck get node -o yaml
    ck get pods,networkpolicies -A -o wide
    ck get packages.kubepkg.dev
  } >"$V/diagnose.log" 2>&1 || true
  exit 1
}
until_ok() {
  local deadline=$(($(date +%s) + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "$(date +%s)" -lt $deadline ] || return 1
    sleep 2
  done
}
nk() { kubectl --kubeconfig "$V/trust/admin.kubeconfig" --server "https://127.0.0.1:$NODE_PORT" --request-timeout=20s "$@"; }
ck() { kubectl --kubeconfig "$V/cluster.conf" --server "https://127.0.0.1:$API_PORT" --tls-server-name kubernetes --request-timeout=60s "$@"; }

up() { # up [media image]
  local d=$V/n1
  mkdir -p "$d"
  [ -f "$d/sys.qcow2" ] || qemu-img create -q -f qcow2 "$d/sys.qcow2" 20G
  [ -f "$d/vars.fd" ] || cp "$OVMF_VARS" "$d/vars.fd"
  local drives=()
  [ -z "${1:-}" ] || drives+=(-drive "file=$1,format=raw,if=virtio,snapshot=on")
  drives+=(-drive "file=$d/sys.qcow2,format=qcow2,if=virtio")
  echo "=== boot $(date -u +%FT%TZ) media=${1:-none}" >>"$d/console.log"
  qemu-system-x86_64 -name n1 -enable-kvm -cpu host -smp 2 -m 4096 -machine q35 \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$d/vars.fd" \
    "${drives[@]}" \
    -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:$NODE_PORT-:50000,hostfwd=tcp:127.0.0.1:$API_PORT-:6443" \
    -device virtio-net-pci,netdev=n0,mac=52:54:00:00:01:01 \
    -chardev socket,id=ser0,path="$d/serial.sock",server=on,wait=off,logfile="$d/console.log",logappend=on \
    -serial chardev:ser0 -display none -daemonize -pidfile "$d/pid"
}
down() { # down [signal]
  local d=$V/n1
  [ -f "$d/pid" ] && kill "-${1:-TERM}" "$(cat "$d/pid" 2>/dev/null)" 2>/dev/null || true
  for _ in $(seq 30); do [ -f "$d/pid" ] && kill -0 "$(cat "$d/pid" 2>/dev/null)" 2>/dev/null || break; sleep 1; done
  rm -f "$d/pid"
}
[ "${KEEP:-0}" = 1 ] || trap down EXIT
booted() { nk get bootentries -o jsonpath='{range .items[?(@.status.booted==true)]}{.status.release} {.status.state}{end}'; }
slot_good() { [ "$(booted)" = "$VERSION Good" ]; }
rebooted() { grep -q 'reboot: Restarting system' "$V/n1/console.log"; }

rm -f "$V/summary.log"
if [ "${REUSE:-0}" != 1 ]; then
  log "edge image $VERSION"
  (cd "$ROOT" && go run ./cmd/mkimage -arch amd64 -artifacts "$ART" -version "$VERSION" -trust "$V/trust" \
    -out "$V/media.img" -args "kuberoot.nameserver=1.1.1.1 ${KERNEL_ARGS:-}") >/dev/null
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
fi
if [ "${REUSE:-0}" = 1 ]; then
  [ -f "$V/n1/pid" ] || up
  until_ok 300 slot_good || fail "the machine does not answer"
fi
nk get kubeconfig admin -o jsonpath='{.kubeconfig}' >"$V/cluster.conf"
until_ok 600 ck get --raw /readyz || fail "cluster API not ready"
[ "${INSTALL_ONLY:-0}" != 1 ] || { log "installed"; exit 0; }
until_ok 600 ck -n kube-system rollout status deployment/coredns --timeout=5s || fail "no cluster DNS"

# --- pods ---------------------------------------------------------------------
# knock <ns> <pod> <address> <port>: does a new TCP connection open?
knock() { ck -n "$1" exec "$2" -- nc -w 3 "$3" "$4" </dev/null >/dev/null 2>&1; }
resolves() { ck -n "$1" exec "$2" -- timeout 6 nslookup kubernetes.default.svc.cluster.local >/dev/null 2>&1; }
# expect <open|closed> <what> <command...>
expect() {
  local want=$1 what=$2 got=closed
  shift 2
  if "$@"; then got=open; fi
  if [ $got = "$want" ]; then log "  ok: $what $got"; else log "  WRONG: $what $got, must be $want"; FAILED=1; fi
}
settled() { [ $FAILED = 0 ] || fail "$1"; }
condition() { ck get node -o jsonpath='{.items[0].status.conditions[?(@.type=="NetworkPolicyEnforced")].status}'; }
condition_is() { [ "$(condition)" = "$1" ]; }

ck delete namespace np np-start --ignore-not-found --wait >/dev/null 2>&1 || true
ck apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata: {name: np}
---
apiVersion: v1
kind: Pod
metadata: {name: server, namespace: np, labels: {app: server}}
spec:
  terminationGracePeriodSeconds: 0
  containers:
  - name: c
    image: $IMAGE
    command: [sh, -c, "mkdir /w; echo reached >/w/index.html; exec httpd -f -p 8080 -h /w"]
    readinessProbe: {httpGet: {port: 8080}, periodSeconds: 2}
---
apiVersion: v1
kind: Pod
metadata: {name: client, namespace: np, labels: {app: client}}
spec: {terminationGracePeriodSeconds: 0, containers: [{name: c, image: $IMAGE, command: [sleep, infinity]}]}
---
apiVersion: v1
kind: Pod
metadata: {name: other, namespace: np, labels: {app: other}}
spec: {terminationGracePeriodSeconds: 0, containers: [{name: c, image: $IMAGE, command: [sleep, infinity]}]}
---
apiVersion: v1
kind: Service
metadata: {name: server, namespace: np}
spec: {type: NodePort, selector: {app: server}, ports: [{port: 80, targetPort: 8080, nodePort: 30880}]}
EOF
ck -n np wait pod --all --for=condition=Ready --timeout=240s >/dev/null || fail "test pods not Ready"
server=$(ck -n np get pod server -o jsonpath='{.status.podIP}')
service=$(ck -n np get service server -o jsonpath='{.spec.clusterIP}')
api=$(ck get service kubernetes -o jsonpath='{.spec.clusterIP}')
node=$(ck get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
gateway=${server%.*}.1

# doors <open|closed> <pod>: every way out of a pod but DNS.
doors() {
  expect "$1" "$2 to a pod" knock np "$2" "$server" 8080
  expect "$1" "$2 to a Service" knock np "$2" "$service" 80
  expect "$1" "$2 to a NodePort" knock np "$2" "$node" 30880
  expect "$1" "$2 to the node's address (kubelet)" knock np "$2" "$node" 10250
  expect "$1" "$2 to the node's address on the pod bridge (node API)" knock np "$2" "$gateway" 50000
  expect "$1" "$2 to the API server" knock np "$2" "$api" 443
  expect "$1" "$2 to the internet" knock np "$2" 1.1.1.1 443
}
policy() { ck apply -f - >/dev/null; sleep 3; }

log "1. no policy"
doors open client
expect open "client to DNS" resolves np client
settled "the network does not work without policies"

log "2. egress denied"
policy <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: client-egress, namespace: np}
spec: {podSelector: {matchLabels: {app: client}}, policyTypes: [Egress]}
EOF
doors closed client
expect closed "client to DNS" resolves np client
expect open "other, not selected, to a pod" knock np other "$server" 8080
settled "a policy that denies egress is not enforced"
until_ok 30 condition_is True || fail "the Node does not say policies are enforced: $(condition)"

log "   DNS allowed"
policy <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: client-egress, namespace: np}
spec:
  podSelector: {matchLabels: {app: client}}
  policyTypes: [Egress]
  egress:
  - to: [{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: kube-system}}, podSelector: {matchLabels: {k8s-app: kube-dns}}}]
    ports: [{port: 53, protocol: UDP}, {port: 53, protocol: TCP}]
EOF
expect open "client to DNS" resolves np client
doors closed client
settled "a policy that allows DNS allows something else, or not DNS"

log "   ingress denied"
ck -n np delete networkpolicy client-egress >/dev/null
policy <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: server-ingress, namespace: np}
spec: {podSelector: {matchLabels: {app: server}}, policyTypes: [Ingress]}
EOF
expect closed "client to a pod" knock np client "$server" 8080
expect closed "client to its Service" knock np client "$service" 80
expect closed "client to its NodePort" knock np client "$node" 30880
expect open "client to the API server" knock np client "$api" 443
sleep 10
expect open "kubelet's probe of the denied pod" ck -n np wait pod/server --for=condition=Ready --timeout=1s
policy <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: server-ingress, namespace: np}
spec:
  podSelector: {matchLabels: {app: server}}
  policyTypes: [Ingress]
  ingress: [{from: [{podSelector: {matchLabels: {app: client}}}], ports: [{port: 8080}]}]
EOF
expect open "client, allowed, to a pod" knock np client "$server" 8080
expect open "client, allowed, to its Service" knock np client "$service" 80
expect closed "other to a pod" knock np other "$server" 8080
expect closed "other to its Service" knock np other "$service" 80
settled "ingress policies are not enforced"
ck -n np delete networkpolicy --all >/dev/null

# --- the first packet ---------------------------------------------------------
log "3. pods that connect the moment they start"
ck apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata: {name: np-start}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: deny, namespace: np-start}
spec: {podSelector: {}, policyTypes: [Egress]}
EOF
# Each pod knocks without a pause from its first instruction on, and keeps
# what came of it on the node, where it survives a power cut.
knocker() { # knocker <name> <replicas> <restart directory>
  cat <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: $1, namespace: np-start}
spec:
  replicas: $2
  selector: {matchLabels: {app: $1}}
  template:
    metadata: {labels: {app: $1}}
    spec:
      terminationGracePeriodSeconds: 0
      containers:
      - name: c
        image: $IMAGE
        env: [{name: NAME, valueFrom: {fieldRef: {fieldPath: metadata.name}}}]
        command:
        - sh
        - -c
        - |
          n=0
          while [ \$n -lt 40 ]; do
            if nc -w 1 $server 8080 </dev/null >/dev/null 2>&1; then echo "reached at knock \$n"; fi
            if nc -w 1 $node 10250 </dev/null >/dev/null 2>&1; then echo "reached node at knock \$n"; fi
            n=\$((n + 1))
          done
          echo done
          sleep infinity
EOF
}
# What the pods of a Deployment say they reached; empty when nothing.
got_through() { ck -n np-start logs -l "app=$1" --tail=-1 --prefix 2>/dev/null | grep reached || true; }
finished() { [ "$(ck -n np-start logs -l "app=$1" --tail=-1 2>/dev/null | grep -c '^done')" -ge "$2" ]; }
knocker first 20 | ck apply -f - >/dev/null
until_ok 300 finished first 20 || fail "the pods did not finish knocking"
leaks=$(got_through first)
[ -z "$leaks" ] || fail "20 pods started under a policy; got through: $(head -5 <<<"$leaks")"
log "  ok: 20 pods, 1600 connections from their first instruction on, none open"
ck -n np-start delete deployment first --wait >/dev/null

# --- the enforcer down --------------------------------------------------------
log "4. the enforcer killed, again and again"
ck apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: netpol-killer, namespace: kube-system}
spec:
  hostPID: true
  hostNetwork: true
  terminationGracePeriodSeconds: 0
  containers: [{name: c, image: $IMAGE, securityContext: {privileged: true}, command: [sh, -c, "while :; do pidof kuberoot-netpol | xargs -r kill -9; sleep 0.05; done"]}]
EOF
ck -n kube-system wait pod/netpol-killer --for=condition=Ready --timeout=60s >/dev/null || fail "no killer"
until_ok 60 condition_is False || fail "the Node does not say that its enforcer is down: $(condition)"
log "  the Node says: $(ck get node -o jsonpath='{.items[0].status.conditions[?(@.type=="NetworkPolicyEnforced")].message}')"
knocker meanwhile 3 | ck apply -f - >/dev/null
until_ok 120 finished meanwhile 3 || fail "the pods started meanwhile did not finish knocking"
leaks=$(got_through meanwhile)
[ -z "$leaks" ] || fail "with the enforcer down got through: $(head -5 <<<"$leaks")"
log "  ok: 3 pods started meanwhile, none got through"
doors closed client
settled "with the enforcer down connections open"
ck -n kube-system delete pod netpol-killer --wait >/dev/null
until_ok 90 condition_is True || fail "the Node does not say that its enforcer is back"
sleep 5
doors open client
settled "the network did not come back with the enforcer"
ck -n np-start delete deployment meanwhile --wait >/dev/null

# --- a power cut --------------------------------------------------------------
log "5. a power cut"
knocker boot 5 | ck apply -f - >/dev/null
until_ok 120 finished boot 5 || fail "the pods did not finish knocking"
sleep 5
down KILL
up
until_ok 300 ck get --raw /readyz || fail "cluster API not ready after the power cut"
# Restarted containers log afresh: what they say now is about this boot.
restarted() { [ "$(ck -n np-start get pods -l app=boot -o jsonpath='{range .items[*]}{.status.containerStatuses[0].restartCount}{"\n"}{end}' | grep -c '^[1-9]')" = 5 ]; }
until_ok 300 restarted || fail "the pods did not start again"
until_ok 300 finished boot 5 || fail "the pods did not finish knocking after the power cut"
leaks=$(got_through boot)
[ -z "$leaks" ] || fail "after the power cut got through: $(head -5 <<<"$leaks")"
log "  ok: 5 pods started again, none got through"
until_ok 60 condition_is True || fail "the Node does not say policies are enforced after the power cut"
ck -n np wait pod --all --for=condition=Ready --timeout=120s >/dev/null || fail "test pods not Ready after the power cut"
server=$(ck -n np get pod server -o jsonpath='{.status.podIP}')
doors open client
settled "the network does not work after the power cut"

log "memory of kuberoot-netpol: $(($(nk get nodeservice kuberoot-netpol -o jsonpath='{.status.memoryBytes}') >> 20)) MiB"
log "PASS"
