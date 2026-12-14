#!/usr/bin/env bash
# record-demo.sh NAME: one real run of a demo, recorded both ways at once:
# four terminal panes (asciinema, tools/record-panes.sh) and a timeline of
# the cluster and heals for the web player (tools/timeline.py). One run
# gives both, so they show the same events, and heals' budget (3 treatments
# per patient in 10 minutes) is spent once.
#
#   tools/record-demo.sh security-demo     # recipes/security-demo/{panes.cast,timeline.json}
#   tools/record-demo.sh bad-deploy        # recipes/bad-deploy/{panes.cast,timeline.json}
#
# Needs the playground up (CLUSTER=k3s for the security demo, with Cilium
# and the detectors installed: recipes/security-demo/README.md), tmux,
# asciinema 3 and python3. For the security demo, TARGET must be an address
# payments hasn't called in the last 30 minutes, or Hubble stays quiet
# (by design: it alerts on new destinations); the default picks one.
set -euo pipefail
top="$(cd "$(dirname "$0")/.." && pwd)"
name="${1:?usage: record-demo.sh security-demo|bad-deploy}"
dir="$top/recipes/$name"
[ -x "$dir/run.sh" ] || { echo "record-demo.sh: no recipes/$name/run.sh" >&2; exit 2; }

case "$name" in
  security-demo)
    export DEMO_NS=shop-payments DEMO_APP=payments DEMO_LOGS="${DEMO_LOGS:-falco:falco:app.kubernetes.io/name=falco}"
    # Public resolvers' addresses: the call only has to leave the cluster
    # (the demo says whether it was answered). The first not yet used from
    # this machine is taken; used ones are listed in demo-targets.
    used="${HEALS_PLAYGROUND_STATE:-$HOME/.cache/heals-playground}/demo-targets"
    if [ -z "${TARGET:-}" ]; then
      for t in 94.140.15.15 94.140.14.15 1.0.0.3 76.76.2.0 76.76.10.0 208.67.220.220 9.9.9.11 149.112.112.11; do
        grep -qx "$t" "$used" 2>/dev/null || { TARGET="$t"; break; }
      done
    fi
    : "${TARGET:?no unused TARGET left: set one}"
    export TARGET
    echo "$TARGET" >>"$used"
    ;;
  *)
    export DEMO_NS="${DEMO_NS:-shop-checkout}" DEMO_APP="${DEMO_APP:-checkout}"
    ;;
esac

tee_file="$(mktemp)"
trap 'rm -f "$tee_file"' EXIT
export DEMO_TEE="$tee_file"
rm -f "$dir/panes.cast" "$dir/timeline.json"
cd "$top"
python3 -I tools/timeline.py "recipes/$name/timeline.json" \
  "tools/record-panes.sh recipes/$name/panes.cast recipes/$name/run.sh"
echo "recorded: recipes/$name/panes.cast and recipes/$name/timeline.json"
