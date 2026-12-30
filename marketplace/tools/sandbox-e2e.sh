#!/usr/bin/env bash
# Installs the catalog's applications into a namespace with helm, as Cozystack
# would, and checks that they work. Nothing cluster-scoped is made.
#
#   sandbox-e2e.sh cluster <distribution> [nodes]   order it, wait, use it
#   sandbox-e2e.sh rebuild                          erase a node of three and see it rejoin
#   sandbox-e2e.sh restart                          restart a node that has a storageClass
#   sandbox-e2e.sh site                             handbook and labs
#   sandbox-e2e.sh remove <release>...              what this script installed
#
# Environment:
#   NAMESPACE   namespace to install into (required)
#   CONTEXT     kubeconfig context (required)
#   CLUSTER     release name (default: kuberoot-<distribution>)
#   HELM_ARGS   more arguments for helm, such as "--set memory=3Gi"
set -euo pipefail

tools="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "${tools}/../.." && pwd)"
apps="${root}/marketplace/repos/kuberoot/packages/apps"
: "${NAMESPACE:?set NAMESPACE}" "${CONTEXT:?set CONTEXT}"

k() { kubectl --context "${CONTEXT}" -n "${NAMESPACE}" "$@"; }
h() { helm --kube-context "${CONTEXT}" -n "${NAMESPACE}" "$@"; }
say() { printf '\n==> %s  %s\n' "$(date -u +%T)" "$*"; }

wait_for() { # seconds command...
  local deadline=$((SECONDS + $1))
  shift
  until "$@" >/dev/null 2>&1; do
    [ "${SECONDS}" -lt "${deadline}" ] || { echo "gave up waiting: $*" >&2; return 1; }
    sleep 3
  done
}

# inside runs kubectl from a pod beside the machines, with the kubeconfig the
# application left there and through its Service.
inside() { k exec -i "${CLUSTER}-client" -- kubectl --kubeconfig /admin/admin.svc "$@"; }

client() {
  k apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: ${CLUSTER}-client
  labels: { app.kubernetes.io/part-of: kuberoot-catalog }
spec:
  automountServiceAccountToken: false
  terminationGracePeriodSeconds: 1
  securityContext: { runAsNonRoot: true, runAsUser: 65534, seccompProfile: { type: RuntimeDefault } }
  volumes: [{ name: admin, secret: { secretName: ${CLUSTER}-admin-kubeconfig } }]
  containers:
    - name: client
      image: docker.io/alpine/k8s:1.37.0
      command: [sleep, infinity]
      env: [{ name: HOME, value: /tmp }]
      volumeMounts: [{ name: admin, mountPath: /admin, readOnly: true }]
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { cpu: 500m, memory: 256Mi } }
YAML
  k wait --for=condition=Ready "pod/${CLUSTER}-client" --timeout=10m >/dev/null
}

endpoints_are() {
  [ "$(k get endpointslice "${CLUSTER}" -o go-template='{{if .endpoints}}{{len .endpoints}}{{else}}0{{end}}')" = "$1" ]
}
nodes_ready() {
  [ "$(inside get nodes --no-headers | awk '$2 == "Ready"' | wc -l)" = "$1" ]
}

cluster() {
  local distribution="${1:?which distribution}" nodes="${2:-1}" start="${SECONDS}"
  CLUSTER="${CLUSTER:-kuberoot-${distribution}}"
  say "${CLUSTER}: ${distribution} on ${nodes}"
  # shellcheck disable=SC2086
  h upgrade --install "${CLUSTER}" "${apps}/kuberoot" \
    --set "distribution=${distribution},nodes=${nodes}" ${HELM_ARGS:-} | grep STATUS
  wait_for 900 endpoints_are "${nodes}"
  say "every node serves the cluster, $((SECONDS - start)) s after the order"
  client
  inside version | grep Server
  case "${distribution}" in
    router) router ;;
    iot) iot ;;
    hypervisor) hypervisor ;;
    workstation) workstation ;;
    *) nodes_and_workload "${nodes}"
       case "${distribution}" in observability) observability ;; ai) ai ;; esac ;;
  esac
  say "done, $((SECONDS - start)) s after the order"
}

nodes_and_workload() {
  wait_for 300 nodes_ready "$1"
  inside get nodes -o wide
  inside create deployment web --image=registry.k8s.io/e2e-test-images/agnhost:2.53 --replicas=2 \
    --dry-run=client -o yaml -- /agnhost netexec --http-port=8080 | inside apply -f -
  inside expose deployment web --port=80 --target-port=8080 --dry-run=client -o yaml | inside apply -f -
  inside rollout status deployment/web --timeout=10m
  answers
}

