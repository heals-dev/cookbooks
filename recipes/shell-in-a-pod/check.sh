#!/usr/bin/env bash
# The response to break.sh's shell, from Falco's alert, checked end to end:
# heals' incident for payments (source: the Falco rule's name, through
# Alertmanager's ingest token) is a security incident, payments is frozen
# for auto-heal, and security/shell_in_pod's treatment waits for approval
# with capture_evidence first. The playground's two approvers approve it
# (quarantine_pod is forward-only: two people) with the heals CLI; then
# evidence is kept, the pod's egress denied, the pod out of the payments
# Service and still running, the shop serving, the treatment kept and
# payments still frozen. At the end, cleanup.sh undoes the containment and
# lifts the freeze (KEEP=1 leaves it all for inspection).
#
# Looks only at signals after break.sh ran (or within the last WINDOW
# minutes, default 5). Exits non-zero if any check fails.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl jq
need_release
since="$(since_break shell-in-a-pod)"
# Falcosidekick names the alert (alertname) after the Falco rule.
shell_response security/shell_in_pod "${SOURCE:-heals shell in a patient pod}" "$since"
if [ "${KEEP:-0}" != 1 ]; then
  say "cleanup (KEEP=1 skips it)"
  "$here/cleanup.sh"
fi
[ "$fail" = 0 ] || die "a check failed (above)"
say "ok: Falco -> Falcosidekick -> Alertmanager -> heals: security incident, approved by two people, evidence, egress denied, quarantined, shop serving"
