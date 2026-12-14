# Shared by the recipes' scripts (sourced, not run). It talks to the heals
# playground (playground.sh, next to this lib/): its cluster, its healer on
# this machine and the healer's database: the released healer's Postgres
# container (heals-playground-db-1, database heals), or with a playground
# from source (HEALS_FROM_SOURCE=1) heals-dev/app's dev Postgres (database
# heals_playground). playground.sh's `up` records which in $heals_state/mode.
# shellcheck shell=bash disable=SC2034  # variables are for the scripts that source this

cookbooks="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
playground="$cookbooks/playground.sh"
heals_state="${HEALS_PLAYGROUND_STATE:-$HOME/.cache/heals-playground}"
heals_ingest_port="${HEALS_PLAYGROUND_INGEST_PORT:-17480}"
if [ "$(cat "$heals_state/mode" 2>/dev/null)" = source ]; then
  heals_pg="${HEALS_PG_CONTAINER:-heals-dev-postgres-1}"
  heals_db="${HEALS_DB:-heals_playground}"
else
  heals_pg="${HEALS_PG_CONTAINER:-heals-playground-db-1}"
  heals_db="${HEALS_DB:-heals}"
fi
cluster=heals-playground

# CLUSTER=kind (default): the playground's kind cluster on Docker Desktop,
# with its own kubeconfig. CLUSTER=k3s: an existing k3s cluster, by the
# current kubeconfig context (KUBECONFIG as you set it); see clusters/k3s.md.
export CLUSTER="${CLUSTER:-kind}"
case "$CLUSTER" in
  kind) export KUBECONFIG="${HEALS_PLAYGROUND_KUBECONFIG:-$HOME/.kube/heals-playground}" ;;
  k3s) : ;;
  *) printf 'CLUSTER must be kind or k3s, not %s\n' "$CLUSTER" >&2; exit 2 ;;
esac
# How pods reach the healer on this machine: Docker Desktop's name under
# kind; under Lima or Colima the host is 192.168.5.2 (host.lima.internal in
# the VM, but pods resolve through CoreDNS, which doesn't know that name).
if [ "$CLUSTER" = kind ]; then
  heals_host="${HEALS_HOST:-host.docker.internal}"
else
  heals_host="${HEALS_HOST:-192.168.5.2}"
fi

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf '%s: %s\n' "$(basename "$0")" "$*" >&2; exit 1; }

need() {
  local missing=()
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "missing: ${missing[*]}"
}

# The playground must be up: its cluster, and its healer with an ingest token
# and the CA its certificate is from.
need_playground() {
  if [ "$CLUSTER" = kind ]; then
    grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)" || die "no kind cluster $cluster: run ./playground.sh up"
  else
    kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kubeletVersion}' 2>/dev/null | grep -q k3s ||
      die "CLUSTER=k3s but the current kubeconfig context isn't a k3s cluster"
  fi
  [ -s "$heals_state/ingest.token" ] || die "no ingest token in $heals_state: is the playground's healer running?"
  [ -s "$heals_state/ca.crt" ] || die "no CA in $heals_state: run ./playground.sh up again"
  docker ps --format '{{.Names}}' | grep -qx "$heals_pg" || die "the healer's Postgres ($heals_pg) isn't running"
}

# psql_q SQL [name=value ...]: values only ever as :'name' literals.
psql_q() {
  local sql="$1" vars=()
  shift
  for v in "$@"; do vars+=(-v "$v"); done
  docker exec -i "$heals_pg" psql -U heals -d "$heals_db" -X -q -At -F '|' -v ON_ERROR_STOP=1 ${vars[@]+"${vars[@]}"} <<<"$sql"
}

# The healer's clock mark (microseconds), to look only at what comes after.
db_now() { psql_q "select floor(extract(epoch from now() at time zone 'utc')*1000000)::bigint"; }

# A recipe's break.sh records when it broke things (mark_break NAME), and its
# check.sh looks only at signals heals received after that (since_break NAME),
# so an earlier run's incident never passes for this one. Without a mark,
# the last WINDOW minutes (default 5).
mark_break() { db_now >"$heals_state/break-$1.mark"; }
since_break() {
  local m
  m="$(cat "$heals_state/break-$1.mark" 2>/dev/null || true)"
  case "$m" in '' | *[!0-9]*) echo $(( $(db_now) - ${WINDOW:-5} * 60 * 1000000 )) ;; *) echo "$m" ;; esac
}

# wait_incident PATIENT SOURCE SINCE TIMEOUT_S: prints the incident row
# (id|kind|source|subject|severity|status|signals|opener) once heals has
# received a signal for that patient and source after SINCE (a db_now mark);
# fails on timeout.
wait_incident() {
  local patient="$1" source="$2" since="$3" timeout="${4:-300}" row="" end=$((SECONDS + ${4:-300}))
  while [ $SECONDS -lt $end ]; do
    row="$(psql_q "select i.id, i.kind, i.source, coalesce(i.subject, ''), i.severity, i.status, i.signal_count, coalesce(i.opener, '')
      from incidents i where i.patient = :'p' and i.source = :'s'
        and exists (select 1 from signal_events e where e.incident_id = i.id
          and floor(extract(epoch from e.received_at)*1000000) > :'since'::bigint)
      order by i.inserted_at desc limit 1" p="$patient" s="$source" since="$since")"
    [ -n "$row" ] && { printf '%s\n' "$row"; return 0; }
    sleep 5
  done
  echo "no signal for patient $patient, source $source within ${timeout}s" >&2
  return 1
}

# fetch_from NS POD TARGET: an HTTP fetch of http://TARGET/ from an
# ephemeral busybox 1.37.0 container in the pod (it shares the pod's
# network, so Hubble sees the pod's workload); prints connected or no
# answer. Read from the container's log once it ended: an attached
# `kubectl debug -i` can miss a short-lived container's output.
fetch_from() {
  local c i
  c="fetch-$(od -An -tx1 -N3 /dev/urandom | tr -d ' \n')"
  kubectl -n "$1" debug "$2" --profile=restricted --image=busybox:1.37.0 --container "$c" -q -- \
    sh -c "wget -q -T 5 -O /dev/null http://$3/ && echo connected || echo 'no answer'" >/dev/null
  for i in $(seq 1 30); do
    [ -n "$(kubectl -n "$1" get pod "$2" -o jsonpath="{.status.ephemeralContainerStatuses[?(@.name==\"$c\")].state.terminated.reason}")" ] && break
    sleep 1
  done
  kubectl -n "$1" logs "$2" -c "$c" 2>/dev/null | tail -1
}
