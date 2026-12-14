# The security response, shared by the security recipes (shell-in-a-pod,
# new-egress, security-demo; sourced after lib/common.sh, not run). They need
# the released healer (the playground's default): its approvals API, through
# the heals CLI in the healer's container, and its rpc, which lifts a
# security freeze.
#
# What heals does with a detector's alert (polyglot-shop/healer/policy.json):
# the alert comes with Alertmanager's ingest token, whose principal a
# security rule names, so the incident is a security incident. The patient
# is frozen for auto-heal, and the matching runbook's treatment waits for
# people's approval, with heal-k8s's capture_evidence put first by the
# healer. A forward-only step (quarantine_pod) needs two distinct approvers:
# the playground has two, playground and security (playground.sh's heals
# init).
# shellcheck shell=bash disable=SC2034,SC2154  # lib/common.sh sets heals_state, playground and heals_ingest_port; variables are for the scripts that source this

healer_container=heals-playground-healer-1
approvers_dir="$heals_state/heals/tokens/approvers"
approver=playground

need_release() {
  [ "$(cat "$heals_state/mode" 2>/dev/null)" = release ] ||
    die "the security response needs the released healer (./playground.sh up, without HEALS_FROM_SOURCE): its approvals API and rpc"
  [ "$(docker inspect -f '{{.State.Running}}' "$healer_container" 2>/dev/null)" = true ] ||
    die "the released healer isn't running (./playground.sh up)"
  [ -s "$approvers_dir/playground.token" ] && [ -s "$approvers_dir/security.token" ] ||
    die "no tokens for the approvers playground and security in $approvers_dir: ./playground.sh up again"
}

# Alertmanager's ingest principal, as heals init printed it.
alertmanager_principal() {
  grep -o 'ingest sender alertmanager .* is ingest:[0-9a-f]*' "$heals_state/heals-init.log" 2>/dev/null |
    grep -o 'ingest:[0-9a-f]*$'
}

# heals ARGS...: the heals CLI in the healer's container, against its
# approvals API, as $approver; the token goes in on stdin, never on the
# command line (as `playground.sh doctor` does).
heals() {
  docker exec -i "$healer_container" heals "$@" --token-file /dev/stdin \
    --url https://localhost:7490 --ca /etc/heals/tls/ca.crt <"$approvers_dir/$approver.token"
}

# heals' budget: at most 3 treatments of a patient by one executor that
# acted (counted from approval) in 10 minutes (the healer's :healing
# limits); past that the gate denies the next one (budget), a security
# response too. need_budget PATIENT N: dies, saying until when, unless N
# more fit for heal-k8s now.
need_budget() { # patient n
  local recent="from treatments where patient = :'p' and executor = 'probe:k8s'
    and started_at > (now() at time zone 'utc') - interval '10 minutes'" n over
  n="$(psql_q "select count(*) $recent" p="$1")"
  over=$((n + $2 - 3))
  [ "$over" -gt 0 ] || return 0
  die "heals' budget: heal-k8s treated $1 $n times in the last 10 minutes, and this needs $2 more (3 allowed): run again after $(psql_q "select to_char(started_at + interval '10 minutes', 'HH24:MI:SS') $recent
    order by started_at offset :'k'::int limit 1" p="$1" k=$((over - 1))) UTC"
}

# check WHAT CMD...: runs CMD, prints ok or FAIL, and remembers a failure.
fail=0
check() {
  local what="$1"
  shift
  if "$@"; then note "ok    $what"; else note "FAIL  $what"; fail=1; fi
}

# The newest treatment by RUNBOOK for PATIENT proposed after SINCE (a db_now
# mark), once there is one: id|state|incident. Fails after TIMEOUT_S.
wait_treatment() { # runbook patient since timeout_s
  local row="" end=$((SECONDS + $4))
  while [ $SECONDS -lt $end ]; do
    row="$(psql_q "select t.id, t.state, t.incident_id from treatments t
      where t.runbook = :'r' and t.patient = :'p'
        and floor(extract(epoch from t.inserted_at)*1000000) > :'since'::bigint
      order by t.inserted_at desc limit 1" r="$1" p="$2" since="$3")"
    [ -n "$row" ] && { printf '%s\n' "$row"; return 0; }
    sleep 1
  done
  echo "no treatment by $1 for $2 within $4 s" >&2
  return 1
}

