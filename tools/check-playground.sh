#!/usr/bin/env bash
# Checks playground.sh's safety properties (moved here from heals-dev/app's
# tools/dev/check-dev-scripts.sh with the playground):
#
#   1. it parses (bash -n), and the scripts here pass shellcheck (if installed)
#   2. it starts its healer with an ingest token (made 0600) and no plaintext
#      link or tokenless ingest: pods reach the host's loopback. From source
#      that is start_healer_source; the release's healer (compose.yaml) has
#      only what heals init wrote, is published on 127.0.0.1 only, and runs
#      only an image by digest that cosign verified
#   3. it builds no SQL from shell values
#   4. its psql_q keeps hostile values data (needs heals-dev/app's dev
#      Postgres running; skipped without)
set -euo pipefail
top="$(cd "$(dirname "$0")/.." && pwd)"
pg_sh="$top/playground.sh"
fail=0
bad() { echo "FAIL: $*"; fail=1; }
ok() { echo "ok:   $*"; }

bash -n "$pg_sh" || bad "playground.sh does not parse"
ok "playground.sh parses"
if command -v shellcheck >/dev/null; then
  (cd "$top" && shellcheck -x playground.sh lib/*.sh lib/*/*.sh recipes/*/*.sh tools/*.sh) || bad "shellcheck"
  ok "shellcheck"
else
  echo "skip: shellcheck missing"
fi

healer_env="$(sed -n '/^start_healer_source() {/,/^}/p' "$pg_sh")"
# The literal text is what's checked, so it is in single quotes on purpose.
# shellcheck disable=SC2016
case "$healer_env" in *'HEALS_INGEST_TOKEN="$(cat "$token_file")"'*) ;; *) bad "playground.sh starts its healer without an ingest token" ;; esac
case "$healer_env" in *'umask 077'*) ;; *) bad "playground.sh's ingest token file is not made 0600" ;; esac
if echo "$healer_env" | grep -vE '^[[:space:]]*#' | grep -nE 'HEALS_(INSECURE_LOOPBACK|INGEST_INSECURE_LOOPBACK)'; then
  bad "playground.sh opts its healer into plaintext"
fi
ok "playground.sh: ingest token, no plaintext"

compose="$top/polyglot-shop/healer/compose.yaml"
if grep -nE 'HEALS_(INSECURE_LOOPBACK|INGEST_INSECURE_LOOPBACK)' "$compose"; then
  bad "compose.yaml opts the released healer into plaintext"
fi
if grep -E '^ *- "[^"]*:[0-9]+"' "$compose" | grep -v '"127\.0\.0\.1:'; then
  bad "compose.yaml publishes a port off loopback"
fi
grep -qE '^healer_image=docker\.io/[^ ]+@sha256:[0-9a-f]{64}$' "$pg_sh" || bad "playground.sh's healer_image isn't pinned by digest"
grep -qE '^heal_k8s_image=docker\.io/[^ ]+@sha256:[0-9a-f]{64}$' "$pg_sh" || bad "playground.sh's heal_k8s_image isn't pinned by digest"
verify="$(sed -n '/^verify_images() {/,/^}/p' "$pg_sh")"
# shellcheck disable=SC2016
case "$verify" in *'cosign verify "$img" --certificate-identity "$signer" --certificate-oidc-issuer'*) ;; *) bad "playground.sh doesn't verify the release images" ;; esac
up="$(sed -n '/^  up)$/,/^    ;;$/p' "$pg_sh")"
case "$up" in *verify_images*start_healer*) ;; *) bad "playground.sh starts the release before verifying it" ;; esac
ok "release: images pinned by digest and verified before they run, loopback only, no plaintext"

# Shell values inside SQL: '$x' or > $x.
if grep -nE "psql[^_].* -c |(select|where|from| and | or ).*('\\\$[A-Za-z_{]|[<>=] \\\$[A-Za-z_0-9{])" "$pg_sh"; then
  bad "playground.sh builds SQL from shell values"
fi
ok "playground.sh: parameterised SQL"

if docker exec heals-dev-postgres-1 true 2>/dev/null; then
  # Used by the psql_q taken from playground.sh below.
  # shellcheck disable=SC2034
  pg=heals-dev-postgres-1 db=heals_dev
  eval "$(sed -n '/^psql_q() {/,/^}/p;/^clean() /p;/^num() /p' "$pg_sh")"
  evil=$'x\n1; select 1\' --'
  out="$(psql_q "select $(clean ":'v'"), :'n'::bigint + 1" v="$evil|y" n=41)"
  [ "$out" = "x 1; select 1' -- y|42" ] || bad "psql_q: [$out]"
  psql_q "select :'n'::bigint" n="1; select 2" >/dev/null && bad "psql_q took SQL as a number"
  [ "$(num '1; drop')" = 0 ] || bad "num"
  ok "psql_q: values stay data"
else
  echo "skip: no dev Postgres"
fi

[ "$fail" = 0 ] && echo "all playground checks passed"
exit "$fail"
