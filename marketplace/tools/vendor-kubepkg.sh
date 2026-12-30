#!/usr/bin/env bash
# Compares the copy of kubepkg's chart in this catalog with the published one.
#
#   vendor-kubepkg.sh            fails when they differ
#   vendor-kubepkg.sh <version>  takes over that version
#
# The chart is copied and not referred to, so that the catalog is one signed
# artifact. The operator's image comes from the chart's appVersion.
set -euo pipefail

copy="$(cd "$(dirname "${BASH_SOURCE[0]}")/../repos/kuberoot/packages/system/kubepkg-operator" && pwd)"
version="${1:-$(sed -n 's/^version: //p' "${copy}/Chart.yaml")}"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
helm pull oci://ghcr.io/kuberoot-dev/charts/kubepkg --version "${version}" --untar --untardir "${tmp}"
if [ $# -eq 1 ]; then
  cp -R "${tmp}/kubepkg/." "${copy}/"
fi
diff -r "${tmp}/kubepkg" "${copy}"
echo "kubepkg ${version}: as published"
