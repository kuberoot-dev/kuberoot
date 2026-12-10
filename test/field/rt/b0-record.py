#!/usr/bin/env python3
"""Turns the evidence of one RT-B0 run into its results line.

  b0-record.py <product> <evidence dir> <round> <order>

Pass means: the settings were recorded, they match the product's declared
configuration (kuberoot rt's kernel arguments, kubelet settings and
sysctls; preempt=full instead of PREEMPT_RT on Talos), a Guaranteed pod was
allowed SCHED_FIFO, and cyclictest ran. Latency is recorded, not judged.
"""
import json, pathlib, subprocess, sys

p, out, rnd, order = sys.argv[1], pathlib.Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
scripts = pathlib.Path(__file__).parent


def load(name, default=None):
    try:
        return json.loads((out / name).read_text())
    except Exception:
        return default


settings, irqs_on_rt = {}, []
for line in (out / 'settings.tsv').read_text().splitlines() if (out / 'settings.tsv').exists() else []:
    if '\t' in line:
        k, v = line.split('\t', 1)
        if k == 'irq_on_rt_cpus':
            irqs_on_rt.append(' '.join(v.split()))
        else:
            settings[k] = v
# A kernel that does not publish its configuration (kuberoot): the build's
# kernel.config, copied next to the evidence.
if settings.get('kernel_config') == 'unavailable' and (out / 'kernel.config').exists():
    cfg = (out / 'kernel.config').read_text().splitlines()
    for o in ['CONFIG_PREEMPT_RT', 'CONFIG_PREEMPT_DYNAMIC', 'CONFIG_RT_GROUP_SCHED', 'CONFIG_NO_HZ_FULL', 'CONFIG_HZ', 'CONFIG_RCU_NOCB_CPU']:
        settings[o] = next((l for l in cfg if l.startswith(o + '=') or l == f'# {o} is not set'), None)
    settings['kernel_config'] = 'from the build'
# Device interrupts (numbered IRQs) that fired on CPU 2 or 3.
device_irqs_on_rt = [l for l in irqs_on_rt if l.split()[0].isdigit()]
configz = (load('configz.json', {}) or {}).get('kubeletconfig', {})
rtcheck = load('rtcheck.json', {}) or {}
product = load('product.json', {}) or {}


def summary(path):
    if not path.exists() or path.stat().st_size == 0:
        return None
    try:
        return json.loads(subprocess.run([sys.executable, str(scripts / 'ct-summary.py'), str(path)],
                                         capture_output=True, text=True, check=True).stdout)
    except Exception:
        return None


ct = summary(out / 'cyclictest.json')
floor_ct = summary(out / 'floor' / 'cyclictest.json')
reasons = []
doc = p.endswith('-doc')
want = {'nohz_full': '2-3', 'timer_migration': '0', 'sched_rt_runtime_us': '950000'}
for k, v in want.items():
    if settings.get(k) != v:
        reasons.append(f'{k}={settings.get(k)!r}, want {v!r}')
# A kernel built without the lockup detector has no kernel.watchdog at all,
# which is as good as watchdog=0.
if settings.get('watchdog') not in ('0', 'unreadable'):
    reasons.append(f"watchdog={settings.get('watchdog')!r}, want '0'")
cmdline = settings.get('cmdline', '')
for a in ['irqaffinity=0-1', 'skew_tick=1', 'managed_irq']:
    if a not in cmdline:
        reasons.append(f'{a} not on the command line')
if 'rcu_nocbs=2-' not in cmdline:
    reasons.append('rcu_nocbs not on the command line')
kubelet_want = {'cpuManagerPolicy': 'static', 'reservedSystemCPUs': '0-1', 'memoryManagerPolicy': 'Static',
                'topologyManagerPolicy': 'single-numa-node'}
for k, v in kubelet_want.items():
    if configz.get(k) != v:
        reasons.append(f'kubelet {k}={configz.get(k)!r}, want {v!r}')
for o in ('full-pcpus-only', 'strict-cpu-reservation'):
    if (configz.get('cpuManagerPolicyOptions') or {}).get(o) != 'true':
        reasons.append(f'kubelet {o} not set')
version = settings.get('version', '')
if p.startswith('talos'):
    if 'preempt=full' not in cmdline:
        reasons.append('preempt=full not on the command line')
