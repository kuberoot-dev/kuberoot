#!/bin/bash
# Builds the measurement image 10.0.2.2:5000/rt-probe:<tag>: static busybox,
# cyclictest (rt-tests, as kuberoot builds it), p1 and rtcheck. Also leaves
# p1 for the plant VM in /work/field-rt/bin.
set -euo pipefail
S=$(cd "$(dirname "$0")" && pwd)
F=/work/field-rt
RT_PIN=0 source "$S/lib.sh"
tag=${1:-v1}
rt=${RT_TESTS_VERSION:-2.11}
mkdir -p "$F/bin" "$F/probe"
command -v busybox >/dev/null || apt-get install -y -qq busybox-static >/dev/null
if ! test -x "$F/bin/cyclictest-$rt"; then
  test -d "/work/src/rt-tests-$rt" || curl -fsSL "https://mirrors.edge.kernel.org/pub/linux/utils/rt-tests/rt-tests-$rt.tar.xz" | tar -xJ -C /work/src
  make -s -C "/work/src/rt-tests-$rt" clean >/dev/null
  make -s -C "/work/src/rt-tests-$rt" LDFLAGS=-static cyclictest
  install -m 0755 "/work/src/rt-tests-$rt/cyclictest" "$F/bin/cyclictest-$rt"
fi
gcc -O2 -Wall -static -o "$F/bin/p1" "$S/p1/p1.c" -lm
gcc -O2 -Wall -static -o "$F/bin/rtcheck" "$S/p1/rtcheck.c"
r=$F/probe/rootfs-$tag
trash "$r" "$F/probe/layout-$tag"
mkdir -p "$r/bin" "$r/usr/bin" "$r/tmp" "$r/proc" "$r/sys" "$r/dev" "$r/etc"
cp "$(command -v busybox)" "$r/bin/busybox"
for a in $(busybox --list); do [ "$a" = busybox ] || ln -s busybox "$r/bin/$a"; done
install -m 0755 "$F/bin/cyclictest-$rt" "$r/usr/bin/cyclictest"
install -m 0755 "$F/bin/p1" "$F/bin/rtcheck" "$r/usr/bin/"
# Load tools (build-tools.sh), from image v2 on.
for b in stress-ng hackbench fio iperf3 ptp4l sv61850 ecat_master; do [ ! -x "$F/bin/$b" ] || install -m 0755 "$F/bin/$b" "$r/usr/bin/"; done
python3 "$S/probe-image.py" "$r" "$F/probe/layout-$tag" /usr/bin/rtcheck > "$F/probe/digest-$tag"
python3 - "$F/probe/catalog.json" "rt-probe:$tag" "$F/probe/layout-$tag" <<'PY'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1]); c=json.loads(p.read_text()) if p.exists() else {}
c[sys.argv[2]]=sys.argv[3]; p.write_text(json.dumps(c,indent=1))
PY
echo "rt-probe:$tag $(cat "$F/probe/digest-$tag")"
