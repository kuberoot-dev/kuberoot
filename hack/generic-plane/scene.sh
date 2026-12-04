#!/usr/bin/env bash
# Records what hack/e2e/generic-plane.sh set up, as an asciinema cast and a
# GIF (agg): the resources the router's API serves, then the router at work.
# Usage: hack/generic-plane/scene.sh <stand dir>   (SCENE= of generic-plane.sh)
set -euo pipefail
V=$(cd "${1:?stand directory required}" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd)
# A kubeconfig that needs no flags, so the commands read as typed.
cp "$V/cluster.conf" "$V/scene.conf"
kubectl --kubeconfig "$V/scene.conf" config set-cluster "$(kubectl --kubeconfig "$V/scene.conf" config view -o jsonpath='{.clusters[0].name}')" \
  --server https://127.0.0.1:6413 --tls-server-name 10.10.0.11 >/dev/null
for part in api-resources router; do
  KUBECONFIG=$V/scene.conf asciinema rec -q --overwrite --cols 110 --rows 34 \
    -c "bash $HERE/scene-$part.sh" "$V/$part.cast"
  agg --font-size 14 --speed 1.2 "$V/$part.cast" "$V/$part.gif"
done
