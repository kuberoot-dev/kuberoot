#!/usr/bin/env bash
# The scene of the API a router serves. KUBECONFIG is set by scene.sh.
show() { printf '\033[1;32m$\033[0m %s\n' "$*"; sleep 1; bash -c "$*"; sleep 2; echo; }
show "kubectl version | grep Server"
show "kubectl api-resources"
show "kubectl api-resources --no-headers | wc -l"
show "kubectl get nodes"
show "kubectl get pods -A"
