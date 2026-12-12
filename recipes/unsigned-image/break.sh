#!/usr/bin/env bash
# Pushes an unsigned checkout image under the same tag (the good image plus
# one label, so a new digest nobody signed) and rolls checkout out onto it.
# Kyverno is in Audit mode, so it runs.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need docker kubectl curl
mark_break unsigned-image
say "an unsigned image as heals/checkout:shop"
printf 'FROM localhost:5001/heals/checkout:shop\nLABEL dev.heals.cookbooks.unsigned="%s"\n' "$(date +%s)" |
  docker build -q -t localhost:5001/heals/checkout:shop - >/dev/null
docker push -q localhost:5001/heals/checkout:shop >/dev/null
note "the tag now names $("$here/digest.sh"); signed was $(cat "$heals_state/checkout-signed-digest" 2>/dev/null || echo '?')"
kubectl -n shop-checkout rollout restart deploy/checkout >/dev/null
kubectl -n shop-checkout rollout status deploy/checkout --timeout=180s >/dev/null
note "running: $(kubectl -n shop-checkout get pods -l heals.dev/patient=checkout -o jsonpath='{.items[0].status.containerStatuses[0].imageID}')"
