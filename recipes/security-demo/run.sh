#!/usr/bin/env bash
# The security demo, in one run, for a recording: someone opens a shell in a
# payments pod and calls out from it to an address payments never used.
# Three detectors see it, each on its own path to heals:
#
#   Falco      the shell starts (with a terminal)    Falcosidekick -> Alertmanager
#   Tetragon   the shell runs a program              Prometheus -> Alertmanager
#   Hubble     payments sends to a new destination   Prometheus -> Alertmanager
#
# heals makes each a security incident (Alertmanager's ingest token is a
# security sender in polyglot-shop/healer/policy.json), freezes payments for
# auto-heal, and proposes the policy's response, which waits for people:
# capture evidence, deny the pod's egress and take it out of its Service
# (security/shell_in_pod: two approvers, quarantine is forward-only), then
# deny payments' egress (payments/new_egress). The run approves them with
# the heals CLI, as the playground's two approvers, denies the duplicate
# from the second detector, shows what changed, that the shop kept serving,
# and a timeline from heals' database. payments stays frozen at the end:
# only a person lifts it (./run.sh cleanup does, and undoes the rest).
#
#   recipes/security-demo/run.sh            the demo
#   recipes/security-demo/run.sh cleanup    undo the containment, lift the freeze
#
# Needs the playground up from the release on a cluster with Cilium
# (recipes/new-egress/cluster.sh), and the detectors installed:
# recipes/shell-in-a-pod/install.sh, install-tetragon.sh and
# recipes/new-egress/install.sh. TARGET (default 1.0.0.1) is the outside
# address: a destination is new for 30 minutes after payments first uses
# it, so pick another for a second run within that time. PACE (default 2)
# is the pause in seconds between steps, for the viewer.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl jq script
need_release
ns=shop-payments

if [ "${1:-}" = cleanup ]; then
  say "cleanup: what only a person undoes"
  # A response still waiting (a detector that fired late) is answered first.
  for t in $(heals approvals --json | jq -r '.approvals[] | select(.patient == "payments") | .treatment_id'); do
    deny_treatment "$t" "demo over"
  done
  undo_response payments
  kubectl -n "$ns" scale deploy/payments --replicas=1 >/dev/null
  note "payments scaled back to 1 replica"
  exit 0
fi

target="${TARGET:-1.0.0.1}"
pace() { sleep "${PACE:-2}"; }
start=$SECONDS
at() { printf '+%3ds' $((SECONDS - start)); }
e2e_line() { loadgen_window | awk '{ printf "e2e last 10 s: %d orders, %d%% ok", $2, $1 * 100 }'; }

[ -z "$(freeze_of payments)" ] || die "payments is frozen from an earlier run: $0 cleanup first"
[ -z "$(heals_policies "$ns")" ] || die "heal-k8s policies in $ns from an earlier run: $0 cleanup first"
need_budget payments 2

say "the shop, before"
if [ "$(kubectl -n "$ns" get deploy payments -o jsonpath='{.spec.replicas}')" -lt 2 ]; then
  kubectl -n "$ns" scale deploy/payments --replicas=2 >/dev/null
  kubectl -n "$ns" rollout status deploy/payments --timeout=90s >/dev/null
fi
kubectl -n "$ns" get pods -l heals.dev/patient=payments --no-headers | awk '{ printf "    %s  %s\n", $1, $3 }'
note "payments Service -> $(service_pods "$ns" payments | paste -sd ' ' -)"
note "$(e2e_line)"
note "security freezes: none; heal-k8s policies: none"
pace

# The newest pod: an older one may still have a detector's alert firing
# from an earlier run (Tetragon's fires for 10 minutes), which heals takes
# only once.
pod="$(kubectl -n "$ns" get pods -l app=payments --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')"
since="$(db_now)"
start=$SECONDS
say "$(at)  the attack: a shell in $pod, and a call out to $target"
note "kubectl -n $ns exec -it $pod -- sh"
# script(1) gives kubectl a terminal, as a person's shell has (Falco's rule
# asks for one). The shell runs id, then python3 (the image's only
# client) fetches http://$target/.
script -q /dev/null kubectl -n "$ns" exec -it "$pod" -- sh -c \
  "echo '\$ id'; id; echo '\$ python3 -c \"urlopen(\\\"http://$target/\\\")\"'; python3 -c \"
