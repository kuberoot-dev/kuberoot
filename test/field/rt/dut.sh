# Sourced: boots a fresh clone of a product's golden disk as the DUT and
# waits for its single-node cluster. Sets RUN (the run directory).
dut_up() { # dut_up <product>
  local p=$1
  RUN=$RT_ROOT/run/dut
  vm_stop "$RUN" 2>/dev/null || true
  # The run directory is reused; clone writes the new disk over the old.
  clone "$RT_GOLDEN/$p" "$RUN"
  cp "$RT_GOLDEN/$p/kubeconfig" "$RUN/kubeconfig"
  default_ns "$RUN/kubeconfig"
  echo "$p" > "$RUN/product"
  vm_start dut "$RUN"
  local t0=$SECONDS
  until_ok ${DUT_READY_TIMEOUT:-600} kc get --raw /readyz || { echo "$p: API not ready" >&2; return 1; }
  has_node() { kc get nodes -o name | grep -q .; }
  until_ok 600 has_node
  # The API can answer /readyz and still refuse a list for a while after a
  # boot (aggregated APIs not yet available): retry instead of failing.
  until_ok 600 kc wait --for=condition=Ready nodes --all --timeout=30s || { echo "$p: node not Ready" >&2; return 1; }
  # The golden disk's node object still says Ready from before the
  # shutdown: wait for this boot's kubelet itself, a heartbeat after the
  # boot and its /configz answering.
  DUT_BOOT=$(cat "$RUN/boot-start.txt")
  DUT_NODE=$(kc get nodes -o jsonpath='{.items[0].metadata.name}')
  until_ok "${DUT_KUBELET_TIMEOUT:-420}" fresh || { echo "$p: no kubelet of this boot answers" >&2; return 1; }
  # Pods of the cluster itself settle after the node turns Ready.
  local good=0
  for _ in $(seq 1 60); do
    if kc get pods -A --no-headers 2>/dev/null | awk '{n++; split($3,r,"/")} ($4!="Running" || r[1]!=r[2]) && $4!="Completed"{bad=1} END{exit (bad || n==0)}'; then
      good=$((good + 1)); [ $good -ge 2 ] && break
    else good=0; fi
    sleep 10
  done
  echo $((SECONDS - t0)) > "$RUN/boot-to-ready-seconds"
  kc get ns rt-field >/dev/null 2>&1 || kc create ns rt-field >/dev/null
  # Privileged pods (the inspector) need the namespace's consent where
  # Pod Security admission enforces a default (Talos).
  kc label ns rt-field --overwrite pod-security.kubernetes.io/enforce=privileged >/dev/null
  # A namespace made seconds after the controllers start has no service
  # account yet, and pods in it are refused until it does.
  until_ok 180 kc -n rt-field get serviceaccount default
}
dut_down() { vm_stop "$RUN"; }
# fresh: the node's kubelet of this boot answers (a heartbeat after the boot
# started, and its /configz).
fresh() {
  [ "$(kc get node "$DUT_NODE" -o jsonpath='{.status.conditions[?(@.type=="Ready")].lastHeartbeatTime}')" \> "$DUT_BOOT" ] &&
    kc get --raw "/api/v1/nodes/$DUT_NODE/proxy/configz" >/dev/null
}

# probe_pod <name> <cpus> <command...>: a Guaranteed pod on whole CPUs with
# CAP_SYS_NICE and CAP_IPC_LOCK, the way an RT loop runs (README of rt).
probe_pod() {
  local name=$1 cpus=$2; shift 2
  local args; args=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@")
  kc -n rt-field delete pod "$name" --ignore-not-found --wait=true >/dev/null
  kc -n rt-field apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: $name}
