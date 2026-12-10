#!/bin/bash
# Records a scene: the scene script runs real commands against the stand
# (typed with `show`), asciinema records it at 110x30, idle gaps are capped
# at 1.5 s (capture-render.py), agg renders the GIF (font 16, monokai), and
# the plain transcript is kept next to it. Results in /work/field-rt/captures.
# Usage: capture.sh <name> <scene script> [args...]
set -euo pipefail
S=$(cd "$(dirname "$0")" && pwd)
name=${1:?name}; script=${2:?scene}; shift 2
[[ $name =~ ^[A-Za-z0-9_.-]+$ ]] || exit 2
out=/work/field-rt/captures; mkdir -p "$out"
export COLUMNS=110 LINES=30 TERM=xterm-256color PS1='$ '
args=$(printf '%q ' "$@")
asciinema rec --overwrite --cols 110 --rows 30 -q -c "bash '$script' $args; echo \$? > '$out/$name.exit'" "$out/$name.cast"
python3 "$S/capture-render.py" "$out/$name.cast" > "$out/$name.timing.json"
agg --font-size 16 --theme monokai --last-frame-duration 4 "$out/$name.retimed.cast" "$out/$name.gif" > /dev/null
gifsicle -O3 --lossy=40 -b "$out/$name.gif" 2>/dev/null || true
ls -la "$out/$name.gif" "$out/$name.txt"
exit "$(cat "$out/$name.exit")"
