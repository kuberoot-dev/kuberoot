#!/bin/bash
# Bring an oversized terminal GIF under the 8 MiB publication limit.
# Dense scrolling output (apt, journals) defeats GIF inter-frame compression.
# Re-renders from the sibling <stem>.retimed.cast: same events and timing;
# only frame rate, palette and font size step down. Records what was applied.
set -euo pipefail
gif=${1:?gif}; stem=${gif%.gif}; cast=$stem.retimed.cast; limit=8388608
test "$(stat -c %s "$gif")" -ge $limit || exit 0
test -f "$cast" || { echo "fit-gif: no $cast" >&2; exit 1; }
command -v gifsicle >/dev/null || apt-get install -y -q gifsicle >/dev/null
duration=$(python3 -c 'import json,sys;l=open(sys.argv[1]).read().splitlines();print(json.loads(l[-1])[0] if len(l)>1 else 0)' "$cast")
hold=$(python3 -c 'import sys;print(max(5,15.1-float(sys.argv[1])))' "$duration")
for fs in 16 14 12; do
 /work/bin/agg -q --font-size $fs --theme monokai --fps-cap 4 --last-frame-duration "$hold" "$cast" /work/tmp/gif-ladder.gif
 gifsicle -O3 --lossy=80 --colors 64 /work/tmp/gif-ladder.gif -o "$gif"
 printf '{"font_size": %s, "fps_cap": 4, "gifsicle": "-O3 --lossy=80 --colors 64", "bytes": %s}\n' "$fs" "$(stat -c %s "$gif")" > "$stem.gif-reduction.json"
 test "$(stat -c %s "$gif")" -ge $limit || exit 0
done
echo "fit-gif: still over limit: $gif" >&2; exit 1