treatment_state() { psql_q "select state from treatments where id = :'id'" id="$1"; }
treatment_security() { psql_q "select coalesce(security, false) from treatments where id = :'id'" id="$1"; }

# Waits until the treatment is in one of STATES (an ERE); prints the state.
wait_state() { # treatment states timeout_s
  local st="" end=$((SECONDS + $3))
  while [ $SECONDS -lt $end ]; do
    st="$(treatment_state "$1")"
    if grep -qxE "$2" <<<"$st"; then printf '%s\n' "$st"; return 0; fi
    sleep 1
  done
  echo "treatment $1 is $st, not $2, after $3 s" >&2
  return 1
}

# The treatment's steps as signed, one line each: "n. remedy params (outcome)".
treatment_steps() {
  psql_q "select s.v->>'remedy', (s.v->'params')::text, coalesce(s.v->>'outcome', '')
      from treatments t, unnest(t.steps) with ordinality s(v, n) where t.id = :'id' order by s.n" id="$1" |
    awk -F'|' '{ printf "%d. %s %s%s\n", NR - 1, $1, $2, ($3 == "" ? "" : "  (" $3 ")") }'
}

first_remedy() {
  psql_q "select t.steps[1]->>'remedy' from treatments t where t.id = :'id'" id="$1"
}

# The security freeze on PATIENT in force: "frozen_at incident", or nothing.
freeze_of() {
  psql_q "select to_char(frozen_at, 'HH24:MI:SS'), substr(incident_id::text, 1, 8) from security_freezes
    where patient = :'p' and lifted_at is null" p="$1" | tr '|' ' '
}
frozen() { [ -n "$(freeze_of "$1")" ]; }

# The pending approval request of a treatment, as an approver sees it in the
# approvals API: "id steps_hash required remaining".
approval_request() { # treatment
  heals approvals --json 2>/dev/null |
    jq -r --arg t "$1" '.approvals[] | select(.treatment_id == $t) | "\(.id) \(.steps_hash) \(.required) \(.remaining)"' | head -1
}

wait_approval_request() { # treatment timeout_s
  local r="" end=$((SECONDS + $2))
  while [ $SECONDS -lt $end ]; do
    r="$(approval_request "$1")"
    [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }
    sleep 1
  done
  return 1
}

# Approves the treatment's request as $approver, with the steps hash the
# API showed: what a person does with `heals show <id>`, then `heals
# approve <id> --steps-hash <hash>`.
approve_treatment() { # treatment reason
  local req id hash out
  req="$(wait_approval_request "$1" 30)" || die "no pending approval request for treatment $1"
  read -r id hash _ <<<"$req"
  out="$(heals approve "$id" --steps-hash "$hash" --reason "$2" --json 2>&1)" ||
    die "heals approve $id as $approver failed: $out"
  note "$approver: heals approve ${id:0:8} --steps-hash ${hash:0:12}... -> $(jq -r '"\(.state), \(.remaining) more needed"' <<<"$out" 2>/dev/null)"
}

# As many of the playground's approvers as the request needs: the on-call
# person, then security (a forward-only step needs both).
approve_needed() { # treatment reason
  local req required
  req="$(wait_approval_request "$1" 30)" || die "no pending approval request for treatment $1"
  read -r _ _ required _ <<<"$req"
  approver=playground approve_treatment "$1" "$2"
  if [ "$required" -ge 2 ]; then approver=security approve_treatment "$1" "$2"; fi
}

deny_treatment() { # treatment reason
  local req id
  req="$(wait_approval_request "$1" 30)" || return 0
  read -r id _ <<<"$req"
  heals deny "$id" --reason "$2" --json >/dev/null || die "heals deny $id failed"
  note "playground: heals deny ${id:0:8} --reason \"$2\""
}

