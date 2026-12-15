#!/usr/bin/env bash
# The heals polyglot playground: polyglot-shop/ on a local kind (or k3s)
# cluster, healed live by a healer on this machine: the signed release by
# default, or heals-dev/app's working tree with HEALS_FROM_SOURCE=1.
#
#   ./playground.sh up             build, create the cluster, deploy, wait until every probe is
#                                          linked and orders flow end to end
#   ./playground.sh fault <name>   break something; print the cascade, the root-cause heal,
#                                          the recovery, and the Scribe's incident reports
#   ./playground.sh watch          stream incident and treatment events and end-to-end numbers
#   ./playground.sh status         pods, probe sessions, each service's /status, end-to-end numbers
#   ./playground.sh tls            check the healer's TLS profile from this machine
#   ./playground.sh doctor         heals doctor --rpc --smoke against the released healer
#   ./playground.sh policy         sign polyglot-shop/healer/policy.json again and restart the
#                                          healer on it, after an edit
#   ./playground.sh lift <patient> lift the patient's security freeze (as the playground approver)
#   ./playground.sh down           delete the cluster, stop the healer (and Postgres if up started it)
#
# The flow: loadgen -> orders (Elixir) -> checkout (Go) -> payments (Python),
# then notifications (Rust) for the confirmation. Faults (root service, heal):
#   gateway     checkout's gateway client fails       -> open_circuit (SDK)
#   poison      payments: poison message stalls charges -> quarantine_message (SDK)
#   bad_config  notifications: bad config push         -> revert_config (SDK)
#   crash_loop  orders: supervisor gives up            -> quarantine_message + restart_child (BEAM probe)
#   bad_deploy  checkout: a crashing new revision      -> rollback_rollout (heal-k8s)
#   clear       every fault switch off
# Services that suffer from another's fault report it as a dependency
# symptom (vital dependency_degraded <dependency>); no runbook treats those.
#
# What it runs, by default: the released healer and heal-k8s, each by the
# digest pinned below and verified with cosign at `up`. The healer runs from
# its image with its Postgres (Compose project heals-playground,
# polyglot-shop/healer/compose.yaml), configured by `heals init` from the
# same image (in $HEALS_PLAYGROUND_STATE/heals), on 127.0.0.1:17443 with
# mutual TLS; HTTP ingest on 127.0.0.1:17480 (TLS and a token), the approvals
# API on 127.0.0.1:17490. The shop's healing policy (runbooks, security
# signal rules, quiet period: polyglot-shop/healer/policy.json) is a signed
# policy file: `up` writes it into heals init's folder, signs it with
# `heals policy sign` (the policy key heals init made) and the healer reads
# it at start; when it changed, the healer is recreated. heal-k8s runs in
# the cluster from its image; the four services and the load generator are
# built from source (they use the SDKs). `up` ends with
# `heals doctor --rpc ... --smoke`.
#
# HEALS_FROM_SOURCE=1 ./playground.sh up: the healer and heal-k8s from
# heals-dev/app's working tree instead, for an unreleased change: the healer
# from apps/healer (mise, mix) as a process on 127.0.0.1:17443, its database
# (heals_playground) in app's dev Postgres (tools/dev/compose.yml), and
# heal-k8s built from probes/heal_k8s. The same policy file, signed by a
# policy key made for the playground ($HEALS_PLAYGROUND_STATE/policy, with
# app's heals CLI from apps/heals_cli). The other commands follow the mode
# `up` used.
#
# Where the cluster's pods dial the healer, HEALS_HOST:
#
#   CLUSTER=kind (default)  a kind cluster "heals-playground" with its own
#                           kubeconfig (~/.kube/heals-playground; your kubectl
#                           context is untouched); pods reach the healer at
#                           host.docker.internal, which Docker Desktop
#                           forwards to this machine's loopback.
#   CLUSTER=k3s             an existing k3s cluster, by your current kubeconfig
#                           context (clusters/k3s.md); images go in with
#                           `k3s ctr images import` through HEALS_K3S_SHELL
#                           (default: limactl shell heals-k3s); pods reach the
#                           healer at 192.168.5.2, Lima's address for the host.
#
# Sibling repositories, next to this one (or the variables):
#   ../app     HEALS_APP_DIR   the BEAM probe libs orders is built with; from
#                              source also the healer, heal-k8s, dev
#                              certificates, keys and Postgres
#   ../sdk-go, ../sdk-py, ../sdk-rs   HEALS_SDK_DIR, or HEALS_SDK_GO/_PY/_RS
# They're copied into a staging build context with the layout the services'
# go.mod replace, Cargo path dependency and mix path deps expect.
#
# DEV ONLY: a playground CA and keys on this machine (heals init's, or app's
# dev certificates and signing key from source).
set -euo pipefail

# The release the playground runs (not with HEALS_FROM_SOURCE=1): heals-dev/app's
# images, each by its digest, verified with cosign at `up` against the
# release workflow's identity for this tag.
heals_version=v0.1.5
healer_image=docker.io/milsiz/heals-healer@sha256:d0f964c55334c55bd233a8702e0deef458ff0abf3979835d1f07281145e00b26
heal_k8s_image=docker.io/milsiz/heals-k8s@sha256:63c26194681a34fd8af6c919315e7f85be7206c7cca83b1ffb9dc13de265960a
signer="https://github.com/heals-dev/app/.github/workflows/release-images.yml@refs/tags/$heals_version"
signer_issuer=https://token.actions.githubusercontent.com

cookbooks="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "${HEALS_APP_DIR:-$cookbooks/../app}" 2>/dev/null && pwd)" ||
  { echo "playground: heals-dev/app not found at ${HEALS_APP_DIR:-$cookbooks/../app}: clone it next to cookbooks, or set HEALS_APP_DIR" >&2; exit 1; }
shop="$cookbooks/polyglot-shop"
cluster=heals-playground
CLUSTER="${CLUSTER:-kind}"
case "$CLUSTER" in
  kind)
    export KUBECONFIG="${HEALS_PLAYGROUND_KUBECONFIG:-$HOME/.kube/heals-playground}"
    healer_host="${HEALS_HOST:-host.docker.internal}"
    ;;
  k3s) healer_host="${HEALS_HOST:-192.168.5.2}" ;;
  *) echo "playground: CLUSTER must be kind or k3s, not $CLUSTER" >&2; exit 1 ;;
esac
# How images reach k3s's containerd: a shell on the k3s node.
read -r -a k3s_shell <<<"${HEALS_K3S_SHELL:-limactl shell heals-k3s}"
state="${HEALS_PLAYGROUND_STATE:-$HOME/.cache/heals-playground}"
port="${HEALS_PLAYGROUND_PORT:-17443}"
ingest_port="${HEALS_PLAYGROUND_INGEST_PORT:-17480}"
approvals_port="${HEALS_PLAYGROUND_APPROVALS_PORT:-17490}"
services=(checkout payments notifications orders)
sdk_dir="${HEALS_SDK_DIR:-$cookbooks/..}"
sdk_go="${HEALS_SDK_GO:-$sdk_dir/sdk-go}"
sdk_py="${HEALS_SDK_PY:-$sdk_dir/sdk-py}"
sdk_rs="${HEALS_SDK_RS:-$sdk_dir/sdk-rs}"
mkdir -p "$state"

# The mode: `up` takes it from HEALS_FROM_SOURCE and records it in
# $state/mode; every other command follows the recorded one.
if [ "${1:-}" = up ]; then
  if [ "${HEALS_FROM_SOURCE:-0}" = 1 ]; then mode=source; else mode=release; fi
else
  mode="$(cat "$state/mode" 2>/dev/null || true)"
  case "$mode" in source | release) ;; *) if [ "${HEALS_FROM_SOURCE:-0}" = 1 ]; then mode=source; else mode=release; fi ;; esac
