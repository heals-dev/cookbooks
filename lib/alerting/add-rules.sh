#!/usr/bin/env bash
# add-rules.sh NAME FILE: puts a recipe's Prometheus alert rules into the
# heals-rules ConfigMap (key NAME.yml) and waits until Prometheus has loaded
# them.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../common.sh"
need kubectl jq
name="$1" file="$2"
patch="$(jq -n --arg k "$name.yml" --rawfile v "$file" '{data: {($k): $v}}')"
kubectl -n monitoring patch configmap heals-rules --type merge -p "$patch" >/dev/null
group="$(awk '/- name:/ { print $3; exit }' "$file")"
say "waiting for Prometheus to load rule group $group (the kubelet syncs ConfigMaps within about a minute)"
for _ in $(seq 1 60); do
  if kubectl get --raw "/api/v1/namespaces/monitoring/services/prometheus-server:80/proxy/api/v1/rules" 2>/dev/null |
    jq -e --arg g "$group" '.data.groups[] | select(.name == $g)' >/dev/null; then
    note "loaded"
    exit 0
  fi
  sleep 5
done
die "Prometheus didn't load $group (kubectl -n monitoring logs deploy/prometheus-server -c prometheus-server-configmap-reload)"
