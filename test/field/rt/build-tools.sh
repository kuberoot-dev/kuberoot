#!/bin/bash
# Static load tools for the probe image (v2): stress-ng, hackbench, fio and
# iperf3, built from their release sources in the pod, so the measurement
# image runs on every product without a distribution inside it.
set -euo pipefail
F=/work/field-rt
S=/work/src/tools
mkdir -p "$S" "$F/bin"
export MAKEFLAGS=-j4
get() { [ -d "$S/$2" ] || curl -fsSL "$1" | tar -xz -C "$S"; }
# stress-ng
get https://github.com/ColinIanKing/stress-ng/archive/refs/tags/V0.19.02.tar.gz stress-ng-0.19.02
[ -x "$F/bin/stress-ng" ] || { make -s -C "$S/stress-ng-0.19.02" STATIC=1 >/dev/null 2>&1; install -m 0755 "$S/stress-ng-0.19.02/stress-ng" "$F/bin/stress-ng"; }
# hackbench (rt-tests, as cyclictest)
[ -x "$F/bin/hackbench" ] || { make -s -C /work/src/rt-tests-2.11 LDFLAGS=-static hackbench >/dev/null; install -m 0755 /work/src/rt-tests-2.11/hackbench "$F/bin/hackbench"; }
# fio
get https://github.com/axboe/fio/archive/refs/tags/fio-3.39.tar.gz fio-fio-3.39
[ -x "$F/bin/fio" ] || { (cd "$S/fio-fio-3.39" && ./configure --build-static --disable-native >/dev/null && make -s >/dev/null 2>&1); install -m 0755 "$S/fio-fio-3.39/fio" "$F/bin/fio"; }
# iperf3
get https://github.com/esnet/iperf/archive/refs/tags/3.18.tar.gz iperf-3.18
[ -x "$F/bin/iperf3" ] || { (cd "$S/iperf-3.18" && ./configure --enable-static-bin --without-openssl >/dev/null && make -s >/dev/null 2>&1); install -m 0755 "$S/iperf-3.18/src/iperf3" "$F/bin/iperf3"; }
# linuxptp (ptp4l), for products that run it in a pod (Talos)
get https://github.com/richardcochran/linuxptp/archive/refs/tags/v4.4.tar.gz linuxptp-4.4
[ -x "$F/bin/ptp4l" ] || { make -s -C "$S/linuxptp-4.4" EXTRA_LDFLAGS=-static ptp4l >/dev/null 2>&1; install -m 0755 "$S/linuxptp-4.4/ptp4l" "$F/bin/ptp4l"; }
for b in stress-ng hackbench fio iperf3 ptp4l; do file "$F/bin/$b" | grep -q 'statically linked' || { echo "$b is not static" >&2; exit 1; }; done
ls -la "$F/bin"
