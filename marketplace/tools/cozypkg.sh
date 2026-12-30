#!/usr/bin/env bash
# Puts cozypkg, Cozystack's package tool, into a directory:
#
#   cozypkg.sh <directory>
set -euo pipefail

VERSION="${COZYPKG_VERSION:-v1.8.1}"
os="$(uname -s | tr '[:upper:]' '[:lower:]')"
arch="$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
mkdir -p "${1:?say where cozypkg goes}"
out="$(cd "$1" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

cd "${tmp}"
for file in "cozypkg-${os}-${arch}.tar.gz" cozypkg-checksums.txt; do
  curl -fsSLO "https://github.com/cozystack/cozystack/releases/download/${VERSION}/${file}"
done
grep " .*cozypkg-${os}-${arch}.tar.gz\$" cozypkg-checksums.txt | shasum -a 256 --check --quiet
tar -xzf "cozypkg-${os}-${arch}.tar.gz" -C "${out}" cozypkg
"${out}/cozypkg" --version
