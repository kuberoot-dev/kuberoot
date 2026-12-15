#!/bin/bash
# RT8's planted regression on the Linux lanes, run as root on the node over
# SSH (rt8.sh: gssh dut 'sudo bash -s regress|back' < rt8-linux.sh).
#   regress: install the distribution's generic kernel and make it the
#     default, booting with preempt=none and without the CPU isolation and
#     interrupt affinity arguments: what a package upgrade that switched the
#     kernel flavour leaves behind. What it changed is kept under /root so
#     that "back" can undo it.
#   back: restore the boot loader's default entry and arguments.
# The node reboots afterwards (rt8.sh does it).
set -euo pipefail
ISO="nohz_full=2-3 rcu_nocbs=2-3 isolcpus=managed_irq,2-3 isolcpus=managed_irq,domain,2-3 kthread_cpus=0-1 irqaffinity=0-1 skew_tick=1"
case "${1:?regress|back}" in
regress)
  if command -v grubby >/dev/null; then
    # CentOS: the plain kernel next to kernel-rt; tuned's realtime profile,
    # if one is active, is switched off since it would put the isolation back.
    rpm -q kernel-core >/dev/null 2>&1 || dnf -y -q install kernel-core kernel-modules
    grubby --default-kernel > /root/rt8-default-kernel
    (tuned-adm active 2>/dev/null | sed -n 's/^Current active profile: //p') > /root/rt8-tuned-profile || true
    [ ! -s /root/rt8-tuned-profile ] || tuned-adm off
    k=$(ls /boot/vmlinuz-* | grep -v -e '+rt' -e rescue | sort -V | tail -1)
    grubby --set-default "$k"
    grubby --update-kernel="$k" --remove-args="$ISO" --args="preempt=none"
    grubby --info "$k" | grep -E '^(kernel|args)='
  else
    # Debian and Ubuntu: the generic kernel package, chosen by GRUB_DEFAULT.
    export DEBIAN_FRONTEND=noninteractive
    . /etc/os-release
    case "$ID" in debian) pkg=linux-image-amd64 ;; ubuntu) pkg=linux-image-generic ;; *) echo "unknown $ID" >&2; exit 1 ;; esac
    apt-get -qq update
    apt-get -y -qq install "$pkg" >/dev/null
    v=$(ls /boot/vmlinuz-* | sed 's|/boot/vmlinuz-||' | grep -v -e '-rt-' -e 'realtime' | sort -V | tail -1)
    cp /etc/default/grub /root/rt8-grub.bak
    cp /etc/default/grub.d/99-field-rt.cfg /root/rt8-99-field-rt.cfg.bak
    for a in $ISO; do sed -i "s/ $a//; s/$a //" /etc/default/grub.d/99-field-rt.cfg; done
    echo 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT preempt=none"' > /etc/default/grub.d/99z-rt8.cfg
    update-grub >/dev/null 2>&1
    sub=$(grep -o "gnulinux-advanced-[0-9a-f-]*" /boot/grub/grub.cfg | head -1)
    id=$(grep -o "gnulinux-$v-advanced-[0-9a-f-]*" /boot/grub/grub.cfg | head -1)
    [ -n "$sub" ] && [ -n "$id" ] || { echo "no grub entry for $v" >&2; exit 1; }
    sed -i 's/^GRUB_DEFAULT=.*//' /etc/default/grub
    echo "GRUB_DEFAULT=\"$sub>$id\"" >> /etc/default/grub
    # A cloud image's grub.d may set GRUB_DEFAULT too: ours comes last.
    echo "GRUB_DEFAULT=\"$sub>$id\"" >> /etc/default/grub.d/99z-rt8.cfg
    update-grub >/dev/null 2>&1
    echo "default: $v ($sub>$id)"
    grep -h CMDLINE /etc/default/grub.d/99-field-rt.cfg /etc/default/grub.d/99z-rt8.cfg
  fi ;;
back)
  if command -v grubby >/dev/null; then
    grubby --set-default "$(cat /root/rt8-default-kernel)"
    [ ! -s /root/rt8-tuned-profile ] || tuned-adm profile "$(cat /root/rt8-tuned-profile)"
    grubby --info DEFAULT | grep -E '^(kernel|args)='
  else
    cp /root/rt8-grub.bak /etc/default/grub
    cp /root/rt8-99-field-rt.cfg.bak /etc/default/grub.d/99-field-rt.cfg
    rm -f /etc/default/grub.d/99z-rt8.cfg
    update-grub >/dev/null 2>&1
    grep -h CMDLINE /etc/default/grub.d/99-field-rt.cfg
  fi ;;
esac