fi

# What each mode's healer is made of. certs: the CA and the probes'
# certificates and keys (patient-<name>, probe-k8s); healer_pub: the
# healer's public signing key, which every probe pins; pg and db: the
# healer's database, for the event queries.
compose=(docker compose -p heals-playground -f "$shop/healer/compose.yaml")
healer_container=heals-playground-healer-1
heals_dir="$state/heals"
if [ "$mode" = source ]; then
  # dev_db_password and the dev intent-log key (app's tools/dev/env.sh). Its
  # mix and iex wrappers are dropped: here the healer must run as a plain
  # process (mise_env below puts mise's tools on PATH instead).
  # shellcheck source=/dev/null
  source "$root/tools/dev/env.sh"
  unset -f mix iex 2>/dev/null || true
  certs="$root/tools/dev/certs"
  healer_pub="$root/tools/dev/keys/healer.pub.json"
  pg=heals-dev-postgres-1
  db=heals_playground
  policy_dir="$state/policy"
else
  certs="$heals_dir/probes"
  healer_pub="$heals_dir/probes/healer.pub.json"
  policy_dir="$heals_dir/healer"
  pg=heals-playground-db-1
  db=heals
fi

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf 'playground: %s\n' "$*" >&2; exit 1; }
ts() { date -u +%H:%M:%S; }

need() {
  local missing=()
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
  [ ${#missing[@]} -eq 0 ] || die "missing: ${missing[*]} (install them, then run again)"
}

# psql_q SQL [name=value ...]: runs SQL with psql variables. A value is
# only ever used as :'name' (a quoted literal, cast where a number is
# needed), never pasted into the SQL text: what the database returns (a
# probe's signal source or subject) and what the user types are data, not
# SQL. psql interpolates variables only in what it reads, so SQL goes in on
# stdin, not -c. Text columns are read through clean(), which turns control
# characters and the field separator into spaces, so one row is one line.
psql_q() {
  local sql="$1" vars=()
  shift
  for v in "$@"; do vars+=(-v "$v"); done
  docker exec -i "$pg" psql -U heals -d "$db" -X -q -At -F '|' -v ON_ERROR_STOP=1 ${vars[@]+"${vars[@]}"} 2>/dev/null <<<"$sql"
}
# clean(text) for psql_q's SQL.
clean() { echo "regexp_replace($1, '[[:cntrl:]|]', ' ', 'g')"; }
# A mark read back from the database: digits only, or 0.
num() { case "$1" in '' | *[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }

# mix and elixir from mise when they aren't on PATH (tools/dev/env.sh does
# the same with shell functions; the healer must run as a plain process here).
mise_env() {
  command -v mix >/dev/null 2>&1 && return 0
  command -v mise >/dev/null 2>&1 || die "mix not found: install mise and run 'mise install' in $root"
  eval "$(cd "$root" && mise env -s bash)"
}

healer_pid() {
  local pid
  pid="$(cat "$state/healer.pid" 2>/dev/null || true)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && echo "$pid"
}

# ---------------------------------------------------------------- certificates

certificates_source() {
  say "certificates (tools/dev/certs.sh)"
  local absent=0
  for f in ca.crt probe-k8s.crt; do [ -f "$certs/$f" ] || absent=1; done
  for s in "${services[@]}"; do [ -f "$certs/patient-$s.crt" ] || absent=1; done
  if [ "$absent" = 1 ]; then
    "$root/tools/dev/certs.sh" "${services[@]}" >/dev/null
    rm -f "$certs/healer-playground.crt"
  fi
  # The healer's certificate as certs.sh makes it names localhost and
  # 127.0.0.1; pods reach it as $healer_host (host.docker.internal under
  # kind), so the playground issues one more from the same dev CA with that
  # name too, and again whenever the name changes.
  local san
  case "$healer_host" in
    *[!0-9.]*) san="DNS:$healer_host" ;;
    *) san="IP:$healer_host" ;;
  esac
  if [ -f "$certs/healer-playground.crt" ] &&
    ! grep -qx "$san" <<<"$(openssl x509 -in "$certs/healer-playground.crt" -noout -ext subjectAltName 2>/dev/null |
      tr -d ' ' | tr ',' '\n' | sed 's/IPAddress:/IP:/')"; then
    rm -f "$certs/healer-playground.crt"
  fi
  if [ ! -f "$certs/healer-playground.crt" ]; then
    (
      cd "$certs"
      if grep -q ML-DSA <<<"$(openssl pkey -in ca.key -noout -text 2>/dev/null)"; then
        openssl genpkey -algorithm ML-DSA-87 -provparam ml-dsa.output_formats=seed-only -out healer-playground.key
        dgst=()
      else
        openssl ecparam -name secp384r1 -genkey -noout -out healer-playground.key
        dgst=(-sha384)
      fi
      openssl req -new -key healer-playground.key "${dgst[@]}" -subj "/CN=healer-playground" \
        -addext "subjectAltName=DNS:localhost,IP:127.0.0.1,$san,URI:spiffe://heals.dev/healer" \
        -addext "extendedKeyUsage=serverAuth,clientAuth" -addext "keyUsage=critical,digitalSignature" \
        -out healer-playground.csr
      openssl x509 -req -in healer-playground.csr -CA ca.crt -CAkey ca.key -CAcreateserial "${dgst[@]}" \
        -days 90 -copy_extensions copy -out healer-playground.crt 2>/dev/null
      rm healer-playground.csr
      chmod 600 healer-playground.key
    )
  fi
  note "CA $certs/ca.crt; patients: ${services[*]}; heal-k8s: probe-k8s; healer: healer-playground ($san)"
}

# ---------------------------------------------------------------------- healer

start_healer_source() {
  say "healer from source on 127.0.0.1:$port (mutual TLS), database $db"
  if ! grep -qx "$pg" <<<"$(docker ps --format '{{.Names}}')"; then
    dev_db_up >/dev/null
    touch "$state/started-postgres"
    note "started the dev Postgres ($pg); down stops it again"
  fi
  if pid="$(healer_pid)"; then
    note "already running (pid $pid, log $state/healer.log)"
    return
  fi
  if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    die "port $port is taken by another process (HEALS_PLAYGROUND_PORT picks another)"
  fi
  mise_env
  export MIX_ENV=dev
  dev_db_password
  DATABASE_URL="$(dev_database_url "$db")"
  export DATABASE_URL
  (cd "$root/apps/healer" && mix deps.get >/dev/null 2>&1 && mix ecto.create --quiet && mix ecto.migrate --quiet)
  # The pods' connections reach this machine's loopback through Docker
  # Desktop, so whatever the healer serves on loopback is open to them. The
  # probe link: mutual TLS only, no HEALS_INSECURE_LOOPBACK. HTTP ingest is
  # plaintext on loopback, so it gets a random token for this run (mode
  # 0600 in $state/ingest.token): without one the dev healer would take any
  # patient's signals from any pod.
  local token_file="$state/ingest.token"
  (umask 077 && od -An -tx1 -N32 /dev/urandom | tr -d ' \n' >"$token_file.tmp" && mv "$token_file.tmp" "$token_file")
  # From source the one ingest token (principal ingest:token) is
  # Alertmanager's too (lib/alerting falls back to it).
  rm -f "$state/alertmanager.token"
  cp "$certs/ca.crt" "$state/ca.crt"
  # HTTP ingest is TLS too, with the healer's certificate, as in the release:
  # Alertmanager (lib/alerting) checks it against $state/ca.crt.
  (
    cd "$root/apps/healer"
    HEALS_TLS_CERT="$certs/healer-playground.crt" HEALS_TLS_KEY="$certs/healer-playground.key" \
      HEALS_TLS_CA="$certs/ca.crt" HEALS_PROBE_LINK_PORT="$port" HEALS_INGEST_PORT="$ingest_port" \
      HEALS_INGEST_TLS_CERT="$certs/healer-playground.crt" HEALS_INGEST_TLS_KEY="$certs/healer-playground.key" \
      HEALS_APPROVALS_PORT="$approvals_port" \
      HEALS_INGEST_TOKEN="$(cat "$token_file")" \
      HEALS_POLICY_FILE="$policy_dir/policy.json" HEALS_POLICY_PUBKEY="$policy_dir/policy.pub.json" \
      HEALS_MULTI_PATIENT_PROBES="k8s:$(IFS=,; echo "${services[*]}")" \
      nohup mix run --no-start "$shop/healer/playground.exs" >"$state/healer.log" 2>&1 &
    echo $! >"$state/healer.pid"
  )
  for _ in $(seq 1 300); do
    grep -q "playground: healer up" "$state/healer.log" 2>/dev/null && break
    healer_pid >/dev/null || { tail -30 "$state/healer.log"; die "the healer did not start"; }
    sleep 0.5
  done
  grep -q "playground: healer up" "$state/healer.log" || die "the healer did not start in time ($state/healer.log)"
  [ -f "$healer_pub" ] || die "no healer signing key in tools/dev/keys"
  note "pid $(healer_pid), log $state/healer.log"
  note "$(grep -o 'policy: .*' "$state/healer.log" | head -1)"
}

