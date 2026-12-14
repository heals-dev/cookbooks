#!/usr/bin/env bash
# Prometheus and Alertmanager in namespace monitoring, Alertmanager sending
# to the playground healer's Alertmanager webhook over TLS with its own
# ingest token: the release's alertmanager sender (heals init), whose
# principal the shop's policy names in its security rules and security
# runbooks. From source the one ingest token, random per run: after
# `playground.sh down` and `up`, run this again to refresh the Secret.
# Idempotent.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../common.sh"
need kubectl helm
need_playground

say "Prometheus and Alertmanager (prometheus-community/prometheus 31.2.0) in monitoring"
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f - >/dev/null
token="$heals_state/alertmanager.token"
[ -s "$token" ] || token="$heals_state/ingest.token"
kubectl -n monitoring create secret generic heals-ingest --from-file=token="$token" \
  --from-file=ca.crt="$heals_state/ca.crt" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n monitoring get configmap heals-rules >/dev/null 2>&1 ||
  kubectl -n monitoring create configmap heals-rules >/dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
sed "s#@HEALS_HOST@#$heals_host#; s#@HEALS_INGEST_PORT@#$heals_ingest_port#" "$here/values.yaml" |
  helm upgrade --install prometheus prometheus-community/prometheus --version 31.2.0 \
    -n monitoring -f - --wait --timeout 5m >/dev/null
# A refreshed token reaches Alertmanager when its pod restarts.
kubectl -n monitoring rollout restart statefulset/prometheus-alertmanager >/dev/null
kubectl -n monitoring rollout status statefulset/prometheus-alertmanager --timeout=120s >/dev/null
note "Alertmanager -> https://$heals_host:$heals_ingest_port/ingest/alertmanager (token from $token, CA $heals_state/ca.crt)"
