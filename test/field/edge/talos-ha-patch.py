#!/usr/bin/env python3
"""Emit public networking patch for one of three Talos field-test control planes.
Schema references are linked in README; talosctl validates the merged private file.
"""
import sys
id=int(sys.argv[1]);assert id in [1,2,3]
print(f'''version: v1alpha1
cluster:
  etcd:
    advertisedSubnets: [10.79.0.0/24]
    listenSubnets: [10.79.0.0/24]
---
apiVersion: v1alpha1
kind: HostnameConfig
auto:
  $patch: delete
hostname: field-talos-ha-{id}
---
apiVersion: v1alpha1
kind: LinkAliasConfig
name: field-peer
selector:
  match: mac(link.permanent_addr) == "52:54:00:79:00:0{id}"
---
apiVersion: v1alpha1
kind: LinkConfig
name: field-peer
up: true
addresses:
  - address: 10.79.0.1{id}/24
---
# Once any link is configured, Talos stops running DHCP on the others: the
# QEMU user-mode management link needs it for the default route, time sync
# and image pulls. The peer link above carries cluster traffic only.
apiVersion: v1alpha1
kind: LinkAliasConfig
name: field-management
selector:
  match: mac(link.permanent_addr) == "52:54:00:79:01:0{id}"
---
apiVersion: v1alpha1
kind: DHCPv4Config
name: field-management
---
apiVersion: v1alpha1
kind: KubeNodeConfig
nodeIP:
  validSubnets: [10.79.0.0/24]
taints:
  node-role.kubernetes.io/control-plane:
    $patch: delete
---
apiVersion: v1alpha1
kind: KubeAPIServerConfig
extraArgs:
  advertise-address: 10.79.0.1{id}
---
# The upstream kube-proxy default serves NodePorts only on the node IP (the
# peer link). The observer reaches the nodes through the management link,
# as clients reach an edge node through its LAN or uplink.
apiVersion: v1alpha1
kind: KubeProxyConfig
config:
  nodePortAddresses: [0.0.0.0/0]
---
apiVersion: v1alpha1
kind: KubeFlannelCNIConfig
extraArgs:
  - --iface-can-reach=10.79.0.1
''')
