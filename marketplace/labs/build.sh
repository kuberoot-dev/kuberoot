#!/usr/bin/env bash
# Builds the browser labs and the handbook into one directory of static files.
#
#   marketplace/labs/build.sh test     # the engine's own tests, natively
#   marketplace/labs/build.sh engine   # the WASM module
#   marketplace/labs/build.sh site     # pages, handbook and the module into OUT
#   marketplace/labs/build.sh all      # everything
#
# The module is kuberoot's own code and kubepkg's resolver. Of four packages
# that also hold servers and clients, only the files the labs run are built
# (go build -overlay): of pkg/fleet the rollout, of pkg/devices the decoding
# and the routes, of pkg/router the checks and the ruleset, of pkg/provision
# the plan. These files are
# not changed; _slim/ adds what else they need.
#
# Environment:
#   OUT    where the site goes      (default: _output/site)
#   WASM   where the module goes    (default: _output/wasm)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
labs="${root}/marketplace/labs"
OUT="${OUT:-${root}/_output/site}"
WASM="${WASM:-${root}/_output/wasm}"

overlay="$(mktemp)"
trap 'rm -f "${overlay}"' EXIT
python3 - "${root}" > "${overlay}" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
kept = {"fleet": ("rollout.go", "update.go"), "devices": ("decode.go", "route.go"), "router": ("config.go", "nft.go"), "provision": ("plan.go",)}
replace = {}
for package, files in kept.items():
    for f in (root / "pkg" / package).glob("*.go"):
        if f.name not in files:
            replace[str(f)] = ""  # as if the file did not exist
    slim = root / "marketplace/labs/_slim" / f"{package}.go"
    if slim.exists():
        replace[str(root / "pkg" / package / "zz_labs.go")] = str(slim)
json.dump({"Replace": replace}, sys.stdout)
PY

test_engine() {
  (cd "${labs}/engine" && go vet -overlay "${overlay}" . && go test -overlay "${overlay}" .)
}

engine() {
  mkdir -p "${WASM}"
  (cd "${labs}/engine" && GOOS=js GOARCH=wasm go build -overlay "${overlay}" -trimpath -ldflags "-s -w" -o "${WASM}/kuberoot.wasm" .)
  cp "$(cd "${labs}/engine" && go env GOROOT)/lib/wasm/wasm_exec.js" "${WASM}/wasm_exec.js"
  ls -l "${WASM}"
}

site() {
  [ -f "${WASM}/kuberoot.wasm" ] || { echo "no module in ${WASM}; run $0 engine first" >&2; exit 1; }
  (cd "${root}/marketplace/site" && go run . -root "${root}" -out "${OUT}")
  mkdir -p "${OUT}/lab"
  cp -R "${labs}/web/." "${OUT}/lab/"
  cp "${WASM}/kuberoot.wasm" "${WASM}/wasm_exec.js" "${OUT}/lab/"
}

case "${1:-all}" in
  test) test_engine ;;
  engine) engine ;;
  site) site ;;
  all) test_engine; engine; site ;;
  *) echo "usage: $0 [test|engine|site|all]" >&2; exit 2 ;;
esac
