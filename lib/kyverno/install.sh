#!/usr/bin/env bash
# Kyverno (kyverno/kyverno 3.10.0) in namespace kyverno. Idempotent.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../common.sh"
need kubectl helm
say "Kyverno (kyverno/kyverno 3.10.0, Kyverno v1.20.0) in kyverno"
helm repo add kyverno https://kyverno.github.io/kyverno >/dev/null 2>&1 || true
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 -n kyverno --create-namespace \
  -f "$here/values.yaml" --wait --timeout 5m >/dev/null
note "$(kubectl -n kyverno get deploy -o jsonpath='{range .items[*]}{.metadata.name} {.status.readyReplicas}/{.spec.replicas}  {end}')"