stop_healer_source() {
  local pid
  if pid="$(healer_pid)"; then
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 40); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
    kill -9 "$pid" 2>/dev/null || true
    note "healer stopped (pid $pid)"
  fi
  rm -f "$state/healer.pid"
}

# ------------------------------------------------------------- the release

# Both images, by the digests pinned at the top, each signed by heals-dev/app's
# release workflow for $heals_version (keyless: Fulcio, Rekor). Nothing runs
# unless both verify.
verify_images() {
  say "verifying the release images ($heals_version) with cosign"
  command -v cosign >/dev/null 2>&1 ||
    die "cosign not found: the playground runs the release images only once they verify (https://docs.sigstore.dev/cosign/system_config/installation/), or HEALS_FROM_SOURCE=1 builds them from app"
  local img out
  for img in "$healer_image" "$heal_k8s_image"; do
    if ! out="$(cosign verify "$img" --certificate-identity "$signer" --certificate-oidc-issuer "$signer_issuer" 2>&1 >/dev/null)"; then
      printf '%s\n' "$out" | tail -5 | sed 's/^/    /' >&2
      die "$img did not verify as signed by $signer: not running it"
    fi
    note "verified $img"
  done
}

# heals init from the healer image, as this user, into $heals_dir: the CA,
# the healer's certificate (HEALS_HOST and localhost), a certificate per
# service and one for heal-k8s (probe:k8s), the signing key, the policy key
# and a starter policy, ingest tokens (sender playground, and alertmanager
# for the recipes' Alertmanager, each for any patient), two approvers
# (playground and security, every role: a forward-only step such as
# quarantine_pod needs two distinct people) and healer.env. Run again at
# every `up`: files that exist are kept, so the tokens and their principals
# stay. The healer imports new approvers at start: when approvers.json
# changed, a running healer is recreated (healer_changed=1).
heals_init() {
  say "heals init (from the healer image) in $heals_dir"
  local san
  case "$healer_host" in
    *[!0-9.]*) san="DNS:$healer_host" ;;
    *) san="IP Address:$healer_host" ;;
  esac
  # A certificate without the name pods dial is made again (another
  # CLUSTER or HEALS_HOST): heals init rewrites what is missing.
  if [ -f "$heals_dir/healer/tls/healer.crt" ] &&
    ! grep -qF "$san" <<<"$(openssl x509 -in "$heals_dir/healer/tls/healer.crt" -noout -ext subjectAltName 2>/dev/null)"; then
    rm -f "$heals_dir/healer/tls/healer.crt" "$heals_dir/healer/tls/healer.key"
  fi
  # A new database password needs a new database: the old volume's
  # password is gone with the old folder.
  if [ ! -f "$heals_dir/db/password" ] && docker volume inspect heals-playground_pgdata >/dev/null 2>&1; then
    "${compose[@]}" down -v >/dev/null 2>&1 || docker volume rm heals-playground_pgdata >/dev/null
    note "removed the old database volume (its password was in a folder that is gone)"
  fi
  local args=(--out heals --yes --name "$healer_host" --k8s --sender playground --sender alertmanager
    --approver playground --approver security) before
  for s in "${services[@]}"; do args+=(--patient "$s"); done
  # approvers.json is written again each time (new salts): what matters is
  # which approvers it holds.
  before="$(jq -c '[.approvers[] | [.id, .roles]]' "$heals_dir/healer/approvers.json" 2>/dev/null || true)"
  docker run --rm --user "$(id -u):$(id -g)" -v "$state:$state" -w "$state" "$healer_image" \
    heals init "${args[@]}" >"$state/heals-init.log" 2>&1 ||
    { tail -20 "$state/heals-init.log" >&2; die "heals init failed ($state/heals-init.log)"; }
  [ "$before" = "$(jq -c '[.approvers[] | [.id, .roles]]' "$heals_dir/healer/approvers.json")" ] || healer_changed=1
  (umask 077 && cp "$heals_dir/tokens/ingest/playground.token" "$state/ingest.token" &&
    cp "$heals_dir/tokens/ingest/alertmanager.token" "$state/alertmanager.token")
  cp "$certs/ca.crt" "$state/ca.crt"
  note "$(grep -o 'ingest sender playground .*' "$state/heals-init.log" || true)"
  note "$(grep -o 'ingest sender alertmanager .*' "$state/heals-init.log" || true)"
  note "CA $certs/ca.crt; patients: ${services[*]}; heal-k8s: probe-k8s; healer: $healer_host, localhost"
}

release_running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$healer_container" 2>/dev/null)" = true ]
}

# healer_rpc EXPR: EXPR evaluated in the running healer, by its own
# bin/healer rpc inside its container (distributed Erlang there listens on
# 127.0.0.1 only, with a cookie only the container has).
healer_rpc() {
  docker exec -i "$healer_container" /app/bin/healer rpc "$1"
}

start_healer_release() {
  say "healer $heals_version from its image, on 127.0.0.1:$port (mutual TLS), database in heals-playground-db-1"
  if release_running; then
    note "already running ($healer_container)"
    if [ "$healer_changed" = 1 ]; then
      recreate_healer
    elif ! healer_sees_its_files; then
      note "heals init wrote files the running healer can no longer read (a bind mount keeps the file it was given)"
      recreate_healer
    fi
  else
    for p in "$port" "$ingest_port" "$approvals_port"; do
      if lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1; then
        die "port $p is taken by another process (HEALS_PLAYGROUND_PORT, _INGEST_PORT and _APPROVALS_PORT pick others)"
      fi
    done
    HEALS_HEALER_IMAGE="$healer_image" HEALS_DIR="$heals_dir" HEALS_PROBE_PORT="$port" \
      HEALS_INGEST_PORT="$ingest_port" HEALS_APPROVALS_PORT="$approvals_port" \
      "${compose[@]}" up -d --wait --wait-timeout 180 >"$state/compose-up.log" 2>&1 ||
      { tail -20 "$state/compose-up.log" >&2; docker logs --tail 30 "$healer_container" >&2 2>&1 || true
        die "the healer did not start (docker logs $healer_container)"; }
  fi
  note "container $healer_container ($healer_image)"
  note "policy in force: $(policy_loaded)"
}

