#!/usr/bin/env bash
# Drives the builder pod in the workshop cluster (hack/hetzner/builder.yaml):
# ships the sources and runs builds there, so nothing heavy runs locally.
#
#   hack/hetzner.sh sync                 copy the working tree to the builder
#   hack/hetzner.sh build <arch> [...]   sync, then kernel (if missing),
#                                        binaries, rootfs, initramfs
#   hack/hetzner.sh kernel <arch>        rebuild the kernel
#   hack/hetzner.sh media <arch> [args]  boot media from the last build, with
#                                        kernel arguments; served as <arch>/media.img
#   hack/hetzner.sh assets <version>     release assets of the last edge builds (built with
#                                        KUBEROOT_VERSION=<version>), copied to out/release-<version>
#   hack/hetzner.sh repo <recipe-dir>... build kubepkg recipes into the builder's
#                                        registry and a signed test index at repo/index.yaml
#   hack/hetzner.sh builder              the builder pod itself (hetzner/builder.yaml)
#   hack/hetzner.sh node <name> <arch>   a VM booting the current media (hetzner/node.yaml)
#   hack/hetzner.sh console <name>       serial console of a node
#   hack/hetzner.sh kp <cluster> args    kubepkg CLI in the builder against a cluster whose
#                                        kubeconfig is /work/kube/<cluster>.conf
#   hack/hetzner.sh kc <cluster> args    kubectl in the builder against /work/kube/<cluster>.conf
#   hack/hetzner.sh test                 sync, then go test ./... in the builder
#   hack/hetzner.sh alpine-sh <cmd>    a command in the rootfs builder
#   hack/hetzner.sh sh [cmd...]          a shell (or a command) in the builder
#
# KUBEROOT_NS names the tenant everything lives in (default tenant-kuberoot),
# so a second stand can run beside the first, or beside one left in a bad state.
# KUBEROOT_SRC is where the builder keeps the sources (default
# /work/src/kuberoot), so two checkouts can build there without overwriting
# each other's.
#
# <arch> is amd64, arm64 or riscv64; riscv64 is cross-built (kernel with
# gcc-riscv64-linux-gnu, Kubernetes from source by build-kubernetes.sh).

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
export KUBECONFIG=${KUBECONFIG_WORKSHOP:-$HOME/workshop.txt}
CTX=${KUBE_CONTEXT:-admin@workshop}
# The tenant the builder and the stand nodes live in. Overridable so a second
# stand can run beside the first, or beside a tenant left in a bad state.
NS=${KUBEROOT_NS:-tenant-kuberoot}
k() { local command=$1; shift; kubectl "$command" --context "$CTX" -n "$NS" "$@"; }
tools() { k exec -i builder -c tools -- "$@"; }
alpine() { k exec -i builder -c alpine -- "$@"; }

prepare() {
  tools sh -c 'command -v flex >/dev/null || { apt-get -qq update && apt-get -qq install -y flex bison bc libelf-dev libssl-dev cpio xz-utils zstd >/dev/null; }'
}

# The pinned builder is bookworm; its default linker predates the riscv64
# libc relocations used by static SQLite. LLVM's signed bookworm repository
# provides a current linker without replacing the builder's libc.
prepare_slim() {
  tools sh -ec '
    command -v ld.lld-20 >/dev/null && exit 0
    curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/kuberoot-llvm.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/kuberoot-llvm.gpg] https://apt.llvm.org/bookworm/ llvm-toolchain-bookworm-20 main" >/etc/apt/sources.list.d/kuberoot-llvm.list
    apt-get -qq update
    apt-get -qq install -y lld-20 >/dev/null
  '
}

sync() {
  # Sources only: git-tracked and new files, no build output.
  (cd "$ROOT" && git ls-files -co --exclude-standard -z | grep -zv -e '^SESSION_LOG.md$' -e '^kinit$' |
    COPYFILE_DISABLE=1 tar --null -T - -czf -) |
    tools sh -c "rm -rf $SRC.new && mkdir -p $SRC.new && tar -xzf - -C $SRC.new && rm -rf $SRC && mv $SRC.new $SRC"
}