# answers: a pod reaches the workload by its name, so pods, the pod network,
# Services and DNS all work. DNS is a package, installed after the node.
answers() {
  wait_for 600 inside exec deployment/web -- /agnhost connect web.default.svc.cluster.local:80 --timeout=5s
  echo "web answers through its Service and the cluster's DNS"
}

# peer runs a small server beside the machines, outside the ordered cluster,
# and prints its address.
peer() { # name image command...
  local name="${CLUSTER}-$1" image="$2"
  shift 2
  python3 - "${name}" "${CLUSTER}" "${image}" "$@" <<'PY' | k apply -f - >/dev/null
import json, sys
name, cluster, image, *command = sys.argv[1:]
print(json.dumps({
    "apiVersion": "v1", "kind": "Pod",
    "metadata": {"name": name, "labels": {"app.kubernetes.io/part-of": "kuberoot-catalog", "peer-of": cluster}},
    "spec": {
        "automountServiceAccountToken": False, "terminationGracePeriodSeconds": 1,
        "securityContext": {"runAsNonRoot": True, "runAsUser": 65534, "seccompProfile": {"type": "RuntimeDefault"}},
        "containers": [{"name": "peer", "image": image, "command": command,
                        "securityContext": {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}},
                        "resources": {"requests": {"cpu": "10m", "memory": "32Mi"}, "limits": {"cpu": "500m", "memory": "128Mi"}}}],
    },
}))
PY
  k wait --for=condition=Ready "pod/${name}" --timeout=5m >/dev/null
  k get pod "${name}" -o jsonpath='{.status.podIP}'
}

# router: a port of the router leads to a server behind it, a port that is
# not forwarded leads nowhere, and the API stays open for its administrators.
router() {
  local web address
  web="$(peer web registry.k8s.io/e2e-test-images/agnhost:2.53 /agnhost netexec --http-port=8080)"
  address="$(k get vmi "${CLUSTER}-0" -o jsonpath='{.status.interfaces[0].ipAddress}')"
  inside apply -f - <<YAML
apiVersion: router.kuberoot.dev/v1alpha1
kind: FirewallZone
metadata: { name: tenant }
spec: { links: [eth0], input: Drop, management: true }
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: NATRule
metadata: { name: out }
spec: { masquerade: { outLink: eth0 } }
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: NATRule
metadata: { name: web }
spec: { portForward: { inLink: eth0, protocol: tcp, port: 80, to: ${web}, toPort: 8080 } }
YAML
  inside wait --for=condition=Applied firewallzones/tenant natrules/out natrules/web --timeout=1m
  k exec "${CLUSTER}-client" -- curl -fsS -m 5 "http://${address}/hostname"
  echo " answers behind the router's port 80"
  if k exec "${CLUSTER}-client" -- curl -fsS -m 5 "http://${address}:8080/hostname" 2>/dev/null; then
    echo "port 8080 of the router answers, and nothing opened it" >&2
    return 1
  fi
  echo "port 8080 of the router is closed"
}

# iot: a press reports over Modbus. When it overheats while it runs, one
# message goes to the broker, and no more while it stays hot.
iot() {
  local broker plc
  broker="$(peer broker docker.io/library/eclipse-mosquitto:2.0.22 sh -c \
    'printf "listener 1883\nallow_anonymous true\n" >/tmp/m.conf; (sleep 1; mosquitto_sub -v -t "#") & exec mosquitto -c /tmp/m.conf')"
  plc="$(peer plc docker.io/library/python:3.13-alpine python3 -u -c "$(cat "${tools}/press.py")")"
  inside apply -f - <<YAML
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: { name: press-7 }
spec:
  protocol: modbus-tcp
  address: ${plc}:5020
  every: 1s
  points:
    - { name: temperature, kind: holding, register: 0, type: int16, scale: "0.1", unit: C }
    - { name: running, kind: coil, register: 0 }
---
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Route
metadata: { name: overheat }
spec:
  device: press-7
  points: [temperature]
  when: running && temperature > 80
  to: { mqtt: { broker: "tcp://${broker}:1883", topic: factory/press-7/alarm, qos: 1 } }
YAML
  inside wait --for=condition=Applied devices/press-7 routes/overheat --timeout=1m
  # press.py heats up a minute after its first reader came.
  wait_for 180 sh -c "kubectl --context '${CONTEXT}' -n '${NAMESPACE}' logs '${CLUSTER}-broker' | grep -q press-7/alarm"
  sleep 10
  inside get devices
  k logs "${CLUSTER}-broker" | grep press-7/alarm
  [ "$(k logs "${CLUSTER}-broker" | grep -c press-7/alarm)" = 1 ]
  echo "one message, although the press has been too hot for ten seconds"
}

