#!/usr/bin/env bash
# Kyverno in Audit mode, its metrics into Prometheus, an alert rule into
# Alertmanager, Alertmanager into heals' Alertmanager webhook.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm jq
need_playground
"$here/../../lib/alerting/install.sh"
"$here/../../lib/kyverno/install.sh"
say "policy heals-disallow-privileged (Audit)"
kubectl apply -f "$here/policy.yaml" >/dev/null
kubectl wait validatingpolicy/heals-disallow-privileged --for=jsonpath='{.status.conditionStatus.ready}'=true \
  --timeout=120s >/dev/null
"$here/../../lib/alerting/add-rules.sh" privileged-deploy "$here/rules.yml"