SRC=${KUBEROOT_SRC:-/work/src/kuberoot}
ENV="KUBEROOT_OUT=/work/out WORK=/work"
case "${1:-}" in
  sync) sync ;;
  kernel)
    prepare; sync
    tools sh -c "$ENV $SRC/scripts/build-kernel.sh $2 && $ENV $SRC/scripts/build-drbd.sh $2" ;;
  build)
    arch=${2:?arch required}
    prepare; sync
    # The kernel is built again when the last one was another distribution's.
    distro=${KUBEROOT_DISTRO:-edge}
    [ "$distro" != slim ] || prepare_slim
    flavour=base; [ -f "$ROOT/distros/$distro/kernel.config" ] && flavour=$distro
    tools sh -c "[ -f /work/out/$arch/vmlinuz.efi ] && [ \"\$(cat /work/out/$arch/kernel.flavour 2>/dev/null || echo base)\" = $flavour ] && grep -qx CONFIG_ZRAM=y /work/out/$arch/kernel.config || { $ENV KUBEROOT_DISTRO=$distro $SRC/scripts/build-kernel.sh $arch && $ENV KUBEROOT_DISTRO=$distro $SRC/scripts/build-drbd.sh $arch; }"
    tools sh -c "cd $SRC && $ENV KUBEROOT_DISTRO=$distro KUBEROOT_STORE_LAB=${KUBEROOT_STORE_LAB:-} scripts/build-binaries.sh $arch"
    case "$distro" in
      ai) tools sh -c "$ENV $SRC/scripts/build-llama.sh $arch && $ENV $SRC/scripts/build-nvidia.sh $arch && $ENV $SRC/scripts/build-llama-cuda.sh $arch" ;;
      rt) tools sh -c "$ENV $SRC/scripts/build-rt-tests.sh $arch" ;;
    esac
    alpine sh -c "$ENV KUBEROOT_VERSION=${KUBEROOT_VERSION:-} KUBEROOT_DISTRO=${KUBEROOT_DISTRO:-edge} KUBEROOT_STORE_LAB=${KUBEROOT_STORE_LAB:-} sh $SRC/scripts/build-rootfs.sh $arch"
    tools sh -c "$ENV $SRC/scripts/build-initramfs.sh $arch" ;;
  bundle)
    tools sh -c "cd $SRC && $ENV scripts/build-bundle.sh ${2:?arch required}" ;;
  media)
    arch=${2:?arch required}; shift 2
    sync
    # arm64 media carry the Pi 4 firmware, which is fetched rather than built.
    # Idempotent: it keeps what it already has, so this costs nothing on a
    # builder that has run before.
    if [ "$arch" = arm64 ]; then
      tools sh -c "cd $SRC && KUBEROOT_OUT=/work/out scripts/fetch-rpi-firmware.sh arm64"
    fi
    tools sh -c "cd $SRC && go run ./cmd/mkimage -arch $arch -artifacts /work/out/$arch -trust /work/trust -out /work/out/$arch/media.img.new -args '$*' && mv /work/out/$arch/media.img.new /work/out/$arch/media.img && ls -lh /work/out/$arch/media.img" ;;
  assets)
    # What the release workflow publishes, from the builder's builds instead
    # of GitHub's runners; gh release upload takes it from out/release-<v>.
    v=${2:?version required}
    sync
    tools sh -c "cd $SRC && hack/release/lab-assets.sh $v /work/out /work/out/release-$v >&2 && tar -C /work/out/release-$v -cf - ." |
      { mkdir -p "$ROOT/out/release-$v" && tar -xf - -C "$ROOT/out/release-$v"; }
    echo "assets: $ROOT/out/release-$v" ;;
  repo)
    shift
    # The recipes travel like the sources; the registry and index are reached
    # by the builder Service's address, which nodes can use without DNS.
    ip=$(k get svc builder -o jsonpath='{.spec.clusterIP}')
    tools sh -c 'rm -rf /work/recipes && mkdir -p /work/recipes'
    for d in "$@"; do
      tar -C "$(dirname "$d")" -czf - "$(basename "$d")" | tools tar -xzf - -C /work/recipes
    done
    tools sh -c "set -e
      [ -x /work/bin/kubepkg ] || GOBIN=/work/bin go install github.com/kuberoot-dev/kubepkg/cmd/kubepkg@v1.3.0
      [ -f /work/keys/repo.key ] || /work/bin/kubepkg repo keygen /work/keys/repo >/dev/null
      rm -rf /work/dist && mkdir -p /work/dist /work/out/repo
      for r in /work/recipes/*; do /work/bin/kubepkg build \$r --registry oci://$ip:5000/kubepkg-packages -o /work/dist --plain-http | tail -1; done
      KUBEPKG_SIGNING_KEY=\$(cat /work/keys/repo.key) /work/bin/kubepkg repo index /work/dist --sign-key-env KUBEPKG_SIGNING_KEY -o /work/out/repo/index.yaml --plain-http | tail -1
      cp /work/keys/repo.pub /work/out/repo/index.pub
      echo index: http://$ip:8080/repo/index.yaml" ;;
  builder)
    sed "s/tenant-kuberoot/$NS/g" "$ROOT/hack/hetzner/builder.yaml" | kubectl --context "$CTX" apply -f - ;;
  node)
    # The templates name the default tenant in their own metadata and in the
    # builder's Service address, so the namespace is substituted here too --
    # otherwise KUBEROOT_NS moves the kubectl calls and leaves the objects
    # pointing at a tenant that may not exist.
    sed "s/NODE/${2:?name required}/g; s/ARCH/${3:?arch required}/g; s/tenant-kuberoot/$NS/g" "$ROOT/hack/hetzner/node.yaml" | kubectl --context "$CTX" apply -f - ;;
  console)
    virtctl --context "$CTX" -n "$NS" console "vm-instance-${2:?name required}" ;;
  kp)
    c=${2:?cluster required}; shift 2
    tools sh -c "KUBECONFIG=/work/kube/$c.conf /work/bin/kubepkg $*" ;;
  kc)
    c=${2:?cluster required}; shift 2
    tools sh -c "KUBECONFIG=/work/kube/$c.conf /work/bin/kubectl $*" ;;
  test)
    sync
    tools sh -c "cd $SRC && go test ./... 2>&1 | grep -v 'no test files'" ;;
  alpine-sh)
    shift
    alpine sh -c "$*" ;;
  sh)
    shift
    if [ $# -eq 0 ]; then k exec -it builder -c tools -- bash; else tools sh -c "$*"; fi ;;
  # Print the header block, whatever length it has grown to, rather than a
  # line range that silently stops listing commands added after it.
  *) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "$0"; exit 1 ;;
esac
