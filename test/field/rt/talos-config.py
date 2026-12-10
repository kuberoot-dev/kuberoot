#!/usr/bin/env python3
"""Edits a generated Talos 1.14 controlplane.yaml for the rt stand.

  talos-config.py <controlplane.yaml> <installer image>
"""
import sys
import yaml

path, installer = sys.argv[1], sys.argv[2]
lane = sys.argv[3] if len(sys.argv) > 3 else 'eq'
docs = [d for d in yaml.safe_load_all(open(path)) if d is not None]
KUBELET = {
    'cpuManagerPolicy': 'static', 'cpuManagerPolicyOptions': {'full-pcpus-only': 'true', 'strict-cpu-reservation': 'true'},
    'reservedSystemCPUs': '0-1', 'memoryManagerPolicy': 'Static',
    'reservedMemory': [{'numaNode': 0, 'limits': {'memory': '1124Mi'}}],
    'kubeReserved': {'memory': '512Mi'}, 'systemReserved': {'memory': '512Mi'},
    'evictionHard': {'memory.available': '100Mi'}, 'topologyManagerPolicy': 'single-numa-node',
}
if lane == 'doc':
    # Talos documents the static CPU manager (with reserved CPUs) as kubelet
    # configuration; memory manager and sysctls stay at their defaults.
    KUBELET = {'cpuManagerPolicy': 'static', 'reservedSystemCPUs': '0-1', 'topologyManagerPolicy': 'best-effort'}
for d in docs:
    kind = d.get('kind')
    if kind == 'UnattendedInstallConfig':
        d.setdefault('installer', {})['image'] = installer
    elif kind == 'KubeletConfig':
        d['config'] = dict(d.get('config') or {}, **KUBELET)
    elif kind == 'KubeNodeConfig':
        d.pop('taints', None)
        (d.get('labels') or {}).pop('node.kubernetes.io/exclude-from-external-load-balancers', None)
        d['nodeIP'] = {'validSubnets': ['10.79.0.0/24']}
v = lambda kind, **kw: dict({'apiVersion': 'v1alpha1', 'kind': kind}, **kw)
if lane != 'doc':
    docs.append(v('SysctlConfig', params={'kernel.sched_rt_runtime_us': '950000', 'kernel.timer_migration': '0', 'kernel.watchdog': '0'}))
docs += [
    v('RegistryMirrorConfig', name='10.0.2.2:5000', endpoints=[{'url': 'http://10.0.2.2:5000'}]),
    v('LinkAliasConfig', name='mgmt', selector={'match': 'mac(link.permanent_addr) == "52:54:00:79:00:01"'}),
    v('DHCPv4Config', name='mgmt'),
    v('LinkAliasConfig', name='plant', selector={'match': 'mac(link.permanent_addr) == "52:54:00:79:01:01"'}),
    v('LinkConfig', name='plant', addresses=[{'address': '10.79.0.11/24'}]),
]
with open(path, 'w') as f:
    yaml.safe_dump_all(docs, f, sort_keys=False)
