#!/usr/bin/env bash
# Asserts that heals received a signal, into an incident for checkout from the drift watcher's
# alert (source ConfigMapDrift, subject configmap/checkout-flags, sent
# through HTTP ingest) within the last WINDOW minutes (default 5).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker
since="$(since_break config-drift)"
say "waiting for heals' incident: patient checkout, source ConfigMapDrift"
row="$(wait_incident checkout ConfigMapDrift "$since" 180)" || die "no incident"
IFS='|' read -r id kind source subject severity status signals opener <<<"$row"
note "incident $id: $kind $source $subject ($severity), $status, $signals signals, opened by $opener"
case "$opener" in ingest:*) ;; *) die "the incident wasn't opened by HTTP ingest (opener $opener)" ;; esac
say "ok: drift watcher -> Alertmanager -> heals"