import urllib.request, urllib.error
try:
    print('HTTP', urllib.request.urlopen('http://$target/', timeout=5).status)
except urllib.error.HTTPError as e:
    print('HTTP', e.code)
except Exception as e:
    print('no answer:', type(e).__name__)\"" </dev/null 2>&1 | tr -d '\r\004' | sed 's/\^D//g; s/^/      /'
pace

say "$(at)  the detectors -> Alertmanager -> heals"
seen_falco="" seen_tetragon="" seen_hubble=""
end=$((SECONDS + 240))
while [ $SECONDS -lt $end ]; do
  for d in falco tetragon hubble; do
    var="seen_$d"
    [ -z "${!var}" ] || continue
    case $d in
      falco) src="heals shell in a patient pod" ;;
      tetragon) src=TetragonShellExec ;;
      hubble) src=HubbleNewEgress ;;
    esac
    row="$(psql_q "select substr(i.id::text, 1, 8), coalesce(i.subject, '') from incidents i
      where i.patient = 'payments' and i.source = :'s' and exists (select 1 from signal_events e
        where e.incident_id = i.id and floor(extract(epoch from e.received_at)*1000000) > :'since'::bigint)
      order by i.inserted_at desc limit 1" s="$src" since="$since")"
    if [ -n "$row" ]; then
      printf -v "$var" '%s' "$row"
      printf '    %s  %-9s incident %s: %s %s\n' "$(at)" "$d" "${row%%|*}" "$src" "${row#*|}"
    fi
  done
  [ -n "$seen_falco" ] && [ -n "$seen_hubble" ] && [ -n "$seen_tetragon" ] && break
  # Tetragon's alert comes after a scrape and a rule evaluation: give it a
  # minute after the other two, not more.
  if [ -n "$seen_falco" ] && [ -n "$seen_hubble" ] && [ $((end - SECONDS)) -gt 60 ]; then end=$((SECONDS + 60)); fi
  sleep 1
done
[ -n "$seen_falco" ] || die "no incident from Falco (recipes/shell-in-a-pod/install.sh)"
[ -n "$seen_hubble" ] || die "no incident from Hubble (recipes/new-egress/install.sh; a new TARGET?)"
[ -n "$seen_tetragon" ] || note "(no new incident from Tetragon: is it installed (recipes/shell-in-a-pod/install-tetragon.sh), or its alert for this pod still firing from an earlier run?)"
pace

say "$(at)  heals: security incidents, payments frozen, responses waiting for people"
note "payments frozen for auto-heal since $(freeze_of payments | awk '{ print $1 " UTC, by incident " $2 }')"
shell_t="$(wait_treatment security/shell_in_pod payments "$since" 30 | cut -d'|' -f1)"
egress_t="$(wait_treatment payments/new_egress payments "$since" 30 | cut -d'|' -f1)"
tetragon_t=""
[ -z "$seen_tetragon" ] || tetragon_t="$(wait_treatment security/shell_in_pod_tetragon payments "$since" 30 | cut -d'|' -f1)"
note "heals approvals (as the playground approver):"
heals approvals 2>&1 | sed 's/^/      /'
pace

say "$(at)  contain the pod: evidence, deny its egress, out of its Service (two people approve)"
treatment_steps "$shell_t" | sed 's/^/      /'
approve_needed "$shell_t" "shell in $pod: contain it"
wait_state "$shell_t" 'verifying|kept' 60 >/dev/null || die "the response didn't apply ($(treatment_state "$shell_t"))"
intent_of "$shell_t" | grep -E 'evidence|applied|approved' | sed 's/^/      /'
kubectl -n "$ns" get pods -l heals.dev/patient=payments --no-headers \
  -o custom-columns='N:.metadata.name,S:.status.phase,Q:.metadata.labels.heals\.dev/quarantined' |
  awk '{ printf "    %s  %s%s\n", $1, $2, ($3 == "<none>" ? "" : "  quarantined " $3) }'
note "payments Service -> $(service_pods "$ns" payments | paste -sd ' ' -)"
note "from $pod: $target $(wait_blocked "$ns" "$pod" "$target" 80)"
note "$(e2e_line)"
if [ -n "$tetragon_t" ]; then
  note "Tetragon's response is for the same pod, contained now:"
  deny_treatment "$tetragon_t" "duplicate: $pod is contained already"
fi
pace