# The evidence a treatment kept, one line per row: "step bytes sha384-prefix
# logs_captured".
evidence_of() {
  psql_q "select e.step, e.bytes, substr(e.sha384, 1, 16),
      coalesce((select string_agg(distinct v::text, ',') from jsonb_path_query(e.data, 'strict $.**.logs_captured') v), '?')
    from treatment_evidence e where e.treatment_id = :'id' order by e.step" id="$1" | tr '|' ' '
}

# The treatment's intent log, one line per entry: "time event detail" (UTC).
intent_of() {
  psql_q "select to_char(l.at, 'HH24:MI:SS.MS'), l.event,
      regexp_replace(case l.event
        when 'apply_intent' then 'step ' || coalesce(l.data->>'step', '?') || ' ' || coalesce(l.data->>'remedy', '')
        when 'applied' then 'step ' || coalesce(l.data->>'step', '?') || ' in ' || coalesce(l.data->>'duration_ms', '?') || ' ms'
        when 'evidence' then 'step ' || coalesce(l.data->>'step', '?') || ': ' || coalesce(l.data->>'bytes', '?') || ' bytes, sha384 ' || substr(coalesce(l.data->>'sha384', ''), 1, 16) || '...'
        when 'proposed' then coalesce(l.data->>'why', '')
        when 'approval' then 'by ' || coalesce(l.data->>'by', '?')
        when 'approved' then 'by ' || coalesce(l.data->>'by', '?')
        when 'denied' then 'by ' || coalesce(l.data->>'by', '?') || ': ' || coalesce(l.data->>'reason', '')
        when 'approval_requested' then 'needs ' || coalesce(l.data->>'required', '?') || ' approval(s)'
        when 'verifying' then 'grace ' || coalesce(l.data->>'grace_ms', '?') || ' ms, settle ' || coalesce(l.data->>'settle_ms', '?') || ' ms'
        when 'kept' then coalesce(l.data->>'verdict', l.data->>'why', '')
        else left(l.data::text, 100) end, '[[:cntrl:]|]', ' ', 'g')
    from intent_log l where l.treatment_id = :'id' order by l.seq" id="$1" | tr '|' ' '
}

# Pods behind the Service (its EndpointSlices' addresses), by name.
service_pods() { # namespace service
  kubectl -n "$1" get endpointslices -l "kubernetes.io/service-name=$2" \
    -o jsonpath='{range .items[*].endpoints[*]}{.targetRef.name}{"\n"}{end}' 2>/dev/null | sort -u
}

not_behind() { ! grep -qx "$3" <<<"$(service_pods "$1" "$2")"; }

# heal-k8s's NetworkPolicies in the namespace: "name isolates", one a line.
heals_policies() { # namespace
  kubectl -n "$1" get networkpolicies -l app.kubernetes.io/managed-by=heal-k8s \
    -o jsonpath='{range .items[*]}{.metadata.name} {.metadata.annotations.heals\.dev/isolates}{"\n"}{end}' 2>/dev/null
}

# Whether a heal-k8s egress policy isolates WORKLOAD (pod/<name> or
# deployment/<name>) in the namespace.
egress_denied() { # namespace workload
  heals_policies "$1" | awk -v w="$2" '$1 ~ /^heals-deny-egress-/ && $2 == w { found = 1 } END { exit !found }'
}

# The load generator's last 10 s: "success_rate placed".
loadgen_window() {
  kubectl get --raw /api/v1/namespaces/shop-loadgen/services/loadgen:http/proxy/stats 2>/dev/null |
    jq -r '.window | "\(.success_rate) \(.placed)"'
}
# The shop serves: every order of the last 10 s went through, and there were some.
shop_serving() {
  local rate placed
  read -r rate placed <<<"$(loadgen_window)"
  [ "${placed:-0}" -gt 0 ] && [ "$rate" = 1 ]
}

# The shop serves again within 30 s (a rollout swaps pods: an order may
# fail meanwhile): prints how long it took and the lowest rate seen.
wait_serving() {
  local start=$SECONDS low=1 rate placed
  while [ $((SECONDS - start)) -lt 30 ]; do
    read -r rate placed <<<"$(loadgen_window)"
    if [ "${placed:-0}" -gt 0 ]; then
      low="$(awk -v a="$low" -v b="$rate" 'BEGIN { print (b < a ? b : a) }')"
      if [ "$rate" = 1 ]; then
        echo "100% within $((SECONDS - start)) s (lowest 10 s window seen $(awk -v l="$low" 'BEGIN { printf "%d%%", l * 100 }'))"
        return 0
      fi
    fi
    sleep 2
  done
  echo "not back to 100% in 30 s (lowest $(awk -v l="$low" 'BEGIN { printf "%d%%", l * 100 }'))"
  return 1
}

