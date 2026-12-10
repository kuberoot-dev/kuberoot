#!/bin/bash
# P4's sampled-values plant and relay (p4/sv61850.c) on libiec61850 1.6.0,
# built with layer-2 GOOSE and SV on (its make config ships them off), as
# one static binary for the probe image and the plant.
set -euo pipefail
S=/work/src/tools; L=$S/libiec61850-1.6.0
mkdir -p "$S"
[ -d "$L" ] || curl -fsSL https://github.com/mz-automation/libiec61850/archive/refs/tags/v1.6.0.tar.gz | tar -xz -C "$S"
sed -i 's/^#define CONFIG_IEC61850_L2_GOOSE 0$/#define CONFIG_IEC61850_L2_GOOSE 1/; s/^#define CONFIG_IEC61850_L2_SMV 0$/#define CONFIG_IEC61850_L2_SMV 1/' "$L/config/stack_config.h"
[ -f "$L/build/libiec61850.a" ] && nm "$L/build/libiec61850.a" | grep -q ' T SVPublisher_create$' || { make -s -C "$L" clean >/dev/null; make -s -C "$L" lib >/dev/null; }
inc=$(find "$L/src" "$L/hal/inc" "$L/config" -name '*.h' -printf '-I%h\n' | sort -u)
gcc -O2 -Wall -static $inc -o /work/field-rt/bin/sv61850 "$(dirname "$0")/p4/sv61850.c" "$L/build/libiec61850.a" -lpthread -lm 2>&1 | grep -v -E 'ld: warning|getaddrinfo|gethostbyname' || true
test -x /work/field-rt/bin/sv61850