elif 'PREEMPT_RT' not in version:
    reasons.append('kernel is not PREEMPT_RT')
repaired = (out / 'repair-to-ready-seconds').exists()
booted = not (out / 'boot-failure.txt').exists() or repaired
if doc:
    # The vendor-documented lane declares the vendor's settings, not
    # kuberoot's: they are recorded, not checked against kuberoot's.
    reasons = [r for r in reasons if 'PREEMPT_RT' in r or 'preempt=full' in r]
if not booted:
    # The cluster never came up: only the kernel's settings could be read,
    # and the kubelet's settings, FIFO and cyclictest are not measured.
    reasons = [r for r in reasons if not r.startswith('kubelet ')]
if booted and not rtcheck.get('fifo80'):
    reasons.append(f"SCHED_FIFO refused in a Guaranteed pod: {rtcheck.get('fifo_error') or 'no rtcheck output'}")
if (out / 'boot-failure.txt').exists():
    detail = (out / 'kubelet-failure.txt').read_text().strip().splitlines()[-1:] if (out / 'kubelet-failure.txt').exists() else []
    reasons.append('cluster did not come up after a reboot of the cloned node'
                   + (f" ({detail[0][-200:]})" if detail else '')
                   + ('; came up after removing the kubelet state files by hand over SSH' if repaired else
                      '; still down after removing the kubelet state files by hand over SSH' if (out / 'manual-repair.txt').exists() else
                      '; no repair possible without a shell'))
if booted and (not ct or not ct.get('all')):
    reasons.append('cyclictest produced no result')

cpustat = load('cyclictest-cpustat-delta.json', {}) or {}
floor_cpustat = load('floor/cpustat-delta.json', {}) or {}
record = {
    'test_id': 'RT-B0', 'product': p, 'round': rnd, 'order': order,
    'os': product.get('os'), 'kernel': settings.get('osrelease'), 'kernel_version': version,
    'kubernetes': product.get('kubernetes'), 'kubernetes_version': product.get('kubernetes_version'),
    'vcpu': 4, 'ram_mib': 6144, 'load': 'none', 'fault': 'none',
    'settings': {k: settings.get(k) for k in ['cmdline', 'nohz_full', 'isolated', 'clocksource', 'sched_rt_runtime_us',
                                               'timer_migration', 'watchdog', 'CONFIG_RT_GROUP_SCHED', 'CONFIG_PREEMPT_RT',
                                               'CONFIG_PREEMPT_DYNAMIC', 'CONFIG_HZ', 'CONFIG_NO_HZ_FULL', 'kernel_config', 'irq_affinity', 'irq_effective',
                                               'device_irqs_cpu2_3', 'cpu_manager_state']},
    'kubelet': {k: configz.get(k) for k in ['cpuManagerPolicy', 'cpuManagerPolicyOptions', 'reservedSystemCPUs',
                                            'memoryManagerPolicy', 'topologyManagerPolicy', 'cpuCFSQuota']},
    'fifo_in_pod': rtcheck.get('fifo80'), 'fifo_error': rtcheck.get('fifo_error') or None,
    'probe_pod': {k: rtcheck.get(k) for k in ['cpus', 'cpu_max', 'cpuset_effective', 'mlockall']},
    'cyclictest_seconds': 300, 'cyclictest': ct,
    'samples': (ct or {}).get('all', {}).get('samples'),
    'host_noise': {'pod_cpu_stat_delta': cpustat, 'floor_pod_cpu_stat_delta': floor_cpustat,
                   'floor_cyclictest': floor_ct,
                   'floor_osnoise': (out / 'floor' / 'osnoise.txt').read_text()[-2000:] if (out / 'floor' / 'osnoise.txt').exists() else None},
    'device_irqs_on_rt_cpus': device_irqs_on_rt,
    'quota_throttled': (cpustat.get('nr_throttled') or 0) > 0,
    'manual_repair': (out / 'manual-repair.txt').read_text().strip() if (out / 'manual-repair.txt').exists() else None,
    'boot_to_ready_seconds': int((out / 'boot-to-ready-seconds').read_text()) if (out / 'boot-to-ready-seconds').exists() else None,
    'pass': not reasons, 'reason': '; '.join(reasons) or None,
    'artifacts': str(out),
}
print(json.dumps(record, sort_keys=True))
