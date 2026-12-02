#!/bin/bash
# Bring a recreated kr-edge-stand pod back to the state the field scripts
# expect. Everything durable lives on the /work PVC; the container layer
# loses the installed packages and every background process when the pod
# is recreated. Each step skips what is already running, so the script is
# safe to repeat. The pod must keep its IP: the registry certificate and the
# Talos registry patch name it (carry the ovn.kubernetes.io/ip_address and
# mac_address annotations over when recreating the pod).
set -euo pipefail
F=/work/field-edge
S=$F/scripts
export PATH=/work/bin:$PATH TMPDIR=/work/tmp

listening() { ss -ltn "sport = :$1" | grep -q LISTEN; }

command -v qemu-system-x86_64 skopeo apt-ftparchive gpg-agent mdir >/dev/null 2>&1 || bash "$S/podsetup.sh"

# etcdctl for the k3s etcd membership audit: k3s runs no JSON gateway, so the
# audit uses gRPC. Pinned to the etcd version k3s ships, checksum verified.
if ! /work/bin/etcdctl version 2>/dev/null | grep -q "etcdctl version: 3.7.1"; then
 v=v3.7.1; t=$(mktemp -d /work/tmp/etcdctl.XXXXXX)
 curl -fsSL -o "$t/etcd.tar.gz" "https://github.com/etcd-io/etcd/releases/download/$v/etcd-$v-linux-amd64.tar.gz"
 curl -fsSL -o "$t/SHA256SUMS" "https://github.com/etcd-io/etcd/releases/download/$v/SHA256SUMS"
 (cd "$t" && grep " etcd-$v-linux-amd64.tar.gz$" SHA256SUMS | sed "s/etcd-$v-linux-amd64.tar.gz/etcd.tar.gz/" | sha256sum -c -)
 tar xzf "$t/etcd.tar.gz" -C "$t" "etcd-$v-linux-amd64/etcdctl"
 install -m 0755 "$t/etcd-$v-linux-amd64/etcdctl" /work/bin/etcdctl
fi

endpoint=$(cat "$F/oci-registry/endpoint")
ip=$(hostname -i | awk '{print $1}')
if [[ ${endpoint%:*} != "$ip" ]]; then
 printf 'pod IP %s differs from the registry endpoint %s; recreate the pod with its old IP\n' "$ip" "$endpoint" >&2
 exit 2
fi

# Gateway VM: NAT, netem and the observer for every DUT.
D=$F/gateway
if ! { test -f "$D/pid" && kill -0 "$(cat "$D/pid")" 2>/dev/null; }; then
 qemu-system-x86_64 -name edge-field-gateway -enable-kvm -cpu host -smp 1 -m 512 -machine q35 \
  -drive "file=$D/system.qcow2,format=qcow2,if=virtio" -drive "file=$D/seed.iso,format=raw,if=virtio,readonly=on" \
  -netdev user,id=wan,hostfwd=tcp:127.0.0.1:2222-:22 \
  -device virtio-net-pci,netdev=wan,mac=52:54:00:78:ff:01 \
  -netdev socket,id=lan,mcast=230.78.0.1:17801,localaddr=127.0.0.1 \
  -device virtio-net-pci,netdev=lan,mac=52:54:00:78:ff:02 \
  -qmp "unix:$D/qmp.sock,server=on,wait=off" -serial "file:$D/serial.log" -display none -daemonize -pidfile "$D/pid"
fi
for attempt in $(seq 1 60); do
 "$S/gateway-command.sh" true 2>/dev/null && break
 if ((attempt == 60)); then echo 'gateway VM did not answer over SSH' >&2; exit 1; fi
 sleep 3
done

# DUT API and Talos API through the gateway, used by kubectl and talosctl.
if ! listening 16443; then
 ssh -o BatchMode=yes -o ExitOnForwardFailure=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 \
  -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$D/known_hosts" -i "$D/key" -p 2222 -N -f \
  -L 127.0.0.1:15000:10.78.0.11:50000 -L 127.0.0.1:16443:10.78.0.11:6443 observer@127.0.0.1
fi

R=$F/oci-registry
TLS=$F/registry-tls
if ! listening 15005; then
 (cd "$R" && nohup "$R/registry" serve "$R/config.yaml" >> "$R/server.log" 2>&1 </dev/null & echo $! > "$R/server.pid")
fi
if ! listening 15006; then
 nohup python3 "$S/oci-registry.py" --catalog "$R/tampered-catalog.json" --port 15006 --cert "$TLS/registry-server.crt" \
  --key "$TLS/server.key" --log "$R/tampered-requests.jsonl" >> "$R/tampered-server.log" 2>&1 </dev/null &
 echo $! > "$R/tampered-server.pid"
fi
if ! listening 15007 && test -d "$F/k3s-fault-build/public"; then
 nohup python3 -m http.server 15007 --bind 0.0.0.0 --directory "$F/k3s-fault-build/public" >> "$F/k3s-fault-build/http.log" 2>&1 </dev/null &
fi
if ! listening 15004; then
 nohup python3 "$S/bundle-server.py" --directory "$F/www" --log "$F/bundle-requests.jsonl" >> "$F/bundle-server.log" 2>&1 </dev/null &
 echo $! > "$F/bundle-server.pid"
fi
sleep 2
for port in 2222 15000 15004 15005 15006 16443; do
 listening "$port" || { printf 'port %s is not listening\n' "$port" >&2; exit 1; }
done
python3 "$S/preflight.py" > /dev/null
echo 'stand restored'
