#!/usr/bin/env bash
# The cluster for this recipe, with Cilium as its CNI.
#
#   CLUSTER=kind (default): creates the playground's kind cluster
#   (heals-playground, kubeconfig ~/.kube/heals-playground) from
#   kind-cilium.yaml, with no default CNI, and installs Cilium. Run it
#   BEFORE `tools/dev/playground.sh up`, on no playground cluster (run
#   `playground.sh down` first): `up` then finds the cluster there and
#   deploys onto it. A variant of the playground cluster, made by this
#   recipe, with no change to playground.sh.
#
#   CLUSTER=k3s: installs Cilium into the current context's k3s cluster,
#   which must have been started with flannel and its network policy
#   controller off (--flannel-backend=none --disable-network-policy; see
#   clusters/k3s.md).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm

if [ "$CLUSTER" = kind ]; then
  need kind docker
  if grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)"; then
    die "kind cluster $cluster exists: run tools/dev/playground.sh down first (Cilium must be the CNI from the start)"
  fi
  say "kind cluster $cluster without a default CNI (kind-cilium.yaml)"
  kind create cluster --name "$cluster" --kubeconfig "$KUBECONFIG" --config "$here/kind-cilium.yaml" >/dev/null
fi

say "Cilium (cilium/cilium 1.20.5) with Hubble and flow metrics"
helm repo add cilium https://helm.cilium.io >/dev/null 2>&1 || true
helm upgrade --install cilium cilium/cilium --version 1.20.5 -n kube-system \
  -f "$here/cilium-values.yaml" --wait --timeout 10m >/dev/null
kubectl -n kube-system rollout status ds/cilium --timeout=300s >/dev/null
kubectl wait nodes --all --for=condition=Ready --timeout=300s >/dev/null
note "$(kubectl -n kube-system get pods -l k8s-app=cilium -o wide --no-headers | awk '{print $1, $3, $7}')"
if [ "$CLUSTER" = kind ]; then note "now: tools/dev/playground.sh up (in heals-dev/app), then $here/install.sh"; fi