# The healer reads its policy at start, and Compose's bind mount keeps the
# file it was given (a signed policy is a new file): a changed policy needs
# the healer recreated, not `heals policy reload`.
recreate_healer() {
  note "the policy or the approvers changed: recreating the healer to read them"
  HEALS_HEALER_IMAGE="$healer_image" HEALS_DIR="$heals_dir" HEALS_PROBE_PORT="$port" \
    HEALS_INGEST_PORT="$ingest_port" HEALS_APPROVALS_PORT="$approvals_port" \
    "${compose[@]}" up -d --wait --wait-timeout 180 --force-recreate healer >"$state/compose-up.log" 2>&1 ||
    { tail -20 "$state/compose-up.log" >&2; docker logs --tail 30 "$healer_container" >&2 2>&1 || true
      die "the healer did not start on the new policy (docker logs $healer_container)"; }
}

# Whether the running healer can still read every file Compose gave it.
# heals init writes the CA copy and approvers.json again at each run, as new
# files: on Docker Desktop the container's bind mount then points at a file
# that is gone (on Linux it keeps the old one).
healer_sees_its_files() {
  # shellcheck disable=SC2016  # the container's shell expands $f
  docker exec "$healer_container" sh -c 'for f in tls/healer.crt tls/healer.key tls/ca.crt keys/healer.key.json \
    approvers.json policy.json policy.json.sig policy.pub.json; do cat "/etc/heals/$f" >/dev/null || exit 1; done' 2>/dev/null
}

# The policy the running healer loaded: its file's SHA-256 (start), the key
# that signed it, and its runbooks' names.
policy_loaded() {
  # shellcheck disable=SC2016  # Elixir, not shell
  healer_rpc 'case Healer.Healing.PolicyFile.loaded() do
      nil -> IO.puts("none")
      p -> IO.puts("sha256 #{String.slice(to_string(p[:sha256]), 0, 12)}, " <>
        "#{length(Application.get_env(:healer, :runbooks, []))} runbooks, " <>
        "#{length(Keyword.get(Application.get_env(:healer, :healing, []), :security_signals, []))} security rules, " <>
        "quiet after #{Application.get_env(:healer, :triage)[:quiet_after_ms]} ms")
    end' 2>/dev/null || echo "? (healer rpc failed)"
}

stop_healer_release() {
  if docker inspect "$healer_container" >/dev/null 2>&1 || docker inspect heals-playground-db-1 >/dev/null 2>&1; then
    HEALS_HEALER_IMAGE="$healer_image" HEALS_DIR="$heals_dir" "${compose[@]}" down >/dev/null 2>&1 || true
    note "healer and its Postgres stopped and removed (the volume heals-playground_pgdata is kept)"
  fi
}

# heals doctor, run inside the healer's container with the CLI it carries,
# against the approvals API there; the approver's token goes in on stdin.
# --smoke heals the patient with smoke_noop (it changes nothing), carried
# by heal-k8s (--offer-smoke), its only probe of that patient that offers it.
# At most one smoke heal per patient every 10 minutes (the healer's rule).
doctor() {
  local p="${HEALS_PLAYGROUND_SMOKE_PATIENT:-notifications}"
  say "heals doctor --rpc --smoke --patient $p (in the healer's container)"
  release_running || die "the released healer isn't running (./playground.sh up)"
  docker exec -i "$healer_container" heals doctor --token-file /dev/stdin --url https://localhost:7490 \
    --ca /etc/heals/tls/ca.crt --rpc '/app/bin/healer rpc' --smoke --patient "$p" \
    <"$heals_dir/tokens/approvers/playground.token" 2>&1 | sed 's/^/    /'
}

# Lifts the patient's security freeze: only a person does, by name, in the
# healer's shell (Healer.Healing.Security.lift/2; recorded in the intent
# log as security_freeze_lifted). The patient is checked by the caller.
lift() { # patient
  release_running || die "the released healer isn't running (./playground.sh up)"
  local out
  out="$(healer_rpc "IO.inspect(Healer.Healing.Security.lift(\"$1\", by: \"playground\"))")"
  case "$out" in
    :ok) note "security freeze on $1 lifted (by playground)" ;;
    *not_frozen*) note "$1 isn't frozen" ;;
    *) die "lift $1: $out" ;;
  esac
}

# ------------------------------------------------------------------ the policy

# The shop's healing policy, polyglot-shop/healer/policy.json: its runbooks,
# the security signal rules and the 45 s quiet period. It names the
# recipes' Alertmanager by @ALERTMANAGER@, its ingest token's principal,
# which is filled in here: from the release the alertmanager sender heals
# init made (ingest:<12 hex digits of the token's SHA-256>, the same as
# long as heals init's folder is kept), from source the one ingest token
# (ingest:token). Written to $policy_dir/policy.json and signed there with
# `heals policy sign`, only when it changed (healer_changed=1: a running
# healer is recreated to read it).
healer_changed=0
alertmanager_principal() {
  if [ "$mode" = source ]; then
    echo ingest:token
  else
    grep -o 'ingest sender alertmanager .* is ingest:[0-9a-f]*' "$state/heals-init.log" | grep -o 'ingest:[0-9a-f]*$'
  fi
}

