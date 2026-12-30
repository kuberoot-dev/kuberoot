#!/usr/bin/env bash
# Fails when INSTALL.md downloads other releases of kuberoot, kubepkg, KubeVirt
# or Cozystack than the ones it should: the newest of our own, and of the
# others one that exists. The catalog's own version is compared by check.py,
# which needs no network.
set -euo pipefail

guide="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/INSTALL.md"
failed=""

newest() { gh api "repos/$1/releases/latest" --jq .tag_name; }
expect() { # what found newest
  if [ "$2" = "$3" ]; then
    echo "$1 $2"
  else
    echo "INSTALL.md installs $1 ${2:-(none)}, the newest release is $3" >&2
    failed=yes
  fi
}

expect kuberoot "$(sed -n 's/^VERSION=//p' "${guide}" | sort -u)" "$(newest kuberoot-dev/kuberoot)"
expect kubepkg "$(grep -o 'kubepkg/releases/download/v[0-9.]*' "${guide}" | sed 's#.*/##' | sort -u)" "$(newest kuberoot-dev/kubepkg)"
for project in cozystack/cozystack kubevirt/kubevirt; do
  grep -o "${project}/releases/download/v[0-9.]*" "${guide}" | sed 's#.*/##' | sort -u | while read -r version; do
    gh api "repos/${project}/releases/tags/${version}" --jq '"\(.name) exists"' </dev/null
  done
done
[ -z "${failed}" ]
