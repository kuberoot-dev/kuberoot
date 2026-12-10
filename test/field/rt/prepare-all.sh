#!/bin/bash
# Prepares every golden image in turn (they share the DUT's forwarded
# ports, so one at a time); a failed product does not stop the others.
# Usage: prepare-all.sh [product...]
set -uo pipefail
S=$(cd "$(dirname "$0")" && pwd)
L=/work/field-rt/logs
mkdir -p "$L"
for p in "${@:-debian ubuntu centos talos kuberoot}"; do
  for q in $p; do
    case "$q" in
      talos) s=prepare-talos.sh; a=() ;;
      talos-doc) s="env TALOS_LANE=doc $S/prepare-talos.sh"; a=() ;;
      kuberoot) s=prepare-kuberoot.sh; a=() ;;
      *) s=prepare-linux.sh; a=("$q") ;;
    esac
    echo "=== $(date -u +%FT%TZ) prepare $q"
    (source "$S/lib.sh"; vm_stop_all)
    case "$s" in env*) run=($s) ;; *) run=("$S/$s") ;; esac
    if "${run[@]}" "${a[@]}" > "$L/prepare-$q.log" 2>&1; then echo "=== $q: ok"; else echo "=== $q: FAILED (see $L/prepare-$q.log)"; fi
  done
done
