#!/bin/bash
# One interleaved round of rt-bench.sh: the round's noise floor first
# (floor.sh, 300 s), then every lane in a random order.
# Usage: round-bench.sh <round> <lane...>
set -uo pipefail
S=$(cd "$(dirname "$0")" && pwd)
r=${1:?round}; shift
mapfile -t order < <(printf '%s\n' "$@" | shuf)
echo "=== round $r order: ${order[*]}"
"$S/floor.sh" 300 "$r" > "/work/field-rt/logs/floor-r$r.log" 2>&1 || true
i=0
for p in "${order[@]}"; do
  i=$((i + 1))
  echo "=== $(date -u +%FT%TZ) round $r, $i/${#order[@]}: $p"
  "$S/rt-bench.sh" "$p" "$r" "$i" > "/work/field-rt/logs/bench-$p-r$r.log" 2>&1 || echo "=== $p: rt-bench.sh failed"
done
