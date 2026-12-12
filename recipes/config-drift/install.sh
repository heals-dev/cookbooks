#!/usr/bin/env bash
# checkout's flag ConfigMap, pinned as known-good; the drift watcher; and
# Alertmanager (lib/alerting) to carry its alerts to heals.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm jq shasum
need_playground
"$here/../../lib/alerting/install.sh"
say "ConfigMap shop-checkout/checkout-flags, pinned"
kubectl apply -f "$here/configmap.yaml" >/dev/null
"$here/pin.sh" CHG-install
say "drift watcher (heals-drift/drift-watch)"
kubectl apply -f "$here/watcher.yaml" >/dev/null
kubectl -n heals-drift create configmap heals-drift-watch --from-file=watch.sh="$here/watch.sh" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n heals-drift rollout restart deploy/drift-watch >/dev/null
kubectl -n heals-drift rollout status deploy/drift-watch --timeout=180s >/dev/null
note "$(kubectl -n heals-drift get pods --no-headers)"
