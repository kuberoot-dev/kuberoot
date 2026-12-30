#!/usr/bin/env bash
# Installs the catalog's applications into a namespace with helm, as Cozystack
# would, and checks that they work. Nothing cluster-scoped is made.
#
#   sandbox-e2e.sh cluster <distribution> [nodes]   order it, wait, use it
#   sandbox-e2e.sh rebuild                          erase a node of three and see it rejoin
#   sandbox-e2e.sh site                             handbook and labs, from _output/site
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
  [ "$(k get endpointslice "${CLUSTER}" -o go-template='{{len .endpoints}}')" = "$1" ]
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
  inside get --raw /apis/node.kuberoot.dev/v1alpha1/etcdmembers |
    python3 -c 'import json,sys; [print(m["metadata"]["name"], m["status"].get("peerURLs"), "learner" if m["status"].get("learner") else "voter") for m in json.load(sys.stdin)["items"]]'
  nodes_ready 3 || wait_for 300 nodes_ready 3
  inside get nodes
  answers
}

remove() {
  local release
  for release in "$@"; do
    k delete pod "${release}-client" --ignore-not-found --wait=false
    h uninstall "${release}" --ignore-not-found --wait --timeout 10m
  done
}

case "${1:-}" in
  cluster | rebuild | site | remove) "$@" ;;
  *) sed -n '2,15s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
