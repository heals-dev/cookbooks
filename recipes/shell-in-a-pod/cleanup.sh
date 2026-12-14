#!/usr/bin/env bash
# After the response, once the forensics are done: what only a person
# undoes. Deletes heal-k8s's egress policies in shop-payments, deletes the
# quarantined pod (its ReplicaSet replaced it already), scales payments back
# to 1 replica, and lifts payments' security freeze by name
# (./playground.sh lift payments: Healer.Healing.Security.lift/2 in the
# healer, recorded in the intent log as security_freeze_lifted).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
# shellcheck source=lib/security.sh
source "$here/../../lib/security.sh"
need docker kubectl
need_release
undo_response payments
kubectl -n shop-payments scale deploy/payments --replicas=1 >/dev/null
note "payments scaled back to 1 replica"