# The healer's address as heal-k8s keeps it open ("ip port"), from the
# heals-healer ConfigMap playground.sh made.
healer_kept() {
  kubectl -n heals get configmap heals-healer -o jsonpath='{.data.keep_egress}' | sed -E 's#/32:([0-9]+)/TCP#\ \1#'
}

# connect_from NS POD HOST PORT: a TCP connection from the pod's app
# container, by its own python (payments) or busybox (an ephemeral
# container elsewhere), 3 s; prints connected or blocked.
connect_from() {
  if kubectl -n "$1" exec "$2" -c app -- python3 -c "import socket; socket.create_connection(('$3', $4), 3)" >/dev/null 2>&1; then
    echo connected
  else
    echo blocked
  fi
}

# wait_blocked NS POD HOST PORT: a network plugin takes a while to enforce
# a new NetworkPolicy (Cilium: a pod whose labels change gets a new
# identity, then its policy is regenerated; seen from 3 s to over 20 s):
# tries for up to 120 s, and prints after how long a new connection was
# refused (each try that gets no answer takes 3 s).
wait_blocked() {
  local start=$SECONDS
  while [ $((SECONDS - start)) -lt 120 ]; do
    if [ "$(connect_from "$@")" = blocked ]; then
      echo "blocked (within $((SECONDS - start)) s)"
      return 0
    fi
    sleep 1
  done
  echo "still connects after 120 s"
  return 1
}

# Hubble's verdicts for flows from the namespace to IP in the last 10
# minutes, from Cilium's agent: "FORWARDED n, DROPPED n".
hubble_verdicts() { # namespace ip
  kubectl -n kube-system exec ds/cilium -c cilium-agent -- \
    hubble observe --from-namespace "$1" --to-ip "$2" --since 10m -o json 2>/dev/null |
    jq -rs '[.[] | .flow.verdict] | group_by(.) | map("\(.[0]) \(length)") | join(", ")'
}

# Undoes what the response left for a person to undo, once the forensics
# are done: deletes heal-k8s's egress and isolation policies in the
# patient's namespace (as their undo would), deletes the quarantined pods
# (their ReplicaSet replaced them already), and lifts the patient's
# security freeze, by name (./playground.sh lift <patient>).
undo_response() { # patient
  local ns="shop-$1" p
  for p in $(kubectl -n "$ns" get networkpolicies -l app.kubernetes.io/managed-by=heal-k8s -o name 2>/dev/null); do
    kubectl -n "$ns" delete "$p" --wait=false >/dev/null && note "deleted $ns $p"
  done
  for p in $(kubectl -n "$ns" get pods -l heals.dev/quarantined -o name 2>/dev/null); do
    kubectl -n "$ns" delete "$p" --timeout=60s >/dev/null && note "deleted the quarantined $ns $p"
  done
  "$playground" lift "$1"
}

# ------------------------------------------------- the response to a shell

