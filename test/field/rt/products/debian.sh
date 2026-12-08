# Debian 13 + linux-image-rt-amd64 + k3s, with kuberoot rt's kernel
# arguments, kubelet settings and sysctls. k3s's traefik and servicelb are
# off (kuberoot runs neither); its flannel, CoreDNS, metrics-server and
# local-path provisioner stay as k3s ships them.
. /tmp/common.sh
K3S_VERSION=${K3S_VERSION:-v1.37.2+k3s1}
K3S_SHA256=${K3S_SHA256:-265b3ee6a3198ef14033c63ef46cbb32370d83795199fb6d1b01f21575eddbda}
case "$1" in
install)
  apt-get update -qq
  apt-get install -y -qq linux-image-rt-amd64 curl python3 >/dev/null
  echo "GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT $RT_KARGS\"" > /etc/default/grub.d/99-field-rt.cfg
  update-grub
  rt_sysctls; quiet_timers ;;
after-reboot)
  require_preempt_rt
  echo 'linux-base linux-base/removing-running-kernel boolean false' | debconf-set-selections
  apt-get purge -y -qq $(dpkg-query -W -f '${Package}\n' 'linux-image-*cloud*' 2>/dev/null) >/dev/null || true
  update-grub; apt-get clean
  mkdir -p /etc/rancher/k3s
  printf 'disable: [traefik, servicelb]\ntls-san: [127.0.0.1]\n' > /etc/rancher/k3s/config.yaml
  # The kubelet settings as a configuration drop-in, which k3s's kubelet
  # reads: kubelet-arg values are split at commas, and the CPU manager
  # options are a comma-separated list.
  mkdir -p /var/lib/rancher/k3s/agent/etc/kubelet.conf.d
  { printf 'apiVersion: kubelet.config.k8s.io/v1beta1\nkind: KubeletConfiguration\n'; kubelet_rt_yaml; } \
    > /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/90-rt.conf
  printf 'mirrors:\n  "10.0.2.2:5000":\n    endpoint: ["http://10.0.2.2:5000"]\n' > /etc/rancher/k3s/registries.yaml
  curl -fsSL --retry 5 -o /usr/local/bin/k3s "https://github.com/k3s-io/k3s/releases/download/$K3S_VERSION/k3s"
  echo "$K3S_SHA256  /usr/local/bin/k3s" | sha256sum -c
  chmod +x /usr/local/bin/k3s
  curl -fsSL --retry 5 -o /root/install-k3s.sh "https://raw.githubusercontent.com/k3s-io/k3s/$K3S_VERSION/install.sh"
  INSTALL_K3S_SKIP_DOWNLOAD=true sh /root/install-k3s.sh
  cat /etc/rancher/k3s/config.yaml /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/90-rt.conf
  wait_ready k3s kubectl
  prepull k3s kubectl
  kubeconfig_out /etc/rancher/k3s/k3s.yaml
  product_json debian k3s "$(k3s --version | head -1)" ;;
esac
