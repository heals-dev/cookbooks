#!/usr/bin/env bash
# Tetragon and its heals-shell-exec TracingPolicy, its metrics into
# Prometheus, an alert rule into Alertmanager, Alertmanager into heals.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm jq
need_playground
"$here/../../lib/alerting/install.sh"
say "Tetragon (cilium/tetragon 1.8.0) in kube-system"
helm repo add cilium https://helm.cilium.io >/dev/null 2>&1 || true
helm upgrade --install tetragon cilium/tetragon --version 1.8.0 -n kube-system \
  -f "$here/tetragon-values.yaml" --wait --timeout 8m >/dev/null
kubectl -n kube-system rollout status ds/tetragon --timeout=300s >/dev/null
kubectl wait crd/tracingpolicies.cilium.io --for=condition=Established --timeout=120s >/dev/null
say "TracingPolicy heals-shell-exec"
kubectl apply -f "$here/tetragon-policy.yaml" >/dev/null
"$here/../../lib/alerting/add-rules.sh" shell-in-a-pod-tetragon "$here/tetragon-rules.yml"
