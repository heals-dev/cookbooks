#!/usr/bin/env bash
# Someone turns checkout's fast-checkout flag on by hand: kubectl edit, no
# change record. (pin.sh is what a reviewed change would run afterwards.)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl jq
mark_break config-drift
flags="$(kubectl -n shop-checkout get configmap checkout-flags -o json |
  jq -r '.data["flags.flagd.json"]' | jq -c '.flags["fast-checkout"].defaultVariant = "on"')"
kubectl -n shop-checkout patch configmap checkout-flags --type merge \
  -p "$(jq -n --arg v "$flags" '{data: {"flags.flagd.json": $v}}')" >/dev/null
say "checkout-flags edited by hand: fast-checkout defaultVariant on, no change record"