# heals policy sign|verify, as this user: the release's CLI from its image;
# from source app's (apps/heals_cli), which also makes the playground's
# policy key in $policy_dir/../policy.key.json once.
heals_policy() { # sign|verify
  if [ "$mode" = release ]; then
    local opt=(--key "$heals_dir/ca/policy.key.json")
    [ "$1" = verify ] && opt=(--pub "$policy_dir/policy.pub.json")
    docker run --rm --user "$(id -u):$(id -g)" -v "$state:$state" -w "$state" "$healer_image" \
      heals policy "$1" "${opt[@]}" "$policy_dir/policy.json"
  else
    mise_env
    # shellcheck disable=SC2016  # Elixir, not shell
    (cd "$root/apps/heals_cli" && mix deps.get >/dev/null 2>&1 &&
      PLAYGROUND_POLICY_DIR="$policy_dir" PLAYGROUND_POLICY_OP="$1" mix run --no-start -e '
        dir = System.fetch_env!("PLAYGROUND_POLICY_DIR")
        key = Path.join(dir, "../policy.key.json")
        pub = Path.join(dir, "policy.pub.json")
        file = Path.join(dir, "policy.json")
        unless File.exists?(key) do
          {private, public} = Heals.Policy.new_key()
          File.write!(key, private, [:exclusive])
          File.chmod!(key, 0o600)
          File.write!(pub, public)
        end
        opts = if System.fetch_env!("PLAYGROUND_POLICY_OP") == "sign", do: [key: key], else: [pub: pub]
        case Heals.Policy.run([System.fetch_env!("PLAYGROUND_POLICY_OP"), file], opts) do
          {:ok, text} -> IO.puts(text)
          {:error, why} -> IO.puts(:stderr, why); System.halt(1)
        end')
  fi
}

policy() {
  say "the shop's policy (polyglot-shop/healer/policy.json), signed with heals policy sign"
  local principal file="$policy_dir/policy.json"
  principal="$(alertmanager_principal)"
  [[ "$principal" =~ ^ingest:[0-9a-z]+$ ]] || die "no ingest principal for the alertmanager sender ($state/heals-init.log)"
  mkdir -p "$policy_dir"
  sed "s/@ALERTMANAGER@/$principal/g" "$shop/healer/policy.json" >"$file.new"
  if cmp -s "$file.new" "$file" && heals_policy verify >/dev/null 2>&1; then
    rm -f "$file.new"
    note "unchanged, signature verifies ($file)"
  else
    mv "$file.new" "$file"
    chmod 644 "$file"
    heals_policy sign >"$state/policy-sign.log" 2>&1 || { cat "$state/policy-sign.log" >&2; die "heals policy sign failed"; }
    healer_changed=1
    note "$(grep -m1 '^signed' "$state/policy-sign.log")"
  fi
  note "Alertmanager's sender: $principal"
  note "runbooks: $(jq -r '[.runbooks[].name] | join(", ")' "$file")"
  note "security signals: $(jq -r '[.security_signals[] | .sender + " " + (.sources // [] | join("|"))] | join("; ")' "$file")"
}

# ------------------------------------------------------------- either mode

certificates() { if [ "$mode" = source ]; then certificates_source; else heals_init; fi; }
start_healer() { if [ "$mode" = source ]; then start_healer_source; else start_healer_release; fi; }

# ---------------------------------------------------------------------- images

stage() {
  say "staging the build context ($state/context)"
  for d in "$sdk_go" "$sdk_py" "$sdk_rs"; do
    [ -d "$d" ] || die "SDK not found at $d: clone heals-dev/sdk-go, sdk-py and sdk-rs next to this repository, or set HEALS_SDK_DIR"
  done
  local ctx="$state/context"
  local ex=(--exclude .git --exclude _build --exclude deps --exclude target --exclude .venv
    --exclude __pycache__ --exclude .mypy_cache --exclude .ruff_cache --exclude .pytest_cache
    --exclude .elixir_ls --exclude cover --exclude .coverage)
  mkdir -p "$ctx/app/patients" "$ctx/app/probes"
  rsync -a --delete "${ex[@]}" "$sdk_go/" "$ctx/sdk-go/"
  rsync -a --delete "${ex[@]}" "$sdk_py/" "$ctx/sdk-py/"
  rsync -a --delete "${ex[@]}" "$sdk_rs/" "$ctx/sdk-rs/"
  rsync -a --delete "${ex[@]}" "$root/libs/" "$ctx/app/libs/"
  rsync -a --delete "${ex[@]}" "$root/protocol/" "$ctx/app/protocol/"
  rsync -a --delete "${ex[@]}" "$root/patients/patient_zero/" "$ctx/app/patients/patient_zero/"
  rsync -a --delete "${ex[@]}" "$root/probes/heal_k8s/" "$ctx/app/probes/heal_k8s/"
  rm -rf "$ctx/app/examples"
  mkdir -p "$ctx/cookbooks"
  rsync -a --delete "${ex[@]}" "$shop/" "$ctx/cookbooks/polyglot-shop/"
  note "app $(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo '?'), cookbooks $(git -C "$cookbooks" rev-parse --short HEAD 2>/dev/null || echo '?'), sdk-go $(git -C "$sdk_go" rev-parse --short HEAD 2>/dev/null || echo '?'), sdk-py $(git -C "$sdk_py" rev-parse --short HEAD 2>/dev/null || echo '?'), sdk-rs $(git -C "$sdk_rs" rev-parse --short HEAD 2>/dev/null || echo '?') (working trees, uncommitted changes included)"
}

# The images the cluster's node has (crictl's table).
node_images() {
  if [ "$CLUSTER" = kind ]; then
    docker exec "$cluster-control-plane" crictl images 2>/dev/null
  else
    "${k3s_shell[@]}" sudo k3s crictl images 2>/dev/null
  fi
}

# Builds one image and tags it with its content id, so a changed image rolls
# its Deployment and an unchanged one leaves it alone.
build() { # name dockerfile
  local id
  docker build -q -f "$2" -t "heals-playground/$1:dev" "$state/context" >/dev/null || die "build of $1 failed"
  # The tag is a hash of the image's layers, which are content-addressed: the
  # image id itself changes with every build (provenance carries a time).
  id="$(docker image inspect -f '{{json .RootFS.Layers}}' "heals-playground/$1:dev" | shasum -a 256 | cut -c1-12)"
  docker tag "heals-playground/$1:dev" "heals-playground/$1:${id:0:12}"
  echo "${id:0:12}" >"$state/tag-$1"
  if ! grep -q "heals-playground/$1 *${id:0:12}" <<<"$(node_images)"; then
    if [ "$CLUSTER" = kind ]; then
      kind load docker-image "heals-playground/$1:${id:0:12}" --name "$cluster" >/dev/null 2>&1
    else
      docker save "heals-playground/$1:${id:0:12}" | "${k3s_shell[@]}" sudo k3s ctr images import - >/dev/null ||
        die "importing heals-playground/$1 into k3s failed (HEALS_K3S_SHELL: ${k3s_shell[*]})"
    fi
  fi
  note "$1: heals-playground/$1:${id:0:12}"
}

images() {
  say "images (first build takes several minutes: Rust and the Elixir release)"
  for s in "${services[@]}"; do build "$s" "$state/context/cookbooks/polyglot-shop/$s/Dockerfile"; done
  if [ "$mode" = source ]; then
    build heal-k8s "$state/context/cookbooks/polyglot-shop/heal-k8s/Dockerfile"
  else
    note "heal-k8s: $heal_k8s_image (the release; the node pulls it)"
  fi
  build loadgen "$state/context/cookbooks/polyglot-shop/loadgen/Dockerfile"
}

# --------------------------------------------------------------------- cluster

create_cluster() {
  if [ "$CLUSTER" = k3s ]; then
    say "k3s cluster (current context: $(kubectl config current-context 2>/dev/null || echo none))"
    grep -q k3s <<<"$(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.kubeletVersion}' 2>/dev/null)" ||
      die "CLUSTER=k3s but the current kubeconfig context isn't a k3s cluster (clusters/k3s.md)"
    "${k3s_shell[@]}" true 2>/dev/null || die "no shell on the k3s node: set HEALS_K3S_SHELL (default: limactl shell heals-k3s)"
    note "$(kubectl get nodes --no-headers | awk '{print $1, $2, $5}')"
    return
  fi
  say "kind cluster $cluster (kubeconfig $KUBECONFIG)"
  if grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)"; then
    note "already there"
  else
    kind create cluster --name "$cluster" --kubeconfig "$KUBECONFIG" --wait 180s >/dev/null 2>&1 || die "kind create cluster failed"
    note "created"
  fi
}

tagged() { # manifest: the :dev tags replaced by the built ones, heal-k8s's by the release's digest
  local m
  m="$(cat "$1")"
  if [ "$mode" = release ]; then m="${m//heals-playground\/heal-k8s:dev/$heal_k8s_image}"; fi
  for s in "${services[@]}" heal-k8s loadgen; do
    m="${m//heals-playground\/$s:dev/heals-playground/$s:$(cat "$state/tag-$s" 2>/dev/null)}"
  done
  printf '%s\n' "$m"
}

# The address pods reach the healer at: HEALS_HOST itself when it is one,
# else what the node resolves it to (kind: host.docker.internal).
healer_ip() {
  case "$healer_host" in
    *[!0-9.]*)
      if [ "$CLUSTER" = kind ]; then
        docker exec "$cluster-control-plane" getent ahostsv4 "$healer_host" 2>/dev/null | awk 'NR == 1 { print $1 }'
      else
        "${k3s_shell[@]}" getent ahostsv4 "$healer_host" 2>/dev/null | awk 'NR == 1 { print $1 }'
      fi
      ;;
    *) echo "$healer_host" ;;
  esac
}