# shell_response RUNBOOK INCIDENT_SOURCE CHECK: the response to a shell in a
# payments pod, from the detector whose alert is INCIDENT_SOURCE, checked
# end to end: the security incident, the freeze, the treatment waiting for
# approval with evidence first, the approvals, evidence kept, the pod denied
# egress and out of its Service while it keeps running, the shop serving,
# and the freeze still in force. If another detector's treatment contained
# the pod already, this one is denied as a duplicate instead.
shell_response() { # runbook source mark
  local runbook="$1" source_name="$2" since="$3" row id kind source subject severity status signals opener t inc pod
  say "waiting for heals' incident: patient payments, source $source_name"
  row="$(wait_incident payments "$source_name" "$since" 240)" || die "no incident"
  IFS='|' read -r id kind source subject severity status signals opener <<<"$row"
  note "incident ${id:0:8}: $kind $source $subject ($severity), opened by $opener"
  check "opened by Alertmanager's ingest token ($(alertmanager_principal))" test "$opener" = "$(alertmanager_principal)"
  pod="${subject#pod/}"

  say "heals: a security incident, auto-heal frozen, a treatment waiting for approval"
  row="$(wait_treatment "$runbook" payments "$since" 60)" || die "no treatment by $runbook"
  IFS='|' read -r t _ inc <<<"$row"
  note "treatment ${t:0:8} ($runbook) for incident ${inc:0:8}: $(treatment_state "$t")"
  treatment_steps "$t" | sed 's/^/      /'
  check "the treatment is a security one" test "$(treatment_security "$t")" = t
  check "it waits for approval" test "$(treatment_state "$t")" = awaiting_approval
  check "evidence comes first (capture_evidence)" test "$(first_remedy "$t")" = capture_evidence
  check "payments is frozen for auto-heal ($(freeze_of payments))" frozen payments

  if ! kubectl -n shop-payments get pod "$pod" >/dev/null 2>&1 ||
    [ -n "$(kubectl -n shop-payments get pod "$pod" -o jsonpath='{.metadata.labels.heals\.dev/quarantined}')" ]; then
    say "pod/$pod is contained already (another detector's treatment): this one is a duplicate"
    deny_treatment "$t" "duplicate: pod/$pod is contained already"
    check "the duplicate is denied" test "$(wait_state "$t" 'denied|cancelled|void' 30)" != ""
    return
  fi

  # Two replicas, so the shop keeps serving while one pod is quarantined
  # (the ReplicaSet replaces it, but that takes a few seconds).
  if [ "$(kubectl -n shop-payments get deploy payments -o jsonpath='{.spec.replicas}')" -lt 2 ]; then
    kubectl -n shop-payments scale deploy/payments --replicas=2 >/dev/null
    kubectl -n shop-payments rollout status deploy/payments --timeout=90s >/dev/null
    note "payments scaled to 2 replicas, so it keeps serving while one is quarantined"
  fi

  need_budget payments 1
  say "approval (the heals CLI in the healer's container; quarantine is forward-only: two people)"
  approve_needed "$t" "shell in pod/$pod: contain it"
  wait_state "$t" 'verifying|kept' 60 >/dev/null || die "the treatment didn't apply ($(treatment_state "$t"))"
  intent_of "$t" | sed 's/^/      /'

  say "what heals did"
  local ev ip port
  ev="$(evidence_of "$t")"
  note "evidence: ${ev:-none} (step bytes sha384 logs_captured)"
  check "evidence was captured before anything changed" test -n "$ev"
  check "the evidence holds the containers' last log lines (--evidence-logs)" grep -q ' true$' <<<"$ev"
  check "the pod's egress is denied (NetworkPolicy $(heals_policies shop-payments | awk -v w="pod/$pod" '$2 == w { print $1 }'))" \
    egress_denied shop-payments "pod/$pod"
  check "pod/$pod is quarantined (heals.dev/quarantined label)" \
    test -n "$(kubectl -n shop-payments get pod "$pod" -o jsonpath='{.metadata.labels.heals\.dev/quarantined}')"
  check "pod/$pod is out of the payments Service" not_behind shop-payments payments "$pod"
  check "pod/$pod keeps running, for forensics" \
    test "$(kubectl -n shop-payments get pod "$pod" -o jsonpath='{.status.phase}')" = Running
  read -r ip port <<<"$(healer_kept)"
  local blocked
  blocked="$(wait_blocked shop-payments "$pod" "$ip" "$heals_ingest_port")"
  check "from it, any other address is blocked: the healer's ingest $ip:$heals_ingest_port $blocked" \
    grep -q '^blocked' <<<"$blocked"
  check "from it, the healer's probe link ($ip:$port) stays open (heal-k8s keeps it)" \
    test "$(connect_from shop-payments "$pod" "$ip" "$port")" = connected
  note "payments Service: $(service_pods shop-payments payments | paste -sd ' ' -)"
  sleep 5
  check "the shop serves: e2e $(loadgen_window | awk '{ printf "%d%% of %d orders", $1 * 100, $2 }') in the last 10 s" shop_serving

  say "the verdict, after the settle window (kept: containment stays, whatever the verdict)"
  check "the treatment is kept" test "$(wait_state "$t" 'kept|failed|rolled_back|interrupted|rollback_failed' 90)" = kept
  check "payments is still frozen: only a person lifts it" frozen payments
}

