#!/usr/bin/env bash
# Bad deploy, end to end: runs the playground's bad_deploy fault (a checkout
# revision that panics 3 s after start), then checks that heal-k8s rolled it
# back. Exits non-zero if the outcome is wrong.
#
# Needs the playground up (tools/dev/playground.sh up in heals-dev/app;
# HEALS_APP points at that checkout, default ../app next to this repo).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl docker jq
need_playground
[ "$CLUSTER" = kind ] || die "the playground's faults run on its kind cluster only (see clusters/k3s.md)"

deploy() { kubectl -n shop-checkout get deploy checkout -o json; }
release() { deploy | jq -r '.spec.template.spec.containers[0].env[] | select(.name == "RELEASE") | .value'; }
fault_env() { deploy | jq -r '[.spec.template.spec.containers[0].env[] | select(.name == "FAULT") | .value][0] // ""'; }
revision() { deploy | jq -r '.metadata.annotations["deployment.kubernetes.io/revision"]'; }
image() { deploy | jq -r '.spec.template.spec.containers[0].image'; }

# rollback_rollout first checks that no heal-k8s isolation holds the
# deployment, which lists the namespace's NetworkPolicies. Without that
# permission heal-k8s refuses the step (rejected:invalid_params) and the
# rollback never happens.
if [ "$(kubectl auth can-i list networkpolicies.networking.k8s.io -n shop-checkout \
  --as system:serviceaccount:heals:heal-k8s 2>/dev/null)" != yes ]; then
  die "heal-k8s may not list NetworkPolicies in shop-checkout, so rollback_rollout is refused (invalid_params).
  This recipe needs heals-dev/app at or after 0fbb814 (the playground's heal-k8s-act role reads
  NetworkPolicies): update app, then tools/dev/playground.sh up again."
fi

since="$(db_now)"
rel0="$(release)" rev0="$(revision)" img0="$(image)"
note "before: revision $rev0, RELEASE=$rel0, image $img0"
[ -z "$(fault_env)" ] || die "checkout already runs with FAULT set: roll it back first"

say "fault bad_deploy (follows the heal until every incident of the fault has closed)"
HEALS_PLAYGROUND_REPORTS=0 "$heals_app/tools/dev/playground.sh" fault bad_deploy

say "checks"
fail=0
check() {
  local what="$1"
  shift
  if "$@"; then note "ok    $what"; else note "FAIL  $what"; fail=1; fi
}

treated="$(psql_q "select state || ' ' || coalesce(executor, '') from treatments
  where patient = 'checkout' and runbook = 'checkout/crash_loop_after_deploy'
    and floor(extract(epoch from inserted_at)*1000000) > :'since'::bigint
  order by inserted_at desc limit 1" since="$since")"
note "checkout/crash_loop_after_deploy treatment: ${treated:-none}"
check "the rollback treatment is kept" test "${treated%% *}" = kept
check "heal-k8s carried it out (executor probe:k8s)" test "${treated#* }" = probe:k8s

rel1="$(release)" rev1="$(revision)" img1="$(image)"
note "after: revision $rev1, RELEASE=$rel1, FAULT=$(fault_env), image $img1"
# A rollback is a new revision number with the old template.
check "RELEASE is back to $rel0" test "$rel1" = "$rel0"
check "FAULT is gone from the template" test -z "$(fault_env)"
check "the image is the one before" test "$img1" = "$img0"
check "the rollback made a new revision (past $rev0 and the bad one)" test "$rev1" -gt $((rev0 + 1))
kubectl -n shop-checkout rollout status deploy/checkout --timeout=60s >/dev/null
check "checkout is rolled out and available" test "$(deploy | jq '.status.availableReplicas // 0')" -ge 1

rate="$(kubectl get --raw /api/v1/namespaces/shop-loadgen/services/loadgen:http/proxy/stats | jq '.window.success_rate')"
check "end-to-end success is back to 100% (now $rate)" test "$rate" = 1

[ "$fail" = 0 ] || die "the outcome is wrong"
say "bad deploy rolled back"
