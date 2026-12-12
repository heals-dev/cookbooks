#!/usr/bin/env bash
# Asserts that heals received a signal, into an incident for checkout from the Kyverno alert
# (source KyvernoPrivilegedContainer, sent through HTTP ingest) after its
# break.sh ran (or within the last WINDOW minutes, default 5). Waits up to 4 minutes for it: the alert
# needs a Prometheus scrape, a rule evaluation and Alertmanager's group_wait.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker
since="$(since_break privileged-deploy)"
say "waiting for heals' incident: patient checkout, source KyvernoPrivilegedContainer"
row="$(wait_incident checkout KyvernoPrivilegedContainer "$since" 240)" || die "no incident"
IFS='|' read -r id kind source subject severity status signals opener <<<"$row"
note "incident $id: $kind $source $subject ($severity), $status, $signals signals, opened by $opener"
case "$opener" in ingest:*) ;; *) die "the incident wasn't opened by HTTP ingest (opener $opener)" ;; esac
say "ok: Kyverno -> Prometheus -> Alertmanager -> heals"
