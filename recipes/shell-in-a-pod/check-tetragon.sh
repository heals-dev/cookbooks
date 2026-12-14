#!/usr/bin/env bash
# The response to break.sh's shell, from Tetragon's alert (source
# TetragonShellExec, through Prometheus and Alertmanager), checked as
# check.sh does Falco's: a security incident, payments frozen, the
# security/shell_in_pod_tetragon treatment waiting for approval with
# evidence first, then approved and checked end to end. With Falco installed
# too, its treatment (check.sh) usually contains the pod first: this one is
# then a duplicate and is denied, with that reason. At the end, cleanup.sh
# (KEEP=1 skips it).
#
# Looks only at signals after break.sh ran (or within the last WINDOW
# minutes, default 5); waits up to 4 minutes for the alert (scrape, rule
# evaluation and Alertmanager's group_wait).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl jq
need_release
since="$(since_break shell-in-a-pod)"
shell_response security/shell_in_pod_tetragon TetragonShellExec "$since"
if [ "${KEEP:-0}" != 1 ]; then
  say "cleanup (KEEP=1 skips it)"
  "$here/cleanup.sh"
fi
[ "$fail" = 0 ] || die "a check failed (above)"
say "ok: Tetragon -> Prometheus -> Alertmanager -> heals: security incident, frozen, answered"
