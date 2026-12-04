#!/usr/bin/env bash
# Measures the API server of a distribution without containers as its
# profile starts it: kine on SQLite, the API server and the controller
# manager with the profile's own flags, on this machine instead of a node.
# Run once with the profile on kube-apiserver and once with the profile on
# kuberoot-apiserver (docs/generic-control-plane.md) to compare them.
#
# What it records in <out>/metrics.json: the binary's size, the time from
# start to /readyz, and at rest and after a fixed light load the API server's
# resident memory (and peak), its goroutines, the resources it serves and the
# keys in the store. The load: 100 ConfigMaps and 100 router Routes created,
# three watches open, then every object patched three times, four at a time.
#
# BIN holds kine, kube-apiserver or kuberoot-apiserver,
# kube-controller-manager, kubectl and etcdctl.
# Usage: BIN=<dir> hack/generic-plane/bench.sh <profile.yaml> <addons dir> <out>
set -euo pipefail

profile=$(cd "$(dirname "${1:?profile required}")" && pwd)/$(basename "$1")
addons=$(cd "${2:?add-ons directory required}" && pwd)
out=${3:?output directory required}
BIN=$(cd "${BIN:?BIN required}" && pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)
W=$(mktemp -d)
P=$W/pki K=$W/kube
mkdir -p "$P" "$K" "$W/log" "$W/kine"
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; rm -rf "$W"; }
trap cleanup EXIT

# --- certificates and configuration, as kinit lays them out ------------------
ca() { openssl req -x509 -newkey rsa:2048 -nodes -keyout "$P/$1.key" -out "$P/$1.crt" -subj "/CN=$1" -days 2 2>/dev/null; }
cert() { # cert <file> <ca> <subject> [subjectAltName]
  local ext=$W/ext.cnf
  printf 'basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth,clientAuth\n' >"$ext"
  [ -z "${4:-}" ] || echo "subjectAltName=$4" >>"$ext"
  openssl req -newkey rsa:2048 -nodes -keyout "$P/$1.key" -out "$W/$1.csr" -subj "$3" 2>/dev/null
  openssl x509 -req -in "$W/$1.csr" -CA "$P/$2.crt" -CAkey "$P/$2.key" -CAcreateserial -out "$P/$1.crt" -days 2 -extfile "$ext" 2>/dev/null
}
ca ca
ca front-proxy-ca
cert apiserver ca /CN=kube-apiserver "IP:127.0.0.1,DNS:localhost,DNS:kubernetes.default.svc"
cert admin ca "/O=system:masters/CN=kubernetes-admin"
cert controller-manager ca /CN=system:kube-controller-manager
cert front-proxy-client front-proxy-ca /CN=front-proxy-client
openssl genrsa -out "$P/sa.key" 2048 2>/dev/null
openssl rsa -in "$P/sa.key" -pubout -out "$P/sa.pub" 2>/dev/null
cat >"$P/encryption.yaml" <<EOF
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
- resources: [secrets]
  providers:
  - secretbox:
      keys:
      - name: key1
        secret: $(head -c 32 /dev/urandom | base64)
  - identity: {}
EOF
cat >"$K/audit-policy.yaml" <<'EOF'
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages: [RequestReceived]
rules:
- level: None
  verbs: [get, list, watch]
- level: None
  resources:
  - group: coordination.k8s.io
    resources: [leases]
  - group: ""
    resources: [events]
- level: None
  resources:
  - group: router.kuberoot.dev
    resources: ["*/status"]
- level: Metadata
EOF
kubeconfig() { # kubeconfig <file> <cert>
  local f=$K/$1
  "$BIN/kubectl" config --kubeconfig "$f" set-cluster local --server https://127.0.0.1:6443 --certificate-authority "$P/ca.crt" --embed-certs >/dev/null
  "$BIN/kubectl" config --kubeconfig "$f" set-credentials u --client-certificate "$P/$2.crt" --client-key "$P/$2.key" --embed-certs >/dev/null
  "$BIN/kubectl" config --kubeconfig "$f" set-context c --cluster local --user u >/dev/null
  "$BIN/kubectl" config --kubeconfig "$f" use-context c >/dev/null
}
kubeconfig admin.kubeconfig admin
kubeconfig controller-manager.kubeconfig controller-manager
k() { "$BIN/kubectl" --kubeconfig "$K/admin.kubeconfig" "$@"; }

# --- the profile's services, rendered for this machine -----------------------
python3 - "$profile" "$W" >"$W/services" <<'EOF'
import re, sys, yaml
profile, w = sys.argv[1], sys.argv[2]
spec = yaml.safe_load(open(profile))["spec"]["roles"]["controlPlane"]["services"]
for s in spec:
    if s["name"] not in ("kine", "kube-apiserver", "kube-controller-manager"):
        continue
    args = []
    for a in s["args"]:
        a = re.sub(r'\{\{pki "([^"]+)"\}\}', w + r"/pki/\1", a)
        a = re.sub(r'\{\{kube "([^"]+)"\}\}', w + r"/kube/\1", a)
        a = a.replace("{{.Node.IP}}", "127.0.0.1").replace("{{.Net.Service}}", "10.96.0.0/12")
        a = a.replace("/run/kine/", w + "/").replace("/var/lib/kine/", w + "/kine/").replace("/var/log/kuberoot/", w + "/log/")
        if "{{" in a:
            sys.exit("unrendered argument: " + a)
        args.append(a)
    print(s["name"] + "\t" + "\x1f".join(args))