# One treatment of a patient at a time: heals checks payments' health
# through the settle window before it applies the next (an approval before
# then is refused, busy).
say "$(at)  heals verifies payments' health after the containment (10 s grace, 30 s settle)"
note "${shell_t:0:8} security/shell_in_pod: $(wait_state "$shell_t" 'kept|failed|rolled_back|interrupted|rollback_failed' 90 || true)"
note "$(e2e_line)"
pace

say "$(at)  deny payments' egress: no new destination from any payments pod (one person approves)"
treatment_steps "$egress_t" | sed 's/^/      /'
approve_needed "$egress_t" "payments called $target: deny its egress"
wait_state "$egress_t" 'verifying|kept' 60 >/dev/null || die "the response didn't apply ($(treatment_state "$egress_t"))"
intent_of "$egress_t" | grep -E 'evidence|applied|approved' | sed 's/^/      /'
fresh="$(service_pods "$ns" payments | head -1)"
note "from $fresh (serving): $target $(wait_blocked "$ns" "$fresh" "$target" 80)"
# Another response still waiting for payments (an older alert of the same
# kind) is covered now.
for t in $(heals approvals --json | jq -r '.approvals[] | select(.patient == "payments") | .treatment_id'); do
  deny_treatment "$t" "covered: payments' egress is denied"
done
pace

say "$(at)  what changed"
kubectl -n "$ns" get pods -l heals.dev/patient=payments --no-headers \
  -o custom-columns='N:.metadata.name,S:.status.phase,Q:.metadata.labels.heals\.dev/quarantined' |
  awk '{ printf "    %s  %s%s\n", $1, $2, ($3 == "<none>" ? "" : "  quarantined " $3) }'
note "payments Service -> $(service_pods "$ns" payments | paste -sd ' ' -)"
heals_policies "$ns" | awk '{ printf "    NetworkPolicy %s  denies the egress of %s\n", $1, $2 }'
note "Hubble, $ns -> $target (recent flows): $(hubble_verdicts "$ns" "$target")"
note "$(e2e_line)"
pace

say "$(at)  the verdict (kept: containment stays whatever the verdict, until a person lifts it)"
note "${egress_t:0:8} payments/new_egress: $(wait_state "$egress_t" 'kept|failed|rolled_back|interrupted|rollback_failed' 90 || true)"
note "$(e2e_line)"

say "timeline (heals' database; + seconds since the attack)"
psql_q "with ev as (
    select i.inserted_at as at, 'incident ' || substr(i.id::text, 1, 8) || ' opened: ' || i.source || ' (from ' || coalesce(i.opener, '?') || ')' as what
      from incidents i where i.patient = 'payments' and i.signal_count > 0
        and floor(extract(epoch from i.inserted_at)*1000000) > :'since'::bigint
    union all
    select l.at, case l.event
        when 'security_freeze' then 'payments frozen for auto-heal (security)'
        else coalesce(t.runbook, '') || ': ' || l.event || coalesce(' ' || case l.event
          when 'apply_intent' then 'step ' || (l.data->>'step') || ' ' || (l.data->>'remedy')
          when 'applied' then 'step ' || (l.data->>'step') || ' in ' || (l.data->>'duration_ms') || ' ms'
          when 'evidence' then (l.data->>'bytes') || ' bytes, sha384 ' || substr(l.data->>'sha384', 1, 12) || '...'
          when 'approval' then 'by ' || (l.data->>'by')
          when 'denied' then 'by ' || (l.data->>'by')
          when 'proposed' then '(' || (l.data->>'why') || ')'
          else null end, '') end
      from intent_log l left join treatments t on t.id = l.treatment_id
      where floor(extract(epoch from l.at)*1000000) > :'since'::bigint
        and (t.patient = 'payments' or (l.event = 'security_freeze' and l.data->>'patient' = 'payments'))
        and l.event not in ('approval_requested', 'apply_intent')
  )
  select to_char(extract(epoch from at) - :'since'::bigint / 1000000.0, 'FM990.0'), regexp_replace(what, '[[:cntrl:]|]', ' ', 'g')
  from ev order by at" since="$since" | awk -F'|' '{ printf "    +%6ss  %s\n", $1, $2 }'

say "payments is still frozen: only a person lifts it"
note "$(freeze_of payments | awk '{ print "frozen since " $1 " UTC" }')"
note "lift it, delete the policies and the quarantined pod: $0 cleanup"
note "(or only the freeze: ./playground.sh lift payments)"
