# The null VM and the plant: Debian 13 with linux-image-rt-amd64, kuberoot's
# kernel arguments and sysctls, no Kubernetes.
. /tmp/common.sh
case "$1" in
install)
  apt-get update -qq
  apt-get install -y -qq linux-image-rt-amd64 rt-tests rtla iperf3 stress-ng python3 >/dev/null
  echo "GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT $RT_KARGS\"" > /etc/default/grub.d/99-field-rt.cfg
  update-grub
  rt_sysctls; quiet_timers ;;
after-reboot)
  require_preempt_rt
  echo 'linux-base linux-base/removing-running-kernel boolean false' | debconf-set-selections
  apt-get purge -y -qq $(dpkg-query -W -f '${Package}\n' 'linux-image-*cloud*' 2>/dev/null) >/dev/null || true
  update-grub; apt-get clean
  # The same disk boots as the null VM and as the plant, whose PCI layout
  # differs, so the firmware's saved boot entry may not match: install
  # the removable-media path the firmware falls back to.
  grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable --no-nvram
  product_json null none none ;;
esac