EOF
start() { # start <service>: runs it from BIN with the profile's arguments
  local line args
  line=$(grep "^$1	" "$W/services") || { echo "no $1 in the profile" >&2; exit 1; }
  IFS=$'\x1f' read -r -a args <<<"${line#*	}"
  "$BIN/$(basename "${args[0]}")" "${args[@]:1}" >"$out/$1.log" 2>&1 &
  echo $!
}
apiserver_bin=$(grep "^kube-apiserver	" "$W/services" | cut -f2 | cut -d$'\x1f' -f1)
apiserver_bin=$BIN/$(basename "$apiserver_bin")

pids+=("$(start kine)")
for _ in $(seq 100); do [ -S "$W/kine.sock" ] && break; sleep 0.1; done
t0=$(date +%s.%N)
api=$(start kube-apiserver)
pids+=("$api")
ready() { curl -sf --cacert "$P/ca.crt" --cert "$P/admin.crt" --key "$P/admin.key" https://127.0.0.1:6443/readyz >/dev/null; }
for _ in $(seq 1200); do ready && break; sleep 0.05; done
ready || { echo "API server not ready; log in $out/kube-apiserver.log" >&2; exit 1; }
t1=$(date +%s.%N)
kcm=$(start kube-controller-manager)
pids+=("$kcm")
k apply --server-side -f "$addons" >/dev/null
for _ in $(seq 60); do k get crd -o name | grep -q . && break; sleep 1; done
k wait --for condition=Established crd --all --timeout 60s >/dev/null

rss() { awk -v f="$2" '$1 == f":" {print $2 * 1024}' "/proc/$1/status"; }
# The profile is read whole first: head would cut kubectl off with SIGPIPE.
goroutines() { local p; p=$(k get --raw '/debug/pprof/goroutine?debug=1'); awk 'NR == 1 {print $NF}' <<<"$p"; }
keys() { "$BIN/etcdctl" --endpoints "unix://$W/kine.sock" get "" --prefix --keys-only | grep -c . || true; }
snapshot() { # snapshot <name>
  k api-resources --no-headers >"$out/api-resources-$1.txt"
  printf '"%s": {"rss_bytes": %s, "peak_rss_bytes": %s, "goroutines": %s, "api_resources": %s, "store_keys": %s, "controller_manager_rss_bytes": %s, "controller_manager_running": %s}' \
    "$1" "$(rss "$api" VmRSS)" "$(rss "$api" VmHWM)" "$(goroutines)" "$(wc -l <"$out/api-resources-$1.txt")" "$(keys)" \
    "$(rss "$kcm" VmRSS 2>/dev/null || echo null)" "$(kill -0 "$kcm" 2>/dev/null && echo true || echo false)"
}

sleep 30
idle=$(snapshot idle)

# --- fixed light load ---------------------------------------------------------
k create namespace bench >/dev/null
watches=()
for r in configmaps routes.router.kuberoot.dev namespaces; do
  k get "$r" -A --watch -o name >/dev/null 2>&1 &
  watches+=($!)
  pids+=($!)
done
{
  for i in $(seq 100); do
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: cm-%s, namespace: bench}\ndata: {n: "0"}\n---\n' "$i"
    printf 'apiVersion: router.kuberoot.dev/v1alpha1\nkind: Route\nmetadata: {name: r-%s}\nspec: {destination: 10.%s.0.0/16, gateway: 192.0.2.1}\n---\n' "$i" "$i"
  done
} | k create -f - >/dev/null
lt0=$(date +%s.%N)
for n in 1 2 3; do
  for i in $(seq 100); do
    # Single quotes: xargs takes them as quoting and keeps the JSON's own.
    echo "-n bench patch configmap cm-$i --type merge -p '{\"data\":{\"n\":\"$n\"}}'"
    echo "patch route.router.kuberoot.dev r-$i --type merge -p '{\"metadata\":{\"labels\":{\"n\":\"$n\"}}}'"
  done
done | xargs -P 4 -L 1 "$BIN/kubectl" --kubeconfig "$K/admin.kubeconfig" >/dev/null
lt1=$(date +%s.%N)
sleep 10
loaded=$(snapshot loaded)
for p in "${watches[@]}"; do kill "$p" 2>/dev/null || true; done

cat >"$out/metrics.json" <<EOF
{
  "profile": "$(basename "$(dirname "$profile")")",
  "apiserver": "$(basename "$apiserver_bin")",
  "version": "$("$apiserver_bin" --version 2>/dev/null | awk '{print $NF}')",
  "binary_bytes": $(stat -c %s "$apiserver_bin"),
  "start_to_ready_seconds": $(echo "$t1 - $t0" | bc),
  "load_seconds": $(echo "$lt1 - $lt0" | bc),
  $idle,
  $loaded
}
EOF
cat "$out/metrics.json"
