# Shared by the recipes' scripts (sourced, not run). It talks to the heals
# playground from heals-dev/app: its kind cluster, its own kubeconfig, its
# healer on this machine and the healer's database in the dev Postgres.
# shellcheck shell=bash disable=SC2034  # variables are for the scripts that source this

cookbooks="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
heals_app="${HEALS_APP:-$cookbooks/../app}"
heals_state="${HEALS_PLAYGROUND_STATE:-$HOME/.cache/heals-playground}"
heals_ingest_port="${HEALS_PLAYGROUND_INGEST_PORT:-17480}"
heals_pg=heals-dev-postgres-1
heals_db=heals_playground
cluster=heals-playground

# CLUSTER=kind (default): the playground's kind cluster on Docker Desktop,
# with its own kubeconfig. CLUSTER=k3s: an existing k3s cluster, by the
# current kubeconfig context (KUBECONFIG as you set it); see clusters/k3s.md.
CLUSTER="${CLUSTER:-kind}"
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

# The playground must be up: its cluster, and its healer with an ingest token.
need_playground() {
  if [ "$CLUSTER" = kind ]; then
    grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)" || die "no kind cluster $cluster: run tools/dev/playground.sh up in heals-dev/app"
  else
    kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kubeletVersion}' 2>/dev/null | grep -q k3s ||
      die "CLUSTER=k3s but the current kubeconfig context isn't a k3s cluster"
  fi
  [ -s "$heals_state/ingest.token" ] || die "no ingest token in $heals_state: is the playground's healer running?"
  docker ps --format '{{.Names}}' | grep -qx "$heals_pg" || die "the dev Postgres ($heals_pg) isn't running"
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

# wait_incident PATIENT SOURCE SINCE TIMEOUT_S: prints the incident row
# (id|kind|source|subject|severity|status|signals|opener) once one for that
# patient and source was opened after SINCE (a db_now mark); fails on timeout.
wait_incident() {
  local patient="$1" source="$2" since="$3" timeout="${4:-300}" row="" end=$((SECONDS + ${4:-300}))
  while [ $SECONDS -lt $end ]; do
    row="$(psql_q "select id, kind, source, coalesce(subject, ''), severity, status, signal_count, coalesce(opener, '')
      from incidents where patient = :'p' and source = :'s'
        and floor(extract(epoch from inserted_at)*1000000) > :'since'::bigint
      order by inserted_at desc limit 1" p="$patient" s="$source" since="$since")"
    [ -n "$row" ] && { printf '%s\n' "$row"; return 0; }
    sleep 5
  done
  echo "no incident for patient $patient, source $source within ${timeout}s" >&2
  return 1
}