# observability: a service outside is probed, its measurements reach the
# metrics database, and an alert fires when it goes down.
observability() {
  local web query
  web="$(peer portal registry.k8s.io/e2e-test-images/agnhost:2.53 /agnhost netexec --http-port=8080)"
  wait_for 1200 inside wait packages/kuberoot-observability --for=condition=Ready --timeout=10s
  inside get packages
  inside apply -f - <<YAML
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: { name: portal }
spec: { protocol: http, address: "http://${web}:8080/healthz", every: 5s }
YAML
  inside wait --for=condition=Applied devices/portal --timeout=1m
  query='/api/v1/namespaces/monitoring/services/vmsingle-victoria-metrics:8428/proxy/api/v1/query?query=kuberoot_device_value%7Bdevice%3D%22portal%22%2Cpoint%3D%22up%22%7D'
  wait_for 300 sh -c "kubectl --context '${CONTEXT}' -n '${NAMESPACE}' exec '${CLUSTER}-client' -- kubectl --kubeconfig /admin/admin.svc get --raw '${query}' | grep -q '\"1\"'"
  inside get --raw "${query}"
  echo
  k delete pod "${CLUSTER}-portal" --wait=true >/dev/null
  wait_for 300 sh -c "kubectl --context '${CONTEXT}' -n '${NAMESPACE}' exec '${CLUSTER}-client' -- kubectl --kubeconfig /admin/admin.svc get --raw '${query}' | grep -q '\"0\"'"
  echo "the database knows that the portal is down"
}

# ai: a small language model, served by the node itself.
ai() {
  inside apply -f - <<YAML
apiVersion: ai.kuberoot.dev/v1alpha1
kind: Model
metadata: { name: smollm }
spec:
  replicas: 1
  contextSize: 2048
  source:
    url: ${MODEL_URL:-https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-Q4_K_M.gguf}
    sha256: ${MODEL_SHA256:-2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d}
YAML
  wait_for 600 sh -c "kubectl --context '${CONTEXT}' -n '${NAMESPACE}' exec '${CLUSTER}-client' -- curl -fsS -m 5 http://${CLUSTER}:8000/v1/models | grep -q smollm"
  inside get models
  k exec "${CLUSTER}-client" -- curl -fsS -m 120 "http://${CLUSTER}:8000/v1/chat/completions" -H 'Content-Type: application/json' \
    -d '{"model":"smollm","max_tokens":30,"temperature":0,"messages":[{"role":"user","content":"What is the capital of France?"}]}'
  echo
}

# hypervisor: the node runs a virtual machine of its own.
hypervisor() {
  inside apply -f - <<YAML
apiVersion: vm.kuberoot.dev/v1alpha1
kind: VirtualMachine
metadata: { name: guest }
spec:
  cpus: 1
  memory: 512Mi
  replicas: 1
  disk: { size: 4Gi, image: "${GUEST_IMAGE:-https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2}" }
YAML
  wait_for 900 sh -c "kubectl --context '${CONTEXT}' -n '${NAMESPACE}' exec '${CLUSTER}-client' -- kubectl --kubeconfig /admin/admin.svc get --raw /apis/node.kuberoot.dev/v1alpha1/machines/${CLUSTER}-0.guest/console | grep -aq 'login:'"
  inside get virtualmachines
  inside get --raw "/apis/node.kuberoot.dev/v1alpha1/machines/${CLUSTER}-0.guest/console" | tr -d '\r' | grep -a 'login:' | tail -1
}

# workstation: a desktop is installed and the gateway serves it to a browser.
workstation() {
  local url
  inside create namespace workstation 2>/dev/null || true
  inside apply -f - <<YAML
apiVersion: workstation.kuberoot.dev/v1alpha1
kind: Workspace
metadata: { name: anna }
spec: { owner: anna, cpus: 2, memory: 2Gi, disk: 6Gi, replicas: 1 }
YAML
  wait_for 2400 sh -c "kubectl --context '${CONTEXT}' -n '${NAMESPACE}' exec '${CLUSTER}-client' -- kubectl --kubeconfig /admin/admin.svc get workspace anna -o jsonpath='{.status.phase}' | grep -qx Ready"
  inside get workspaces
  # The address in the status is the node's; the Service leads there as well.
  url="$(inside get workspace anna -o jsonpath='{.status.url}' | sed 's#https://[^/]*#https://'"${CLUSTER}"':6080#')"
  k exec "${CLUSTER}-client" -- curl -fsSkL -m 20 -c /tmp/cookies "${url}" | grep -i -m1 '<title>'
}

