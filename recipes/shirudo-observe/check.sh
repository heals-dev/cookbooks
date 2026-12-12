#!/usr/bin/env bash
# Run where heals' database is (here: the playground's dev Postgres, or
# HEALS_PG_CONTAINER and HEALS_DB). Asserts that heals received a signal for
# HEALS_PATIENT from Shirudo (source "shirudo", the service name) within the
# last WINDOW minutes (default 5). Waits up to 3 minutes. UNTESTED.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker
patient="${HEALS_PATIENT:?set HEALS_PATIENT, as on the lab VM}"
since="$(since_break shirudo-observe)"
say "waiting for heals' signal: patient $patient, source shirudo"
row="$(wait_incident "$patient" shirudo "$since" 180)" || die "no signal"
IFS='|' read -r id kind source subject severity status signals opener <<<"$row"
note "incident $id: $kind $source $subject ($severity), $status, $signals signals, opened by $opener"
case "$opener" in ingest:*) ;; *) die "the incident wasn't opened by HTTP ingest (opener $opener)" ;; esac
say "ok: Shirudo kernel-obs -> collector -> heals"
