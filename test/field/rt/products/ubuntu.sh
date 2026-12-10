# Ubuntu 26.04 + ubuntu-realtime + Canonical Kubernetes (the k8s snap), with
# kuberoot rt's kernel arguments (no isolcpus=, as kuberoot), kubelet
# settings and sysctls. Canonical Kubernetes' network (Cilium) and DNS are
# on, its ingress, gateway, load balancer and local storage off.
. /tmp/common.sh
# Canonical Kubernetes has no stable 1.37 channel yet (1.37 is in
# candidate): the newest stable track is what a user installs.
K8S_CHANNEL=${K8S_CHANNEL:-1.35-classic/stable}
case "$1" in
install)
  apt-get update -qq
  apt-get install -y -qq ubuntu-realtime >/dev/null
  echo "GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT $RT_KARGS\"" > /etc/default/grub.d/99-field-rt.cfg
  update-grub
  rt_sysctls; quiet_timers
  snap refresh --hold || true ;;
after-reboot)
  require_preempt_rt
  echo 'linux-base linux-base/removing-running-kernel boolean false' | debconf-set-selections
  apt-get purge -y -qq $(dpkg-query -W -f '${Package}\n' 'linux-image-*generic*' 'linux-image-virtual*' 'linux-image-*kvm*' 2>/dev/null) >/dev/null || true
  update-grub; apt-get clean
  snap info k8s | sed -n '/^channels:/,$p' | head -30
  snap install k8s --classic --channel="$K8S_CHANNEL"
  { cat <<'YAML'
cluster-config:
  network: {enabled: true}
  dns: {enabled: true}
  ingress: {enabled: false}
  gateway: {enabled: false}
  load-balancer: {enabled: false}
  local-storage: {enabled: false}
  metrics-server: {enabled: false}
extra-sans: [127.0.0.1]
extra-node-kubelet-args:
YAML
    # The kubelet takes one CPU manager option per --cpu-manager-policy-options
    # flag (the value is not split at commas), and the args map holds a flag
    # once: the options go in a configuration drop-in instead.
    for f in "${KUBELET_RT_FLAGS[@]}"; do
      case "$f" in cpu-manager-policy-options=*) continue ;; esac
      echo "  --${f%%=*}: \"${f#*=}\"" | sed 's/\\//g'
    done
    echo '  --config-dir: "/var/snap/k8s/common/etc/kubelet.conf.d"'
  } > /root/bootstrap.yaml
  mkdir -p /var/snap/k8s/common/etc/kubelet.conf.d
  [ "${LANE:-eq}" = doc ] || printf 'apiVersion: kubelet.config.k8s.io/v1beta1\nkind: KubeletConfiguration\ncpuManagerPolicyOptions:\n  full-pcpus-only: "true"\n  strict-cpu-reservation: "true"\n' \
    > /var/snap/k8s/common/etc/kubelet.conf.d/90-rt.conf
  cat /root/bootstrap.yaml
  k8s bootstrap --file /root/bootstrap.yaml
  k8s status --wait-ready --timeout 10m
  # The snap's containerd reads registry hosts from its config_path.
  ls -d /etc/containerd /var/snap/k8s/common/etc/containerd 2>/dev/null || true
  hosts=$(cat /etc/containerd/config.toml /etc/containerd/conf.d/*.toml /var/snap/k8s/common/etc/containerd/config.toml 2>/dev/null |
    sed -n "s/^ *config_path *= *[\"']\(.*\)[\"']/\1/p" | head -1 || true)
  hosts=${hosts:-/etc/containerd/hosts.d}
  echo "containerd registry hosts: ${hosts:-none}"
  mkdir -p "$hosts/10.0.2.2:5000"
  printf 'server = "http://10.0.2.2:5000"\n[host."http://10.0.2.2:5000"]\n  capabilities = ["pull", "resolve"]\n' > "$hosts/10.0.2.2:5000/hosts.toml"
  wait_ready k8s kubectl
  prepull k8s kubectl
  k8s config > /root/admin.kubeconfig
  kubeconfig_out /root/admin.kubeconfig
  product_json ubuntu "k8s snap $(snap list k8s | awk 'NR==2{print $2" rev "$3" "$4}')" "$(k8s kubectl version -o json | python3 -c 'import json,sys;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')" ;;
esac