deploy() {
  say "deploying the shop and heal-k8s"
  kubectl apply -f "$shop/deploy/namespaces.yaml" >/dev/null
  local addr="$healer_host:$port" ip
  ip="$(healer_ip)"
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "can't resolve $healer_host from the cluster's node"
  note "the healer is $addr ($ip); heal-k8s's isolations keep $ip/32:$port/TCP open"
  for ns in heals "${services[@]/#/shop-}"; do
    local who=probe-k8s
    [ "$ns" = heals ] || who="patient-${ns#shop-}"
    kubectl -n "$ns" create secret generic heals-probe --from-file=tls.crt="$certs/$who.crt" \
      --from-file=tls.key="$certs/$who.key" --from-file=ca.crt="$certs/ca.crt" \
      --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    kubectl -n "$ns" create configmap heals-healer --from-literal=address="$addr" \
      --from-literal=keep_egress="$ip/32:$port/TCP" --from-file=healer.pub.json="$healer_pub" \
      --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done
  tagged "$shop/deploy/shop.yaml" | kubectl apply -f - >/dev/null
  local hk
  hk="$(tagged "$shop/deploy/heal-k8s.yaml")"
  # Cilium gives a relabelled pod its new identity seconds later: heal-k8s
  # waits for it before it reports an isolation applied.
  if kubectl get crd ciliumendpoints.cilium.io >/dev/null 2>&1; then
    hk="${hk//            - --networkpolicy-enforced/            - --networkpolicy-enforced$'\n'            - --networkpolicy-check=cilium}"
    note "Cilium: heal-k8s checks that each isolation is enforced (--networkpolicy-check=cilium)"
  fi
  printf '%s\n' "$hk" | kubectl apply -f - >/dev/null
  for s in "${services[@]}"; do kubectl -n "shop-$s" rollout status "deployment/$s" --timeout=180s >/dev/null; done
  kubectl -n heals rollout status deployment/heal-k8s --timeout=120s >/dev/null
  tagged "$shop/deploy/loadgen.yaml" | kubectl apply -f - >/dev/null
  kubectl -n shop-loadgen rollout status deployment/loadgen --timeout=120s >/dev/null
  kubectl get pods -A -l 'heals.dev/patient' -o wide --no-headers | awk '{printf "    %-20s %-32s %s\n", $1, $2, $4}'
  kubectl -n heals get pods --no-headers | awk '{printf "    %-20s %-32s %s\n", "heals", $1, $3}'
  kubectl -n shop-loadgen get pods --no-headers | awk '{printf "    %-20s %-32s %s\n", "shop-loadgen", $1, $3}'
}

# One line of end-to-end numbers from the load generator's /stats.
e2e() {
  kubectl get --raw /api/v1/namespaces/shop-loadgen/services/loadgen:http/proxy/stats 2>/dev/null |
    python3 -c '
import json, sys
try:
    w = json.load(sys.stdin)["window"]
except Exception:
    print("e2e: loadgen not answering")
    sys.exit()
hops = ", ".join("%s %d" % kv for kv in sorted(w["failed_by_hop"].items()))
print("e2e 10 s: %3d placed, %3d ok (%3.0f%%), %3d failed%s, %d confirmations pending, p50 %d ms, p95 %d ms" % (
    w["placed"], w["succeeded"], 100 * w["success_rate"], w["failed"],
    " (at " + hops + ")" if hops else "", w["confirmations_pending"], w["p50_ms"], w["p95_ms"]))'
}

# Waits until every service runs in flow mode and orders succeed end to end.
wait_flow() {
  say "waiting for the flow: loadgen -> orders -> checkout -> payments, notifications"
  local ok=""
  for _ in $(seq 1 90); do
    local st=""
    for s in "${services[@]}"; do st="$st $(svc_call GET "$s" /status 2>/dev/null)"; done
    if ! grep -q standalone <<<"$st" && [ "$(grep -o '"[a-z]*": *"flow"' <<<"$st" | wc -l)" -ge 5 ] &&
      grep -q '( *100%)' <<<"$(e2e)"; then
      ok=1
      break
    fi
    sleep 2
  done
  [ -n "$ok" ] || die "the flow didn't come up: ./playground.sh status"
  note "every hop in flow mode"
  note "$(e2e)"
}

