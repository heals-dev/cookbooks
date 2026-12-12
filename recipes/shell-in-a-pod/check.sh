#!/usr/bin/env bash
# Asserts that heals received a signal, into an incident for payments from the Falco event
# (source: the Falco rule's name, sent through HTTP ingest) after its
# break.sh ran (or within the last WINDOW minutes, default 5). Waits up to 2 minutes.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker
since="$(since_break shell-in-a-pod)"
# Falcosidekick names the alert (alertname) after the Falco rule.
source_name="${SOURCE:-heals shell in a patient pod}"
say "waiting for heals' incident: patient payments, source $source_name"
row="$(wait_incident payments "$source_name" "$since" 120)" || die "no incident"
IFS='|' read -r id kind source subject severity status signals opener <<<"$row"
note "incident $id: $kind $source $subject ($severity), $status, $signals signals, opened by $opener"
case "$opener" in ingest:*) ;; *) die "the incident wasn't opened by HTTP ingest (opener $opener)" ;; esac
say "ok: Falco -> Falcosidekick -> Alertmanager -> heals"
