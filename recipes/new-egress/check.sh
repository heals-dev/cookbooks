#!/usr/bin/env bash
# The response to break.sh's new destination, from Hubble's alert (source
# HubbleNewEgress, through Prometheus and Alertmanager's ingest token),
# checked end to end: a security incident, checkout frozen for auto-heal,
# checkout/new_egress's treatment waiting for approval with capture_evidence
# first; approved with the heals CLI (deny_egress is reversible: one
# person); then evidence kept, checkout's egress denied but to payments and
# notifications (and DNS, and the healer), the destination blocked (Hubble
# says DROPPED), the shop serving, the treatment kept and checkout still
# frozen. At the end, cleanup.sh (KEEP=1 skips it).
#
# Looks only at signals after break.sh ran (or within the last WINDOW
# minutes, default 5); waits up to 4 minutes for the alert.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl jq
need_release
since="$(since_break new-egress)"
egress_response checkout "${TARGET:-1.1.1.1}" "$since"
if [ "${KEEP:-0}" != 1 ]; then
  say "cleanup (KEEP=1 skips it)"
  "$here/cleanup.sh"
fi
[ "$fail" = 0 ] || die "a check failed (above)"
say "ok: Hubble -> Prometheus -> Alertmanager -> heals: security incident, approved, evidence, egress denied, destination dropped, shop serving"
