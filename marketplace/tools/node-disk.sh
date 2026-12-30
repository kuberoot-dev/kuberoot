#!/usr/bin/env bash
# Makes the image a virtual machine boots a distribution from:
#
#   node-disk.sh <artifacts> <arch> <image>
#
# <artifacts> is a build's output (hack/e2e/build-image.sh), with vmlinuz.efi,
# initrd.cpio, rootfs.squashfs, systemd-boot.efi and VERSION. The media holds
# no trust and no settings: a machine gets its own from its settings disk.
set -euo pipefail

artifacts="$(cd "${1:?say where the artifacts are}" && pwd)"
arch="${2:?say which architecture}"
image="${3:?say which image to make}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

context="$(mktemp -d)"
trap 'rm -rf "${context}"' EXIT
(cd "${root}" && go run ./cmd/mkimage -artifacts "${artifacts}" -arch "${arch}" -version "$(cat "${artifacts}/VERSION")" -out "${context}/disk.img")
docker build --quiet --platform "linux/${arch}" -t "${image}" -f "${root}/marketplace/images/disk.Containerfile" "${context}"
