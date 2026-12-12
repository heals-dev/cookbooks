#!/usr/bin/env bash
# A local registry the cluster pulls from over plain HTTP (kind's
# local-registry pattern): the container heals-registry (registry 2.8.3) on
# kind's Docker network, published on this machine as localhost:5001. Pods
# and Kyverno reach it as heals-registry:5000; this machine pushes and signs
# through localhost:5001 (the same storage).
#
# The playground's kind cluster is made without containerd's registry
# config_path, so this turns it on in the node and restarts containerd
# (running pods keep running). Idempotent.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker
[ "$CLUSTER" = kind ] || die "registry.sh is for kind; on k3s see the README (registries.yaml)"
reg=heals-registry
node="$cluster-control-plane"

say "registry $reg (registry:2.8.3) on Docker network kind, localhost:5001 here"
if ! grep -qx "$reg" <<<"$(docker ps --format '{{.Names}}')"; then
  docker rm -f "$reg" >/dev/null 2>&1 || true
  docker run -d --restart=always --name "$reg" --network kind -p 127.0.0.1:5001:5000 registry:2.8.3 >/dev/null
fi

say "node $node: containerd pulls $reg:5000 over HTTP"
docker exec "$node" sh -c "
  set -e
  mkdir -p /etc/containerd/certs.d/$reg:5000
  printf '[host.\"http://$reg:5000\"]\n  capabilities = [\"pull\", \"resolve\"]\n' >/etc/containerd/certs.d/$reg:5000/hosts.toml
  if ! grep -q config_path /etc/containerd/config.toml; then
    printf '\n[plugins.\"io.containerd.grpc.v1.cri\".registry]\n  config_path = \"/etc/containerd/certs.d\"\n' >>/etc/containerd/config.toml
    systemctl restart containerd
  fi"
for _ in $(seq 1 30); do docker exec "$node" crictl info >/dev/null 2>&1 && break; sleep 2; done
note "$(curl -s http://localhost:5001/v2/_catalog)"
