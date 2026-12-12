#!/usr/bin/env bash
# Rolls out a checkout revision whose container runs privileged (and so may
# escalate privileges: the API refuses privileged with
# allowPrivilegeEscalation false). Kyverno is
# in Audit mode, so it gets in. Undo: kubectl -n shop-checkout rollout undo deploy/checkout
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl
mark_break privileged-deploy
say "checkout: new revision with securityContext.privileged: true"
kubectl -n shop-checkout patch deployment checkout --type json \
  -p '[{"op": "add", "path": "/spec/template/spec/containers/0/securityContext/privileged", "value": true},
       {"op": "add", "path": "/spec/template/spec/containers/0/securityContext/allowPrivilegeEscalation", "value": true}]' >/dev/null
kubectl -n shop-checkout rollout status deploy/checkout --timeout=120s >/dev/null
note "revision $(kubectl -n shop-checkout get deploy checkout -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}') is running privileged"
note "policy report: $(kubectl -n shop-checkout get policyreports -o jsonpath='{range .items[*]}{.scope.kind}/{.scope.name} fail={.summary.fail}  {end}' 2>/dev/null)"
