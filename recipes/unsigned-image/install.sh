#!/usr/bin/env bash
# The local registry, a test cosign key for this run, the good checkout image
# pushed and signed, checkout switched to it, Kyverno's ImageValidatingPolicy
# (Audit) with the run's public key, and the alert path into heals.
#
# The key pair is made once per playground state, outside this repository:
# $HEALS_PLAYGROUND_STATE/cosign (default ~/.cache/heals-playground/cosign),
# with a random password next to it, all mode 0600.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm jq docker cosign curl python3
need_playground
"$here/registry.sh"
"$here/../../lib/alerting/install.sh"
"$here/../../lib/kyverno/install.sh"

keys="$heals_state/cosign"
if [ ! -f "$keys/cosign.key" ]; then
  say "a cosign key pair for this run ($keys)"
  (umask 077 && mkdir -p "$keys" && od -An -tx1 -N24 /dev/urandom | tr -d ' \n' >"$keys/password")
  (cd "$keys" && umask 077 && COSIGN_PASSWORD="$(cat password)" cosign generate-key-pair >/dev/null 2>&1)
fi

say "the good checkout image, pushed and signed"
img="heals-playground/checkout:$(cat "$heals_state/tag-checkout")"
docker image inspect "$img" >/dev/null 2>&1 || die "no $img here: run ./playground.sh up"
docker tag "$img" localhost:5001/heals/checkout:shop
docker push -q localhost:5001/heals/checkout:shop >/dev/null
digest="$("$here/digest.sh")"
COSIGN_PASSWORD="$(cat "$keys/password")" cosign sign --yes --key "$keys/cosign.key" \
  --tlog-upload=false --new-bundle-format=false --use-signing-config=false \
  --sign-container-identity heals-registry:5000/heals/checkout \
  "localhost:5001/heals/checkout@$digest" >/dev/null 2>&1 || die "cosign sign failed"
printf '%s\n' "$digest" >"$heals_state/checkout-signed-digest"
note "signed $digest (the known-good digest, kept in $heals_state/checkout-signed-digest)"

say "ImageValidatingPolicy heals-signed-images (Audit)"
pub="$(sed 's/^/            /' "$keys/cosign.pub")"
python3 -I -c 'import sys; print(open(sys.argv[1]).read().replace("@COSIGN_PUBLIC_KEY@", sys.argv[2]))' \
  "$here/policy.yaml" "$pub" | kubectl apply -f - >/dev/null
kubectl wait imagevalidatingpolicy/heals-signed-images --for=jsonpath='{.status.conditionStatus.ready}'=true \
  --timeout=120s >/dev/null

say "checkout runs heals-registry:5000/heals/checkout:shop (pulled each start)"
kubectl -n shop-checkout patch deployment checkout --type json -p '[
  {"op": "replace", "path": "/spec/template/spec/containers/0/image", "value": "heals-registry:5000/heals/checkout:shop"},
  {"op": "replace", "path": "/spec/template/spec/containers/0/imagePullPolicy", "value": "Always"}]' >/dev/null
kubectl -n shop-checkout rollout status deploy/checkout --timeout=180s >/dev/null
"$here/../../lib/alerting/add-rules.sh" unsigned-image "$here/rules.yml"
