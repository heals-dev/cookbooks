#!/usr/bin/env bash
# After the response: what only a person undoes. Deletes heal-k8s's egress
# policy in shop-checkout (what its undo would do) and lifts checkout's
# security freeze by name (./playground.sh lift checkout:
# Healer.Healing.Security.lift/2 in the healer, recorded in the intent log
# as security_freeze_lifted). bad-deploy's rollback needs both: heal-k8s
# refuses to roll back a deployment it denied egress, and a frozen
# patient's treatments wait for approval.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl
need_release
undo_response checkout
