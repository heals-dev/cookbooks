#!/usr/bin/env bash
# The response to break.sh's privileged checkout revision, from Kyverno's
# alert (source KyvernoPrivilegedContainer, through Prometheus and
# Alertmanager's ingest token), checked end to end: a security incident,
# checkout frozen for auto-heal, checkout/privileged_deploy's rollback
# waiting for approval with capture_evidence first; approved with the heals
# CLI (a rollback is reversible: one person); then evidence kept, checkout
# back on a revision without privileged, the shop serving, the treatment
# kept and checkout still frozen. At the end, the freeze is lifted
# (./playground.sh lift checkout; KEEP=1 leaves it).
#
# Looks only at signals after break.sh ran (or within the last WINDOW
# minutes, default 5); waits up to 4 minutes for the alert (a Prometheus
# scrape, a rule evaluation and Alertmanager's group_wait).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl jq
need_release
need_budget checkout 1
since="$(since_break privileged-deploy)"
privileged() {
  kubectl -n shop-checkout get deploy checkout -o jsonpath='{.spec.template.spec.containers[0].securityContext.privileged}'
}
revision() {
  kubectl -n shop-checkout get deploy checkout -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}'
}

say "waiting for heals' incident: patient checkout, source KyvernoPrivilegedContainer"
row="$(wait_incident checkout KyvernoPrivilegedContainer "$since" 240)" || die "no incident"
IFS='|' read -r id kind source subject severity _ _ opener <<<"$row"
note "incident ${id:0:8}: $kind $source $subject ($severity), opened by $opener"
check "opened by Alertmanager's ingest token ($(alertmanager_principal))" test "$opener" = "$(alertmanager_principal)"

say "heals: a security incident, auto-heal frozen, a rollback waiting for approval"
row="$(wait_treatment checkout/privileged_deploy checkout "$since" 60)" || die "no treatment by checkout/privileged_deploy"
IFS='|' read -r t _ inc <<<"$row"
note "treatment ${t:0:8} (checkout/privileged_deploy) for incident ${inc:0:8}: $(treatment_state "$t")"
treatment_steps "$t" | sed 's/^/      /'
check "the treatment is a security one" test "$(treatment_security "$t")" = t
check "it waits for approval" test "$(treatment_state "$t")" = awaiting_approval
check "evidence comes first (capture_evidence)" test "$(first_remedy "$t")" = capture_evidence
check "checkout is frozen for auto-heal ($(freeze_of checkout))" frozen checkout
rev0="$(revision)"
note "now: revision $rev0, privileged=$(privileged)"

say "approval (the heals CLI in the healer's container)"
approve_needed "$t" "privileged checkout revision: roll it back"
wait_state "$t" 'verifying|kept' 90 >/dev/null || die "the rollback didn't apply ($(treatment_state "$t"))"
intent_of "$t" | sed 's/^/      /'

say "what heals did"
ev="$(evidence_of "$t")"
note "evidence: ${ev:-none} (step bytes sha384 logs_captured)"
check "evidence was captured before anything changed" test -n "$ev"
kubectl -n shop-checkout rollout status deploy/checkout --timeout=120s >/dev/null
note "now: revision $(revision), privileged=$(privileged)"
check "checkout's template is no longer privileged" test -z "$(privileged)"
check "the rollback is a new revision (past $rev0)" test "$(revision)" -gt "$rev0"
serving="$(wait_serving)"
check "the shop serves: e2e $serving" grep -q '^100%' <<<"$serving"

say "the verdict, after the settle window"
check "the treatment is kept" test "$(wait_state "$t" 'kept|failed|rolled_back|interrupted|rollback_failed' 90)" = kept
check "checkout is still frozen: only a person lifts it" frozen checkout
if [ "${KEEP:-0}" != 1 ]; then
  say "lift checkout's freeze (KEEP=1 skips it)"
  "$playground" lift checkout
fi
[ "$fail" = 0 ] || die "a check failed (above)"
say "ok: Kyverno -> Prometheus -> Alertmanager -> heals: security incident, approved, evidence, rolled back, shop serving"
