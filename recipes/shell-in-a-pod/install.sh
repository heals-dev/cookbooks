#!/usr/bin/env bash
# Falco (modern eBPF) and Falcosidekick, Falcosidekick into Alertmanager,
# Alertmanager into heals' Alertmanager webhook.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl helm
need_playground
"$here/../../lib/alerting/install.sh"
say "Falco (falcosecurity/falco 9.2.2, Falco 0.45.2, Falcosidekick 2.35.1) in falco"
helm repo add falcosecurity https://falcosecurity.github.io/charts >/dev/null 2>&1 || true
helm upgrade --install falco falcosecurity/falco --version 9.2.2 -n falco --create-namespace \
  -f "$here/falco-values.yaml" --wait --timeout 8m >/dev/null
logs="$(kubectl -n falco logs ds/falco -c falco 2>&1 || true)"
if ! grep -q 'Opening .*modern BPF probe' <<<"$logs"; then
  tail -30 <<<"$logs" >&2
  die "Falco didn't open its modern eBPF probe (see above): this kernel may lack BTF or the needed eBPF features"
fi
note "$(grep -m1 'Opening .*modern BPF probe' <<<"$logs")"
