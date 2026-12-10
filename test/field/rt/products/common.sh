# Sourced by the product scripts inside a Linux guest, as root.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
PROBE_IMAGE=${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v1}
H=/home/field
# The kubelet settings of kuberoot rt (distros/rt/profile.yaml), as a
# KubeletConfiguration fragment.
kubelet_rt_yaml() {
  cat <<'YAML'
cpuManagerPolicy: static
cpuManagerPolicyOptions:
  full-pcpus-only: "true"
  strict-cpu-reservation: "true"
reservedSystemCPUs: "0-1"
memoryManagerPolicy: Static
reservedMemory:
- numaNode: 0
  limits:
    memory: 1124Mi
kubeReserved:
  memory: 512Mi
systemReserved:
  memory: 512Mi
evictionHard:
  memory.available: 100Mi
topologyManagerPolicy: single-numa-node
YAML
}
# The same as kubelet flags, for products configured by flags.
KUBELET_RT_FLAGS=(
  cpu-manager-policy=static cpu-manager-policy-options=full-pcpus-only=true,strict-cpu-reservation=true reserved-cpus=0-1
  memory-manager-policy=Static reserved-memory=0:memory=1124Mi kube-reserved=memory=512Mi
  system-reserved=memory=512Mi eviction-hard=memory.available\<100Mi topology-manager-policy=single-numa-node
)
# kuberoot rt's real-time sysctls.
rt_sysctls() {
  cat > /etc/sysctl.d/90-field-rt.conf <<'CONF'
kernel.sched_rt_runtime_us = 950000
kernel.timer_migration = 0
kernel.watchdog = 0
CONF
}
# LANE=doc: the vendor-documented real-time setup instead of kuberoot's
# equalised one. The kubelet gets the static CPU manager with CPUs 0-1
# reserved and the best-effort topology manager, as the vendors' CPU
# pinning guides (Canonical's EPA how-to, Rancher/SUSE's CPU pinning, Red
# Hat's) configure it; the memory manager stays at its default (None) and
# no sysctls are added. Kernel arguments come from prepare-linux.sh.
if [ "${LANE:-eq}" = doc ]; then
  kubelet_rt_yaml() {
    cat <<'YAML'
cpuManagerPolicy: static
reservedSystemCPUs: "0-1"
topologyManagerPolicy: best-effort
YAML
  }
  KUBELET_RT_FLAGS=(cpu-manager-policy=static reserved-cpus=0-1 topology-manager-policy=best-effort)
  rt_sysctls() { :; }
fi
# Background jobs kuberoot does not have: package timers and automatic
# updates would otherwise run during measurements.
quiet_timers() {
  for u in apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service man-db.timer \
           dnf-makecache.timer fstrim.timer e2scrub_all.timer motd-news.timer update-notifier-download.timer; do
    systemctl disable --now "$u" 2>/dev/null || true
  done
}
require_preempt_rt() {
  uname -v | grep -q PREEMPT_RT || { echo "kernel $(uname -r) is not PREEMPT_RT: $(uname -v)" >&2; exit 1; }
}
# prepull <kubectl...>: runs the probe image once, so that the golden disk
# holds it and runs pull nothing.
prepull() {
  "$@" delete pod prepull --ignore-not-found --wait=true >/dev/null
  "$@" run prepull --image="$PROBE_IMAGE" --restart=Never --command -- /usr/bin/rtcheck
  for _ in $(seq 1 60); do
    [ "$("$@" get pod prepull -o jsonpath='{.status.phase}')" = Succeeded ] && break
    sleep 5
  done
  "$@" logs prepull
  "$@" delete pod prepull --wait=true
}
wait_ready() { # wait_ready <kubectl...>
  for _ in $(seq 1 120); do "$@" get nodes -o name 2>/dev/null | grep -q . && break; sleep 5; done
  "$@" wait --for=condition=Ready nodes --all --timeout=600s
  # Settled: some pods exist and every one is Running or Completed, twice
  # in a row 20 s apart (add-ons appear a while after the node is Ready).
  local good=0
  for _ in $(seq 1 90); do
    if "$@" get pods -A --no-headers 2>/dev/null | awk '{n++; split($3,r,"/")} ($4!="Running" || r[1]!=r[2]) && $4!="Completed"{bad=1} END{exit (bad || n==0)}'; then
      good=$((good + 1)); [ $good -ge 2 ] && break
    else good=0; fi
    sleep 20
  done
  "$@" get pods -A
}
kubeconfig_out() { # kubeconfig_out <file>: copy for the stand, server on the forwarded port
  sed -E 's#server: https://[^ ]+#server: https://127.0.0.1:16443#' "$1" > $H/kubeconfig
  chown field $H/kubeconfig
}
product_json() { # product_json <name> <k8s distribution> <k8s version>
  python3 - "$@" > $H/product.json <<'PY'
import json, os, platform, sys
osr = dict(l.rstrip('\n').split('=', 1) for l in open('/etc/os-release') if '=' in l)
print(json.dumps({'product': sys.argv[1] + ('-doc' if os.environ.get('LANE') == 'doc' else ''), 'os': osr.get('PRETTY_NAME', '').strip('"'), 'kernel': platform.release(),
                  'kernel_version': platform.version(), 'kubernetes': sys.argv[2], 'kubernetes_version': sys.argv[3]}))
PY
  chown field $H/product.json
}
