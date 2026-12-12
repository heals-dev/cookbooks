#!/usr/bin/env bash
# add-rules.sh NAME FILE: puts a recipe's Prometheus alert rules into the
# heals-rules ConfigMap (key NAME.yml) and waits until Prometheus has loaded
# that version. The rule group's name gets the file's hash appended, so the
# wait sees the new version and not an earlier one still loaded.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../common.sh"
need kubectl jq shasum
name="$1" file="$2"
group="$(awk '/- name:/ { print $3; exit }' "$file")"
rev="$(shasum -a 256 "$file" | cut -c1-8)"
rules="$(awk -v g="$group" -v r="$rev" '!done && $0 ~ "- name: " g "$" { sub(g "$", g "-" r); done = 1 } 1' "$file")"
patch="$(jq -n --arg k "$name.yml" --arg v "$rules" '{data: {($k): $v}}')"
kubectl -n monitoring patch configmap heals-rules --type merge -p "$patch" >/dev/null
say "waiting for Prometheus to load rule group $group-$rev (the kubelet syncs ConfigMaps within about a minute)"
for _ in $(seq 1 60); do
  if jq -e --arg g "$group-$rev" '.data.groups[] | select(.name == $g)' >/dev/null 2>&1 <<<"$(kubectl get --raw \
    "/api/v1/namespaces/monitoring/services/prometheus-server:80/proxy/api/v1/rules" 2>/dev/null)"; then
    note "loaded"
    exit 0
  fi
  sleep 5
done
die "Prometheus didn't load $group-$rev (kubectl -n monitoring logs deploy/prometheus-server -c configmap-reload)"
