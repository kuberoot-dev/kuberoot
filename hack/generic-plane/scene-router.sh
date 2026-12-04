#!/usr/bin/env bash
# The router at work: its configuration in the API and on the wire.
show() { printf '\033[1;32m$\033[0m %s\n' "$*"; sleep 1; bash -c "$*"; sleep 2; echo; }
show "kubectl get apiservice v1alpha1.node.kuberoot.dev"
show "kubectl get interfaces.router.kuberoot.dev,routes.router.kuberoot.dev"
show "kubectl get route.router.kuberoot.dev lab -o jsonpath='{.status.conditions}' | python3 -m json.tool"
show "ping -c 3 192.168.77.1"
show "kubectl get --raw /apis/node.kuberoot.dev/v1alpha1/nodeservices | python3 -c 'import json,sys; [print(i[\"metadata\"][\"name\"], i[\"status\"].get(\"state\")) for i in json.load(sys.stdin)[\"items\"]]'"