# The newest session of the patient's own probe (principal patient:<name>,
# proved by its certificate) that the healer log shows up and not yet down.
# The healer's open probe sessions, one line each, as playground.exs logs
# them from source: patient, the principal its certificate proved, the probe's
# kind and remedies, and the session. From the release, through its rpc.
sessions_release() {
  # shellcheck disable=SC2016  # Elixir, not shell
  healer_rpc 'q = fn v -> v |> to_string() |> String.slice(0, 100) |> inspect() end
    Healer.SessionRegistry
    |> Registry.select([{{:"$1", :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.sort_by(fn {p, m} -> {p, m.principal} end)
    |> Enum.each(fn {p, m} ->
      IO.puts("patient=#{q.(p)} principal=#{q.(m.principal)} probe=#{q.(m.probe_kind)} " <>
        "remedies=#{q.(m.remedies |> Enum.sort() |> Enum.take(20) |> Enum.join(","))} session=#{q.(String.slice(m.session_id, 0, 8))}")
    end)' 2>/dev/null
}

# The newest open session of the patient by that principal (default its own
# probe, patient:<name>): from the release, its rpc; from source, what the
# healer log shows up and not yet down.
open_session() { # patient [principal]
  local principal="${2:-patient:$1}"
  if [ "$mode" = release ]; then
    # No session yet is no line (wait_session tries again), not a failure.
    sessions_release | { grep -F "patient=\"$1\" principal=\"$principal\" " || true; } | tail -1
    return
  fi
  grep -hF "patient=\"$1\" principal=\"$principal\" " "$state/healer.log" 2>/dev/null | grep "playground: session " |
    awk '{ print substr($0, index($0, "playground: session ") + 20) }' |
    awk '$1 == "up" { up[$NF] = $0; order[++n] = $NF } $1 == "down" { delete up[$NF] }
      END { for (i = n; i > 0; i--) if (order[i] in up) { sub(/^up /, "", up[order[i]]); print up[order[i]]; exit } }'
}

wait_session() { # patient principal what-to-check
  local line=""
  for _ in $(seq 1 60); do
    line="$(open_session "$1" "$2")"
    [ -n "$line" ] && break
    sleep 1
  done
  [ -n "$line" ] || die "$1 did not link as $2 ($3)"
  note "$line"
}

wait_linked() {
  say "waiting for every service's probe, and heal-k8s for each service, to link over mutual TLS"
  local s log="$state/healer.log"
  [ "$mode" = source ] || log="docker logs $healer_container"
  for s in "${services[@]}"; do wait_session "$s" "patient:$s" "kubectl -n shop-$s logs deploy/$s; $log"; done
  for s in "${services[@]}"; do wait_session "$s" probe:k8s "kubectl -n heals logs deploy/heal-k8s; $log"; done
}

# ---------------------------------------------------------------------- events

# Prints incidents and intent-log entries after the given marks; sets
# last_inc and last_seq. With a patient, only that patient's.
last_inc=0
last_seq=0
marks() {
  last_inc="$(psql_q "select coalesce(max(floor(extract(epoch from inserted_at)*1000000)),0)::bigint from incidents")"
  last_seq="$(psql_q "select coalesce(max(seq),0) from intent_log")"
  last_inc="$(num "$last_inc")"
  last_seq="$(num "$last_seq")"
}

events() { # [patient]
  local p="${1:-}"
  local rows
  rows="$(psql_q "select floor(extract(epoch from inserted_at)*1000000)::bigint, to_char(first_seen_at, 'HH24:MI:SS.MS'),
      $(clean patient), $(clean kind), $(clean source), $(clean "coalesce(subject, '')"), $(clean severity), substr(id::text, 1, 8)
    from incidents where floor(extract(epoch from inserted_at)*1000000) > :'last_inc'::bigint
      and (:'p' = '' or patient = :'p') order by inserted_at" last_inc="$last_inc" p="$p")"
  while IFS='|' read -r mark at patient kind source subject severity id; do
    [ -n "$mark" ] || continue
    printf '%s  %-13s incident %s opened: %s %s %s (%s)\n' "$at" "$patient" "$id" "$kind" "$source" "$subject" "$severity"
    last_inc="$(num "$mark")"
  done <<<"$rows"
  rows="$(psql_q "select l.seq, to_char(l.at, 'HH24:MI:SS.MS'), $(clean "coalesce(t.patient, '?')"), $(clean "coalesce(t.runbook, '')"), $(clean l.event),
      regexp_replace(
      case l.event
        when 'proposed' then 'decision ' || t.decision || coalesce(' (' || (l.data->>'why') || ')', '') || ', executor ' || coalesce(t.executor, '')
        when 'apply_intent' then 'step ' || coalesce(l.data->>'step', '?') || ' ' || coalesce(l.data->>'remedy', '') || ' ' || coalesce((l.data->'params')::text, '')
        when 'applied' then 'step ' || coalesce(l.data->>'step', '?') || ' in ' || coalesce(l.data->>'duration_ms', '?') || ' ms'
        when 'verifying' then 'grace ' || coalesce(l.data->>'grace_ms', '?') || ' ms, settle ' || coalesce(l.data->>'settle_ms', '?') || ' ms'
        when 'kept' then 'verdict ' || coalesce(l.data->>'verdict', '')
        else left(l.data::text, 120)
      end, '[[:cntrl:]|]', ' ', 'g')
    from intent_log l left join treatments t on t.id = l.treatment_id
    where l.seq > :'last_seq'::bigint and (:'p' = '' or t.patient = :'p') order by l.seq" last_seq="$last_seq" p="$p")"
  while IFS='|' read -r seq at patient runbook event detail; do
    [ -n "$seq" ] || continue
    printf '%s  %-13s %-15s %-34s %s\n' "$at" "$patient" "$event" "$runbook" "$detail"
    last_seq="$(num "$seq")"
    case "$event" in kept | rolled_back | interrupted | rollback_failed | undo_failed | not_healthy) last_terminal="$event" ;; esac
  done <<<"$rows"
}

watch_events() {
  say "incident and treatment events (times UTC; Ctrl-C to stop)"
  marks
  last_inc=0
  last_seq=0
  local last=0
  while true; do
    events
    if [ $((SECONDS - last)) -ge 5 ]; then
      printf '%s      %s\n' "$(ts)" "$(e2e)"
      last=$SECONDS
    fi
    sleep 1
  done
}

# ---------------------------------------------------------------------- faults

svc_call() { # method service path
  local path="/api/v1/namespaces/shop-$2/services/$2:http/proxy$3"
  if [ "$1" = POST ]; then
    kubectl create --raw "$path" -f /dev/null
  else
    kubectl get --raw "$path"
  fi
}

# The fault's incidents (opened since inc0), with their treatments.
summary() { # inc0
  psql_q "select substr(i.id::text, 1, 8), $(clean i.patient), $(clean "i.kind || ' ' || i.source || coalesce(' ' || i.subject, '')"),
      i.signal_count, i.status,
      $(clean "coalesce((select string_agg(t.runbook || ' ' || t.state, ', ') from treatments t where t.incident_id = i.id), 'none')")
    from incidents i where floor(extract(epoch from i.inserted_at)*1000000) > :'inc0'::bigint order by i.inserted_at" inc0="$(num "$1")"
}

open_since() { # inc0
  psql_q "select count(*) from incidents where status = 'open' and floor(extract(epoch from inserted_at)*1000000) > :'inc0'::bigint" inc0="$(num "$1")"
}

report() { # incident-id full|short (short: the header and the treatments)
  if [ "$mode" = release ]; then
    # The id comes from the database: only a UUID goes into the rpc.
    [[ "$1" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || return 0
    healer_rpc "case Healer.Learning.CLI.run([\"report\", \"$1\"]) do {_, text} -> IO.puts(text) end" 2>/dev/null
  else
    dev_db_password
    (cd "$root/apps/healer" && MIX_ENV=dev DATABASE_URL="$(dev_database_url "$db")" \
      mix healer.learning report "$1" 2>/dev/null)
  fi |
    if [ "$2" = full ]; then cat; else awk '/^## Timeline/ { skip = 1 } /^## Treatments/ { skip = 0 } /^## Similar/ { skip = 1 } !skip'; fi |
    grep -v '^$' | sed 's/^/    /'
}

fault() {
  local name="${1:-}" svc path
  case "$name" in
    gateway) svc=checkout path=/fault/gateway ;;
    poison) svc=payments path=/fault/poison ;;
    bad_config) svc=notifications path=/fault/bad_config ;;
    crash_loop) svc=orders path=/fault/crash_loop ;;
    bad_deploy) svc=checkout path="" ;;
    clear)
      for s in "${services[@]}"; do printf '    %-13s %s\n' "$s" "$(svc_call POST "$s" /fault/clear)"; done
      return
      ;;
    *) die "fault: gateway | poison | bad_config | crash_loop | bad_deploy | clear" ;;
  esac
  marks
  local inc0="$last_inc"
  say "$(ts) before"
  note "$(e2e)"
  say "$(ts) fault $name on $svc"
  if [ "$name" = bad_deploy ]; then
    note "before: $(kubectl -n shop-checkout get deploy checkout -o jsonpath='revision {.metadata.annotations.deployment\.kubernetes\.io/revision}, RELEASE={.spec.template.spec.containers[0].env[?(@.name=="RELEASE")].value}')"
    kubectl -n shop-checkout set env deployment/checkout FAULT=crash RELEASE=v2 >/dev/null
    note "deployed revision $(kubectl -n shop-checkout get deploy checkout -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}'): RELEASE=v2 FAULT=crash (panics 3 s after start)"
  else
    note "status: $(svc_call POST "$svc" "$path")"
  fi
  say "the cascade, the heal and the recovery (times UTC; e2e = the load generator's last 10 s)"
  local deadline=$((SECONDS + ${HEALS_PLAYGROUND_FOLLOW:-300})) last=0 every=2 phase=heal
  last_terminal=""
  while [ $SECONDS -lt $deadline ]; do
    events
    if [ "$phase" = heal ] && [ -n "$last_terminal" ]; then
      phase=recover
      every=5
      printf '%s      treatment %s; waiting for every incident to close (45 s without signals)\n' "$(ts)" "$last_terminal"
    fi
    if [ $((SECONDS - last)) -ge $every ]; then
      printf '%s      %s\n' "$(ts)" "$(e2e)"
      last=$SECONDS
    fi
    if [ "$phase" = recover ] && [ "$(open_since "$inc0")" = 0 ]; then
      printf '%s      every incident closed\n' "$(ts)"
      break
    fi
    sleep 1
  done
  say "$(ts) after"
  if [ "$name" = bad_deploy ]; then
    note "now: $(kubectl -n shop-checkout get deploy checkout -o jsonpath='revision {.metadata.annotations.deployment\.kubernetes\.io/revision}, RELEASE={.spec.template.spec.containers[0].env[?(@.name=="RELEASE")].value} FAULT={.spec.template.spec.containers[0].env[?(@.name=="FAULT")].value}')"
  fi
  note "$svc: $(svc_call GET "$svc" /status)"
  note "$(e2e)"
  say "incidents of this fault: who signalled what, and what treated it"
  printf '    %-8s  %-13s %-62s %7s  %-6s  %s\n' incident patient "kind source subject" signals status treatment
  local rows
  rows="$(summary "$inc0")"
  while IFS='|' read -r id patient what n status treated; do
    [ -n "$id" ] || continue
    printf '    %-8s  %-13s %-62s %7s  %-6s  %s\n' "$id" "$patient" "$what" "$n" "$status" "$treated"
  done <<<"$rows"
  if [ "${HEALS_PLAYGROUND_REPORTS:-1}" = 1 ]; then
    [ "$mode" = release ] || mise_env
    say "the Scribe's reports (Healer.Learning report)"
    local rows
    rows="$(psql_q "select i.id, (select count(*) from treatments t where t.incident_id = i.id) from incidents i
      where status = 'closed' and floor(extract(epoch from i.inserted_at)*1000000) > :'inc0'::bigint
      order by 2 desc, i.inserted_at" inc0="$(num "$inc0")")"
    while IFS='|' read -r id treated; do
      [ -n "$id" ] || continue
      echo
      if [ "$treated" -gt 0 ]; then report "$id" full; else report "$id" short; fi
    done <<<"$rows"
  fi
}

