# CentOS Stream 10 + kernel-rt + kubeadm, with kuberoot rt's kernel
# arguments, kubelet settings and sysctls (no tuned profile: the equalised
# configuration). containerd, runc and the CNI plugins are the versions
# kuberoot ships; the pod network is a bridge CNI configuration, as on
# kuberoot's single node.
. /tmp/common.sh
export PATH=/usr/local/sbin:/usr/local/bin:$PATH
K8S_MINOR=${K8S_MINOR:-v1.37}
CONTAINERD_VERSION=${CONTAINERD_VERSION:-2.4.2}
RUNC_VERSION=${RUNC_VERSION:-v1.5.2}
CNI_VERSION=${CNI_VERSION:-v1.9.1}
case "$1" in
install)
  dnf config-manager --set-enabled rt 2>/dev/null || dnf config-manager --set-enabled rt-source 2>/dev/null || true
  dnf repolist --all | grep -i -E '^rt|realtime' || true
  dnf install -y -q kernel-rt python3 tar
  rt=$(ls /boot/vmlinuz-*rt* | sort -V | tail -1)
  grubby --set-default "$rt"
  if [ "${LANE:-eq}" = doc ]; then
    # Red Hat's documented way: the tuned realtime profile isolates the
    # CPUs (it sets isolcpus, nohz_full, rcu_nocbs and its own sysctls).
    dnf install -y -q tuned tuned-profiles-realtime
    echo 'isolated_cores=2-3' > /etc/tuned/realtime-variables.conf
    systemctl enable --now tuned
    tuned-adm profile realtime
  else
    grubby --update-kernel=ALL --args="$RT_KARGS"
  fi
  rt_sysctls; quiet_timers
  setenforce 0 || true
  sed -i 's/^SELINUX=enforcing/SELINUX=permissive/' /etc/selinux/config
  systemctl disable --now firewalld 2>/dev/null || true ;;
after-reboot)
  require_preempt_rt
  cat > /etc/yum.repos.d/kubernetes.repo <<REPO
[kubernetes]
name=Kubernetes
baseurl=https://pkgs.k8s.io/core:/stable:/$K8S_MINOR/rpm/
enabled=1
gpgcheck=1
gpgkey=https://pkgs.k8s.io/core:/stable:/$K8S_MINOR/rpm/repodata/repomd.xml.key
REPO
  dnf install -y -q kubelet kubeadm kubectl cri-tools conntrack-tools iproute-tc socat iptables-nft
  curl -fsSL --retry 5 "https://github.com/containerd/containerd/releases/download/v$CONTAINERD_VERSION/containerd-static-$CONTAINERD_VERSION-linux-amd64.tar.gz" | tar -xz -C /usr/local
  curl -fsSL --retry 5 -o /usr/local/sbin/runc "https://github.com/opencontainers/runc/releases/download/$RUNC_VERSION/runc.amd64"
  chmod +x /usr/local/sbin/runc
  mkdir -p /opt/cni/bin /etc/cni/net.d /etc/containerd/certs.d/10.0.2.2:5000
  curl -fsSL --retry 5 "https://github.com/containernetworking/plugins/releases/download/$CNI_VERSION/cni-plugins-linux-amd64-$CNI_VERSION.tgz" | tar -xz -C /opt/cni/bin
  curl -fsSL --retry 5 -o /etc/systemd/system/containerd.service https://raw.githubusercontent.com/containerd/containerd/main/containerd.service
  containerd config default > /etc/containerd/config.toml
  sed -i "s/SystemdCgroup = false/SystemdCgroup = true/; s#config_path = .*#config_path = '/etc/containerd/certs.d'#" /etc/containerd/config.toml
  grep -n -E 'SystemdCgroup|config_path' /etc/containerd/config.toml
  printf 'server = "http://10.0.2.2:5000"\n[host."http://10.0.2.2:5000"]\n  capabilities = ["pull", "resolve"]\n' > /etc/containerd/certs.d/10.0.2.2:5000/hosts.toml
  cat > /etc/cni/net.d/10-bridge.conflist <<'CNI'
{"cniVersion":"1.0.0","name":"field","plugins":[{"type":"bridge","bridge":"cni0","isGateway":true,"ipMasq":true,
 "ipam":{"type":"host-local","ranges":[[{"subnet":"10.244.0.0/24"}]],"routes":[{"dst":"0.0.0.0/0"}]}},
 {"type":"portmap","capabilities":{"portMappings":true}},{"type":"loopback"}]}
CNI
  printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
  modprobe overlay; modprobe br_netfilter
  printf 'net.ipv4.ip_forward = 1\nnet.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\n' > /etc/sysctl.d/91-k8s.conf
  sysctl --system >/dev/null
  systemctl daemon-reload
  systemctl enable --now containerd kubelet
  v=$(kubeadm version -o short)
  { cat <<YAML
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
nodeRegistration:
  taints: []
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
kubernetesVersion: $v
apiServer:
  certSANs: [127.0.0.1]
networking:
  podSubnet: 10.244.0.0/16
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
cgroupDriver: systemd
YAML
    kubelet_rt_yaml
  } > /root/kubeadm.yaml
  kubeadm init --config /root/kubeadm.yaml
  export KUBECONFIG=/etc/kubernetes/admin.conf
  wait_ready kubectl
  prepull kubectl
  kubeconfig_out /etc/kubernetes/admin.conf
  # Packages installed after kernel-rt (the Kubernetes tools pull in a
  # newer stock kernel) make that kernel the default: boot kernel-rt again.
  echo 'DEFAULTKERNEL=kernel-rt' > /etc/sysconfig/kernel
  rt=$(ls /boot/vmlinuz-*+rt | sort -V | tail -1)
  grubby --set-default "$rt"
  [ "${LANE:-eq}" = doc ] || grubby --update-kernel=ALL --args="$RT_KARGS"
  grubby --default-kernel | grep -q '+rt' || { echo "default kernel is not kernel-rt: $(grubby --default-kernel)" >&2; exit 1; }
  rpm -qa 'kernel*' | sort
  [ "${LANE:-eq}" != doc ] || { tuned-adm active; grubby --info DEFAULT | grep args; }
  product_json centos kubeadm "$v" ;;
esac
