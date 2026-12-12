#!/usr/bin/env bash
# pin.sh [CHANGE-RECORD]: records checkout-flags' current data as known-good,
# the way a deploy pipeline would after a reviewed change: the SHA-256 of its
# data (sorted, compact JSON) in heals.dev/known-good-sha256 and the change
# record in heals.dev/change-record.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl jq shasum
record="${1:-CHG-$(date -u +%Y%m%d-%H%M%S)}"
sum="$(kubectl -n shop-checkout get configmap checkout-flags -o json | jq -cS '.data // {}' | shasum -a 256 | cut -d' ' -f1)"
kubectl -n shop-checkout annotate configmap checkout-flags --overwrite \
  "heals.dev/known-good-sha256=$sum" "heals.dev/change-record=$record" >/dev/null
note "checkout-flags known-good: sha256 $sum ($record)"
