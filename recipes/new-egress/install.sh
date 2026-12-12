#!/usr/bin/env bash
# Hubble's flow metrics into Prometheus, the new-egress alert rule, and
# Alertmanager into heals. Cilium must already be the cluster's CNI
# (cluster.sh, before the playground comes up).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm jq
need_playground
kubectl -n kube-system get ds cilium >/dev/null 2>&1 ||
  die "Cilium isn't installed: this recipe needs a cluster made by $here/cluster.sh"
kubectl -n kube-system get svc hubble-metrics >/dev/null 2>&1 ||
  die "no hubble-metrics service: install Cilium with $here/cilium-values.yaml"
"$here/../../lib/alerting/install.sh"
"$here/../../lib/alerting/add-rules.sh" new-egress "$here/rules.yml"
