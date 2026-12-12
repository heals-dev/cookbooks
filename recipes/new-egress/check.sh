#!/usr/bin/env bash
# Asserts that heals received a signal, into an incident for checkout from the Hubble alert
# (source HubbleNewEgress, subject none, sent through HTTP ingest) after its
# break.sh ran (or within the last WINDOW minutes, default 5). Waits up to 4 minutes: scrape, rule
# evaluation and Alertmanager's group_wait.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker
since="$(since_break new-egress)"
say "waiting for heals' incident: patient checkout, source HubbleNewEgress"
row="$(wait_incident checkout HubbleNewEgress "$since" 240)" || die "no incident"
IFS='|' read -r id kind source subject severity status signals opener <<<"$row"
note "incident $id: $kind $source $subject ($severity), $status, $signals signals, opened by $opener"
case "$opener" in ingest:*) ;; *) die "the incident wasn't opened by HTTP ingest (opener $opener)" ;; esac
say "ok: Hubble -> Prometheus -> Alertmanager -> heals"