# restart gives a single node with a storageClass a new instance, and with it a
# new address, and looks for what the cluster held before.
restart() {
  CLUSTER="${CLUSTER:-kuberoot-edge}"
  local node="${CLUSTER}-0" uid address start="${SECONDS}"
  uid="$(k get vmi "${node}" -o jsonpath='{.metadata.uid}')"
  address="$(k get vmi "${node}" -o jsonpath='{.status.interfaces[0].ipAddress}')"
  inside create configmap marker --from-literal=kept=yes --dry-run=client -o yaml | inside apply -f -
  say "a new instance of ${node}, which had ${address}"
  k delete vmi "${node}" --wait=true >/dev/null
  wait_for 60 endpoints_are 0
  wait_for 900 endpoints_are 1
  [ "$(k get vmi "${node}" -o jsonpath='{.metadata.uid}')" != "${uid}" ]
  say "it serves again at $(k get vmi "${node}" -o jsonpath='{.status.interfaces[0].ipAddress}'), $((SECONDS - start)) s later"
  inside get configmap marker -o jsonpath='the marker was kept: {.data.kept}{"\n"}'
  wait_for 300 nodes_ready 1
  inside get nodes
  answers
}

rebuild() {
  CLUSTER="${CLUSTER:-kuberoot-edge}"
  local node uid start="${SECONDS}"
  node="${CLUSTER}-0"
  inside create configmap marker --from-literal="at=$(date -u +%s)" --dry-run=client -o yaml | inside apply -f -
  uid="$(k get vmi "${node}" -o jsonpath='{.metadata.uid}')"
  say "erasing ${node}, the node that founded the cluster"
  k delete vmi "${node}" --wait=true >/dev/null
  wait_for 60 endpoints_are 2
  inside get configmap marker -o jsonpath='two nodes still serve the marker: {.data.at}{"\n"}'
  wait_for 900 endpoints_are 3
  [ "$(k get vmi "${node}" -o jsonpath='{.metadata.uid}')" != "${uid}" ]
  say "${node} is a member again, $((SECONDS - start)) s after it was erased"
  # The API server asks each control plane's node API in turn, and takes one
  # that has just come back for unavailable for a while.
  wait_for 120 inside get etcdmembers
  inside get etcdmembers
  nodes_ready 3 || wait_for 300 nodes_ready 3
  inside get nodes
  answers
}

# site installs the handbook and the labs. Before a release their image is in
# no registry: with SITE_PARTS=yes the site comes from ConfigMaps instead.
site() {
  local work app part parts=0
  work="$(mktemp -d)"
  if [ -n "${SITE_PARTS:-}" ]; then
    say "the site as ConfigMaps"
    tar -C "${SITE:-${root}/_output/site}" -czf "${work}/site.tar.gz" .
    mkdir "${work}/parts"
    split -b 700K -d "${work}/site.tar.gz" "${work}/parts/"
    for part in "${work}"/parts/*; do
      # Not apply: its annotation would hold the part a second time.
      k create configmap "kuberoot-site-$(basename "${part}")" --from-file="part=${part}" --dry-run=client -o yaml |
        k replace --force -f - >/dev/null
      parts=$((parts + 1))
    done
  fi
  rm -rf "${work}"
  for app in handbook lab; do
    say "kuberoot-${app}"
    if [ "${parts}" -gt 0 ]; then
      SITE_PARTS="${parts}" h upgrade --install "kuberoot-${app}-demo" "${apps}/kuberoot-${app}" \
        --post-renderer "${tools}/site-from-configmaps.py" --wait --timeout 5m | grep STATUS
    else
      h upgrade --install "kuberoot-${app}-demo" "${apps}/kuberoot-${app}" --wait --timeout 5m | grep STATUS
    fi
    k get --raw "/api/v1/namespaces/${NAMESPACE}/services/kuberoot-${app}-demo:80/proxy/${app}/" | grep '<title>'
  done
}

remove() {
  local release
  for release in "$@"; do
    k delete pod "${release}-client" --ignore-not-found --wait=false
    k delete pod -l "peer-of=${release}" --wait=false
    h uninstall "${release}" --ignore-not-found --wait --timeout 10m
  done
}

case "${1:-}" in
  cluster | rebuild | restart | site | remove) "$@" ;;
  *) sed -n '2,16s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