# ---------------------------------------------------------------- status, tls

status() {
  say "pods"
  kubectl get pods -A -l 'heals.dev/patient' --no-headers 2>/dev/null | awk '{printf "    %-20s %-32s %s %s\n", $1, $2, $3, $4}'
  kubectl -n heals get pods --no-headers 2>/dev/null | awk '{printf "    %-20s %-32s %s %s\n", "heals", $1, $2, $3}'
  say "healer"
  if [ "$mode" = release ]; then
    if release_running; then
      note "$heals_version, container $healer_container, $(docker inspect -f '{{.State.Health.Status}}' "$healer_container")"
      sessions_release | sed 's/^/    /'
    else
      note "not running"
    fi
  else
    if pid="$(healer_pid)"; then note "from source, pid $pid, log $state/healer.log"; else note "not running"; fi
    grep -h "playground: session" "$state/healer.log" 2>/dev/null | sed 's/.*playground: /    /' | tail -12
  fi
  say "services"
  for s in "${services[@]}"; do printf '    %-13s %s\n' "$s" "$(svc_call GET "$s" /status 2>/dev/null || echo unreachable)"; done
  say "end to end (loadgen)"
  note "$(e2e)"
  note "since start: $(kubectl get --raw /api/v1/namespaces/shop-loadgen/services/loadgen:http/proxy/stats 2>/dev/null |
    python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)["total"], sort_keys=True))' 2>/dev/null || echo '?')"
}

tls_check() {
  say "the healer's TLS profile, probed with OpenSSL ($(openssl version | cut -d' ' -f1-2))"
  local c=(-connect "127.0.0.1:$port" -servername localhost -CAfile "$certs/ca.crt"
    -cert "$certs/patient-checkout.crt" -key "$certs/patient-checkout.key")
  local out
  out="$(openssl s_client "${c[@]}" -groups SecP384r1MLKEM1024 -brief </dev/null 2>&1 || true)"
  note "hybrid P-384 + ML-KEM-1024: $(echo "$out" | grep -E 'Protocol version|Negotiated TLS1.3 group|Ciphersuite' | sed 's/^ *//' | paste -sd ';' -)"
  out="$(openssl s_client "${c[@]}" -groups MLKEM1024 -brief </dev/null 2>&1 || true)"
  note "pure ML-KEM-1024:           $(echo "$out" | grep -E 'Negotiated TLS1.3 group' | sed 's/^ *//')"
  # P-384 alone is in the healer's profile on purpose (CNSA 1.0, for clients
  # without ML-KEM; libs/heal_protocol TLS); no heals probe or SDK offers it.
  if openssl s_client "${c[@]}" -groups P-384 -brief </dev/null >/dev/null 2>&1; then
    note "group P-384: accepted (the healer's CNSA 1.0 fallback; the probes offer only ML-KEM-1024 groups)"
  else
    note "group P-384: refused"
  fi
  for g in X25519 P-256 X25519MLKEM768; do
    if openssl s_client "${c[@]}" -groups "$g" -brief </dev/null >/dev/null 2>&1; then
      note "group $g: ACCEPTED (unexpected)"
    else
      note "group $g: refused"
    fi
  done
  if openssl s_client "${c[@]}" -tls1_2 -brief </dev/null >/dev/null 2>&1; then
    note "TLS 1.2: ACCEPTED (unexpected)"
  else
    note "TLS 1.2: refused"
  fi
  if curl -s -m 3 --http2-prior-knowledge "http://127.0.0.1:$port/" >/dev/null 2>&1; then
    note "plaintext HTTP/2: ANSWERED (unexpected)"
  else
    note "plaintext HTTP/2: no answer"
  fi
}

# ------------------------------------------------------------------------ main

cmd="${1:-}"
shift || true
case "$cmd" in
  up)
    need docker kubectl openssl rsync curl jq
    [ "$CLUSTER" = k3s ] || need kind
    docker info >/dev/null 2>&1 || die "Docker isn't running"
    # One healer at a time: the other mode's must go first.
    if [ "$mode" = release ] && healer_pid >/dev/null; then
      die "the healer from source is running (pid $(healer_pid)): ./playground.sh down first"
    elif [ "$mode" = source ] && release_running; then
      die "the released healer is running ($healer_container): ./playground.sh down first"
    fi
    echo "$mode" >"$state/mode"
    if [ "$mode" = release ]; then
      verify_images
    else
      say "from source: the healer and heal-k8s from $root (HEALS_FROM_SOURCE=1)"
    fi
    certificates
    policy
    start_healer
    create_cluster
    stage
    images
    deploy
    wait_linked
    wait_flow
    tls_check
    if [ "$mode" = release ]; then doctor || die "heals doctor reported a failure (above)"; fi
    say "up. Try: ./playground.sh fault gateway   (or poison, bad_config, crash_loop, bad_deploy)"
    ;;
  fault) need kubectl docker; fault "$@" ;;
  watch) need docker; watch_events ;;
  status) need kubectl; status ;;
  tls) need openssl curl; tls_check ;;
  policy)
    need docker jq
    if [ "$mode" = release ]; then
      policy
      if release_running && [ "$healer_changed" = 1 ]; then recreate_healer; fi
      release_running && note "policy in force: $(policy_loaded)"
    else
      policy
      [ "$healer_changed" = 0 ] || note "the healer from source reads it at start: ./playground.sh down, then HEALS_FROM_SOURCE=1 ./playground.sh up"
    fi
    ;;
  lift)
    [ "$mode" = release ] || die "lift uses the released healer's rpc; from source, in its shell: Healer.Healing.Security.lift(\"<patient>\", by: \"<you>\")"
    [[ "${1:-}" =~ ^[a-z][a-z0-9_-]{0,62}$ ]] || die "lift <patient>"
    lift "$1"
    ;;
  doctor)
    [ "$mode" = release ] || die "doctor runs against the released healer (from source, app's heals CLI: mix escript.build in apps/heals_cli)"
    doctor || die "heals doctor reported a failure (above)"
    ;;
  down)
    say "down"
    if [ "$CLUSTER" = k3s ]; then
      kubectl delete -f "$shop/deploy/namespaces.yaml" --ignore-not-found --wait=false >/dev/null 2>&1 || true
      note "the shop's namespaces deleted from the k3s cluster (the cluster stays)"
    elif command -v kind >/dev/null 2>&1 && grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)"; then
      kind delete cluster --name "$cluster" --kubeconfig "$KUBECONFIG" >/dev/null 2>&1
      note "cluster $cluster deleted"
    fi
    stop_healer_source
    stop_healer_release
    if [ -f "$state/started-postgres" ]; then
      docker compose -f "$root/tools/dev/compose.yml" stop >/dev/null
      rm -f "$state/started-postgres"
      note "dev Postgres stopped (its data is kept)"
    fi
    for s in "${services[@]}" heal-k8s loadgen; do
      docker images -q "heals-playground/$s" | sort -u | xargs docker rmi -f >/dev/null 2>&1 || true
    done
    if [ "$mode" = release ]; then
      note "images removed; the database is kept for inspection, in volume heals-playground_pgdata (drop it: docker volume rm heals-playground_pgdata)"
    else
      note "images removed; the $db database is kept for inspection (drop it: docker exec $pg dropdb -U heals $db)"
    fi
    ;;
  *) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 1 ;;
esac
