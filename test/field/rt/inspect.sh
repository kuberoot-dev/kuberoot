#!/bin/sh
# Runs inside the inspector pod (privileged, hostPID, the node's / at
# /host): prints the node's real-time settings as "key<TAB>value" lines.
# The same script reads every product, kuberoot included, which has no shell.
h=/host
kv() { printf '%s\t%s\n' "$1" "$2"; }
f() { [ -r "$2" ] && kv "$1" "$(cat "$2" | tr '\n' ' ' | sed 's/ *$//')" || kv "$1" "unreadable"; }
f osrelease /proc/sys/kernel/osrelease
f version /proc/sys/kernel/version
f cmdline /proc/cmdline
f nohz_full $h/sys/devices/system/cpu/nohz_full
f isolated $h/sys/devices/system/cpu/isolated
f online $h/sys/devices/system/cpu/online
f clocksource $h/sys/devices/system/clocksource/clocksource0/current_clocksource
f sched_rt_runtime_us /proc/sys/kernel/sched_rt_runtime_us
f sched_rt_period_us /proc/sys/kernel/sched_rt_period_us
f timer_migration /proc/sys/kernel/timer_migration
f watchdog /proc/sys/kernel/watchdog
f default_smp_affinity /proc/irq/default_smp_affinity
f cpu_manager_state $h/var/lib/kubelet/cpu_manager_state
f memory_manager_state $h/var/lib/kubelet/memory_manager_state
f preempt_mode $h/sys/kernel/debug/sched/preempt
# RT group scheduling: from the kernel's own config where it publishes it.
cfg=""
[ -r /proc/config.gz ] && cfg=$(zcat /proc/config.gz 2>/dev/null)
[ -z "$cfg" ] && [ -r "$h/boot/config-$(cat /proc/sys/kernel/osrelease)" ] && cfg=$(cat "$h/boot/config-$(cat /proc/sys/kernel/osrelease)")
[ -z "$cfg" ] && [ -r "$h/usr/lib/modules/$(cat /proc/sys/kernel/osrelease)/config" ] && cfg=$(cat "$h/usr/lib/modules/$(cat /proc/sys/kernel/osrelease)/config")
if [ -n "$cfg" ]; then
  for o in CONFIG_PREEMPT_RT CONFIG_PREEMPT_DYNAMIC CONFIG_RT_GROUP_SCHED CONFIG_NO_HZ_FULL CONFIG_HZ CONFIG_RCU_NOCB_CPU; do
    kv "$o" "$(echo "$cfg" | grep -E "^$o=|^# $o is not set" | head -1)"
  done
else
  kv kernel_config unavailable
fi
# Which CPUs device interrupts may target: count IRQs per affinity list.
kv irq_affinity "$(cat /proc/irq/*/smp_affinity_list 2>/dev/null | sort | uniq -c | awk '{printf "%s%s:%s", (n++?",":""), $2, $1}')"
kv irq_effective "$(cat /proc/irq/*/effective_affinity_list 2>/dev/null | sort | uniq -c | awk '{printf "%s%s:%s", (n++?",":""), $2, $1}')"
# Interrupts that fired on CPUs 2 and 3 so far (device lines only).
kv device_irqs_cpu2_3 "$(awk 'NR>1 && $1 ~ /^[0-9]+:$/ {s+=$4+$5} END{print s+0}' /proc/interrupts)"
kv loc_irqs "$(awk '$1=="LOC:"{print $2","$3","$4","$5}' /proc/interrupts)"
# Every interrupt line that fired on CPU 2 or 3, with its affinity.
awk 'NR>1 && ($4+0>0 || $5+0>0) {irq=$1; sub(":","",irq); printf "%s\t%s %s %s %s|%s\n", "irq_on_rt_cpus", irq, $4, $5, (irq ~ /^[0-9]+$/ ? "" : "-"), substr($0, index($0,$6))}' /proc/interrupts | while IFS= read -r l; do
  irq=$(echo "$l" | cut -f2 | cut -d' ' -f1)
  aff=$(cat /proc/irq/$irq/smp_affinity_list 2>/dev/null || echo -)
  printf '%s aff=%s\n' "$l" "$aff"
done
