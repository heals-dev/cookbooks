#!/usr/bin/env bash
# checkout sends to an address it never used: an ephemeral container in the
# checkout pod (it shares the pod's network, so Hubble sees the checkout
# workload) fetches http://${TARGET:-1.1.1.1}/.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl
mark_break new-egress
target="${TARGET:-1.1.1.1}"
pod="$(kubectl -n shop-checkout get pods -l heals.dev/patient=checkout -o jsonpath='{.items[0].metadata.name}')"
say "shop-checkout/$pod -> http://$target/ (ephemeral container, busybox 1.37.0)"
kubectl -n shop-checkout debug "$pod" --profile=restricted --image=busybox:1.37.0 -q -i -- \
  sh -c "wget -q -T 5 -O /dev/null http://$target/ && echo 'connected' || echo 'no answer (the flow is still seen)'"