# ---------------------------------------- the response to a new destination

# egress_response PATIENT TARGET MARK: the response to PATIENT's new
# outbound destination TARGET, from Hubble's alert, checked end to end: the
# security incident, the freeze, <patient>/new_egress waiting for approval
# with evidence first, the approval, evidence kept, the deployment's egress
# denied, TARGET blocked (and Hubble's verdict DROPPED), the shop serving,
# and the freeze still in force.
egress_response() { # patient target mark
  local p="$1" target="$2" since="$3" ns="shop-$1" row id kind source subject severity opener t inc pod
  say "waiting for heals' incident: patient $p, source HubbleNewEgress (scrape, rule, Alertmanager: up to 4 minutes)"
  row="$(wait_incident "$p" HubbleNewEgress "$since" 240)" || die "no incident"
  IFS='|' read -r id kind source subject severity _ _ opener <<<"$row"
  note "incident ${id:0:8}: $kind $source $subject ($severity), opened by $opener"
  check "opened by Alertmanager's ingest token ($(alertmanager_principal))" test "$opener" = "$(alertmanager_principal)"

  say "heals: a security incident, auto-heal frozen, a treatment waiting for approval"
  row="$(wait_treatment "$p/new_egress" "$p" "$since" 60)" || die "no treatment by $p/new_egress"
  IFS='|' read -r t _ inc <<<"$row"
  note "treatment ${t:0:8} ($p/new_egress) for incident ${inc:0:8}: $(treatment_state "$t")"
  treatment_steps "$t" | sed 's/^/      /'
  check "the treatment is a security one" test "$(treatment_security "$t")" = t
  check "it waits for approval" test "$(treatment_state "$t")" = awaiting_approval
  check "evidence comes first (capture_evidence)" test "$(first_remedy "$t")" = capture_evidence
  check "$p is frozen for auto-heal ($(freeze_of "$p"))" frozen "$p"

  need_budget "$p" 1
  say "approval (the heals CLI in the healer's container; deny_egress is reversible: one person)"
  approve_needed "$t" "new destination $subject from $p: deny its egress"
  wait_state "$t" 'verifying|kept' 60 >/dev/null || die "the treatment didn't apply ($(treatment_state "$t"))"
  intent_of "$t" | sed 's/^/      /'

  say "what heals did"
  local ev
  ev="$(evidence_of "$t")"
  note "evidence: ${ev:-none} (step bytes sha384 logs_captured)"
  check "evidence was captured before anything changed" test -n "$ev"
  check "deployment/$p's egress is denied (NetworkPolicy $(heals_policies "$ns" | awk -v w="deployment/$p" '$2 == w { print $1 }'))" \
    egress_denied "$ns" "deployment/$p"
  pod="$(kubectl -n "$ns" get pods -l "app=$p" -o jsonpath='{.items[0].metadata.name}')"
  sleep 3
  local got
  got="$(fetch_from "$ns" "$pod" "$target")"
  check "$pod -> http://$target/ again: $got" test "$got" = "no answer"
  note "Hubble, $ns -> $target in the last 10 minutes: $(hubble_verdicts "$ns" "$target")"
  check "Hubble saw the new attempt dropped" grep -q DROPPED <<<"$(hubble_verdicts "$ns" "$target")"
  check "the shop serves: e2e $(loadgen_window | awk '{ printf "%d%% of %d orders", $1 * 100, $2 }') in the last 10 s" shop_serving

  say "the verdict, after the settle window (kept: containment stays, whatever the verdict)"
  check "the treatment is kept" test "$(wait_state "$t" 'kept|failed|rolled_back|interrupted|rollback_failed' 90)" = kept
  check "the shop still serves after it: $(loadgen_window | awk '{ printf "%d%%", $1 * 100 }')" shop_serving
  check "$p is still frozen: only a person lifts it" frozen "$p"
}
