#!/usr/bin/env bash
# Builds the rt distribution's tools as static binaries: cyclictest, the
# latency measurement of rt-tests, for the node's latency tests, and
# ptp4l, phc2sys and pmc of linuxptp, for its PTP clocks. Runs in the
# builder.
# Usage: scripts/build-rt-tests.sh <arch: amd64|arm64>
set -euo pipefail

ARCH=${1:?arch required}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-/work}
OUT=${KUBEROOT_OUT:-$ROOT/out}/$ARCH
. "$ROOT/build/components.env"
bin="$OUT/cyclictest-$RT_TESTS_VERSION"
ptp="$OUT/linuxptp-$LINUXPTP_VERSION"
[ -f "$bin" ] && [ -x "$ptp/pmc" ] && { echo "cyclictest $RT_TESTS_VERSION: $bin, linuxptp $LINUXPTP_VERSION: $ptp (built before)"; exit 0; }

case "$ARCH" in
  amd64) cc=gcc; pkgs=(gcc make libnuma-dev) ;;
  arm64) cc=aarch64-linux-gnu-gcc; pkgs=(gcc-aarch64-linux-gnu make libnuma-dev:arm64) ;;
  *) echo "unknown arch $ARCH" >&2; exit 1 ;;
esac
[ "$ARCH" = amd64 ] || dpkg --print-foreign-architectures | grep -qx "$ARCH" || dpkg --add-architecture "$ARCH"
missing=()
for p in "${pkgs[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
[ ${#missing[@]} -eq 0 ] || { apt-get -qq update && apt-get -qq install -y "${missing[@]}" >/dev/null; }

src="$WORK/src/rt-tests-$RT_TESTS_VERSION"
[ -d "$src" ] || curl -fsSL "https://mirrors.edge.kernel.org/pub/linux/utils/rt-tests/rt-tests-$RT_TESTS_VERSION.tar.xz" | tar -xJ -C "$WORK/src"
# Linked whole: the root filesystem carries no libnuma. The objects of a
# build for another architecture go first.
make -s -C "$src" clean >/dev/null
make -s -C "$src" CC="$cc" LDFLAGS=-static cyclictest
install -D -m 0755 "$src/cyclictest" "$bin"
echo "cyclictest $RT_TESTS_VERSION: $bin"

src="$WORK/src/linuxptp-$LINUXPTP_VERSION"
if [ ! -d "$src" ]; then
  tgz="$WORK/src/linuxptp-$LINUXPTP_VERSION.tgz"
  curl -fsSL -o "$tgz" "https://downloads.nwtime.org/linuxptp/linuxptp-$LINUXPTP_VERSION.tgz"
  echo "$LINUXPTP_SHA256  $tgz" | sha256sum -c - >/dev/null
  tar -xzf "$tgz" -C "$WORK/src" && rm -f "$tgz"
fi
# linuxptp probes the C library's headers for what it may use (incdefs.sh),
# with the compiler it is given.
make -s -C "$src" clean >/dev/null
make -s -C "$src" CC="$cc" CROSS_COMPILE="${cc%gcc}" EXTRA_LDFLAGS=-static ptp4l phc2sys pmc
for b in ptp4l phc2sys pmc; do install -D -m 0755 "$src/$b" "$ptp/$b"; done
echo "linuxptp $LINUXPTP_VERSION: $ptp"
