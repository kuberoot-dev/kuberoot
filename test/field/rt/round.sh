#!/bin/bash
# One interleaved round: runs a test script on every product in a random
# order (the order is recorded with each result).
# Usage: round.sh <test script> <round> [product...]
set -uo pipefail
S=$(cd "$(dirname "$0")" && pwd)
t=${1:?test script}; r=${2:?round}; shift 2
products=("${@:-kuberoot ubuntu debian centos talos}")
read -r -a products <<< "${products[*]}"
mapfile -t order < <(printf '%s\n' "${products[@]}" | shuf)
echo "=== round $r order: ${order[*]}"
i=0
for p in "${order[@]}"; do
  i=$((i + 1))
  echo "=== $(date -u +%FT%TZ) round $r, $i/${#order[@]}: $p"
  "$S/$t" "$p" "$r" "$i" || echo "=== $p: $t failed"
done
