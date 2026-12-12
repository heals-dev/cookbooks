#!/usr/bin/env bash
# Poison message, end to end: runs the playground's poison fault, then checks
# the outcome with real queries. Exits non-zero if heals didn't heal it.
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

status() { kubectl get --raw "/api/v1/namespaces/shop-payments/services/payments:http/proxy/status"; }
stats() { kubectl get --raw /api/v1/namespaces/shop-loadgen/services/loadgen:http/proxy/stats; }

since="$(db_now)"
dead0="$(status | jq '.dead_letters | length')"
say "fault poison (follows the heal until every incident of the fault has closed)"
HEALS_PLAYGROUND_REPORTS=0 "$heals_app/tools/dev/playground.sh" fault poison

say "checks"
fail=0
check() { # description, then the command that must succeed
  local what="$1"
  shift
  if "$@"; then note "ok    $what"; else note "FAIL  $what"; fail=1; fi
}

treated="$(psql_q "select t.state from treatments t join incidents i on i.id = t.incident_id
  where t.patient = 'payments' and t.runbook = 'payments/poison_message'
    and floor(extract(epoch from t.inserted_at)*1000000) > :'since'::bigint
  order by t.inserted_at desc limit 1" since="$since")"
note "payments/poison_message treatment: ${treated:-none}"
check "the treatment at the root (payments) is kept" test "$treated" = kept

others="$(psql_q "select count(*) from treatments where patient <> 'payments'
  and floor(extract(epoch from inserted_at)*1000000) > :'since'::bigint" since="$since")"
check "no other patient was treated (checkout and orders only had dependency incidents)" test "$others" = 0

deps="$(psql_q "select string_agg(patient || ' ' || status, ', ') from incidents
  where source = 'dependency_degraded' and floor(extract(epoch from inserted_at)*1000000) > :'since'::bigint" since="$since")"
note "dependency incidents: ${deps:-none}"

open="$(psql_q "select count(*) from incidents where status = 'open'
  and floor(extract(epoch from inserted_at)*1000000) > :'since'::bigint" since="$since")"
check "every incident of the fault has closed" test "$open" = 0

dead1="$(status | jq '.dead_letters | length')"
note "payments dead_letters: $dead0 before, $dead1 now ($(status | jq -c .dead_letters))"
check "payments' dead_letters holds the poison message" test "$dead1" -gt "$dead0"

rate="$(stats | jq '.window.success_rate')"
note "end to end, last 10 s: $(stats | jq -c '.window | {placed, succeeded, success_rate}')"
check "end-to-end success is back to 100%" test "$rate" = 1

[ "$fail" = 0 ] || die "the outcome is wrong"
say "poison message healed at the root"
