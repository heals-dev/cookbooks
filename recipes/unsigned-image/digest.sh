#!/usr/bin/env bash
# Prints the digest the local registry serves for heals/checkout:shop.
set -euo pipefail
accept='application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json'
accept="$accept, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json"
headers="$(curl -sfI -H "Accept: $accept" http://localhost:5001/v2/heals/checkout/manifests/shop)"
awk -F': ' 'tolower($1) == "docker-content-digest" { gsub("\r", "", $2); print $2 }' <<<"$headers"