spec:
  restartPolicy: Never
  ${PROBE_HOSTNET:+hostNetwork: true}
  containers:
  - name: probe
    image: ${PROBE_IMAGE:-10.0.2.2:5000/rt-probe:v1}
    imagePullPolicy: IfNotPresent
    command: $args
    securityContext:
      capabilities: {add: [SYS_NICE, IPC_LOCK]}
    resources:
      requests: {cpu: "$cpus", memory: 256Mi}
      limits: {cpu: "$cpus", memory: 256Mi}
YAML
}
pod_wait_done() { # pod_wait_done <name> <seconds>
  local deadline=$((SECONDS + $2)) ph
  while [ $SECONDS -lt $deadline ]; do
    ph=$(kc -n rt-field get pod "$1" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    case "$ph" in Succeeded|Failed) echo "$ph"; return 0 ;; esac
    sleep 5
  done
  echo timeout; return 1
}

# dut_repair <product> <evidence dir>: when a cloned node's cluster does not
# come up, record why (the kubelet's journal) and do what the kubelet asks
# for in that case, by hand over SSH: remove its CPU and memory manager
# state files and restart it. kuberoot and Talos have no shell, so nothing
# is done there. Returns 0 when the node came up after the repair.
dut_repair() {
  local p=$1 out=$2 unit=kubelet
  case "$p" in
    kuberoot*) return 1 ;;
    talos|talos-doc)
      # No shell and no API to remove a kubelet file: read what the node
      # API (apid) can, the kernel's settings and the kubelet's own failure.
      local t="talosctl --talosconfig $RT_GOLDEN/$p/config/talosconfig -e 127.0.0.1:15000 -n 10.79.0.11" k f
      $t service kubelet > "$out/kubelet-failure.txt" 2>&1 || true
      for k in osrelease:/proc/sys/kernel/osrelease version:/proc/sys/kernel/version cmdline:/proc/cmdline \
               nohz_full:/sys/devices/system/cpu/nohz_full isolated:/sys/devices/system/cpu/isolated \
               clocksource:/sys/devices/system/clocksource/clocksource0/current_clocksource \
               sched_rt_runtime_us:/proc/sys/kernel/sched_rt_runtime_us timer_migration:/proc/sys/kernel/timer_migration \
               watchdog:/proc/sys/kernel/watchdog; do
        f=${k#*:}
        printf '%s\t%s\n' "${k%%:*}" "$($t read "$f" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//' || true)"
      done > "$out/settings.tsv"
      [ -s "$out/settings.tsv" ] && sed -i 's/\t$/\tunreadable/' "$out/settings.tsv"
      return 1 ;;
    debian|debian-doc) unit=k3s ;;
    ubuntu|ubuntu-doc) unit=snap.k8s.kubelet ;;
  esac
  gssh dut "sudo journalctl -u $unit -b --no-pager | grep -E 'Failed|failed|error' | tail -20" > "$out/kubelet-failure.txt" 2>&1 || true
  gssh dut "sudo ls -l /var/lib/kubelet/; sudo cat /var/lib/kubelet/memory_manager_state; echo; grep MemTotal /proc/meminfo" > "$out/kubelet-state-before-repair.txt" 2>&1 || true
  gssh dut "for f in memory_manager_state cpu_manager_state; do [ ! -e /var/lib/kubelet/\$f ] || sudo mv /var/lib/kubelet/\$f /var/lib/kubelet/\$f.cleared-\$(date +%s); done; sudo systemctl restart $unit" || return 1
  echo "moved /var/lib/kubelet/{memory,cpu}_manager_state aside and restarted $unit over SSH" > "$out/manual-repair.txt"
  local t0=$SECONDS
  until_ok 600 kc get --raw /readyz || return 1
  # dut_up may have given up before it learned the node's name.
  DUT_BOOT=$(cat "$RUN/boot-start.txt")
  DUT_NODE=$(kc get nodes -o jsonpath='{.items[0].metadata.name}')
  until_ok 600 fresh || return 1
  echo $((SECONDS - t0)) > "$out/repair-to-ready-seconds"
}
