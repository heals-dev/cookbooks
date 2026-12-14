#!/usr/bin/env bash
# record-panes.sh OUT.cast COMMAND: records a real run in four panes, so
# the cluster can be seen reacting while the recipe runs:
#
#   +----------------------------+----------------------------+
#   | the recipe (COMMAND)       | pods: kubectl get pods -w  |
#   |                            +----------------------------+
#   |                            | the app's own logs         |
#   |                            +----------------------------+
#   |                            | heals: incidents, intent   |
#   |                            | log (tools/heals-feed.sh)  |
#   +----------------------------+----------------------------+
#
#   tools/record-panes.sh recipes/bad-deploy/panes.cast recipes/bad-deploy/run.sh
#   DEMO_NS=shop-payments DEMO_APP=payments tools/record-panes.sh ...
#
# DEMO_NS / DEMO_APP: the namespace and app label to watch (default
# shop-checkout / checkout). DEMO_TEE: also append the recipe's output to
# this file (tools/timeline.py reads it, so one run gives both recordings).
# Needs tmux and asciinema 3. The cast goes
# through the same checks as tools/record.sh: no user name, home path,
# token or key may appear in it.
set -euo pipefail
top="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:?usage: record-panes.sh OUT.cast COMMAND}"
cmd="${2:?usage: record-panes.sh OUT.cast COMMAND}"
case "$out" in /*) ;; *) out="$top/$out" ;; esac
ns="${DEMO_NS:-shop-checkout}"
app="${DEMO_APP:-checkout}"
cols="${DEMO_COLS:-200}" rows="${DEMO_ROWS:-50}"
for t in tmux asciinema kubectl; do command -v "$t" >/dev/null || { echo "record-panes.sh: $t is needed" >&2; exit 1; }; done

session="heals-demo-$$"
work="$(mktemp -d)"
trap 'tmux kill-session -t "$session" 2>/dev/null || true; rm -rf "$work"; rm -f "$out.tmp"' EXIT

# Each pane's program, as a small script (no quoting through tmux).
cat >"$work/recipe.sh" <<EOF
cd $(printf %q "$top")
s=$(printf %q "$cmd")
printf '\033[1;32m\$\033[0m '; for ((i = 0; i < \${#s}; i++)); do printf '%s' "\${s:i:1}"; sleep 0.03; done; sleep 0.4; printf '\n'
if [ -n "\${DEMO_TEE:-}" ]; then bash -c "\$s" 2>&1 | tee -a "\$DEMO_TEE"; code=\${PIPESTATUS[0]}; else bash -c "\$s"; code=\$?; fi
echo "\$code" >$(printf %q "$work/exit")
sleep 4
tmux kill-session -t $session
EOF
cat >"$work/pods.sh" <<EOF
printf '\033[2mkubectl -n $ns get pods -w\033[0m\n'
# The pane's own width: a longer line would wrap and break the table.
exec kubectl -n $ns get pods -w 2>&1 | cut -c1-\$(( \$(tput cols) - 1 ))
EOF
cat >"$work/logs.sh" <<EOF
# Follows every pod of the app, picking up new ones (a rollout, a restart).
printf '\033[2mkubectl -n $ns logs -l app=$app -f\033[0m\n'
while :; do
  kubectl -n $ns logs -l app=$app -f --prefix --tail=2 --max-log-requests=20 2>/dev/null | cut -c1-\$(( \$(tput cols) - 1 ))
  sleep 1
done
EOF
cat >"$work/heals.sh" <<EOF
exec $(printf %q "$top/tools/heals-feed.sh")
EOF

env_args=(env -i PATH="$PATH" TERM=xterm-256color LANG=en_US.UTF-8 HOME="$HOME"
  ${CLUSTER:+CLUSTER="$CLUSTER"} ${KUBECONFIG:+KUBECONFIG="$KUBECONFIG"}
  ${HEALS_PLAYGROUND_STATE:+HEALS_PLAYGROUND_STATE="$HEALS_PLAYGROUND_STATE"}
  ${DEMO_TEE:+DEMO_TEE="$DEMO_TEE"} ${TARGET:+TARGET="$TARGET"} ${PACE:+PACE="$PACE"}
  ${HEALS_APP_DIR:+HEALS_APP_DIR="$HEALS_APP_DIR"} ${HEALS_SDK_DIR:+HEALS_SDK_DIR="$HEALS_SDK_DIR"})

unset TMUX
"${env_args[@]}" tmux -f /dev/null new-session -d -s "$session" -x "$cols" -y "$rows" "bash --norc --noprofile $work/recipe.sh"
tmux set -t "$session" status off
tmux set -t "$session" pane-border-status top
tmux set -t "$session" pane-border-format ' #{pane_title} '
tmux select-pane -t "$session:0.0" -T "recipe"
tmux split-window -h -t "$session:0.0" -l 50% "bash --norc --noprofile $work/pods.sh"
tmux select-pane -T "pods ($ns)"
tmux split-window -v -t "$session:0.1" -l 66% "bash --norc --noprofile $work/logs.sh"
tmux select-pane -T "logs (app=$app)"
tmux split-window -v -t "$session:0.2" -l 50% "bash --norc --noprofile $work/heals.sh"
tmux select-pane -T "heals"
tmux select-pane -t "$session:0.0"

"${env_args[@]}" asciinema rec --overwrite --headless --idle-time-limit 1 --window-size "${cols}x${rows}" \
  -c "tmux attach -t $session" "$out.tmp" >/dev/null || true
[ -s "$out.tmp" ] || { echo "record-panes.sh: nothing recorded" >&2; exit 1; }

python3 -I - "$out.tmp" "$out" "$HOME" <<'PY'
import json, sys
src, dst, home = sys.argv[1:]
lines = open(src).read().splitlines()
head = json.loads(lines[0])
for k in ("command", "timestamp", "env"):
    head.pop(k, None)
body = "\n".join(lines[1:]).replace(home, "~")
open(dst, "w").write(json.dumps(head) + "\n" + body + "\n")
PY

# The same refusals as tools/record.sh.
state="${HEALS_PLAYGROUND_STATE:-$HOME/.cache/heals-playground}"
bad=""
while IFS= read -r f; do
  v="$(cat "$f" 2>/dev/null || true)"
  [ -n "$v" ] && grep -qF "$v" "$out" && bad="$bad $(basename "$f")"
done < <(find "$state" -name '*.token' -o -name 'password' 2>/dev/null)
grep -q "/Users/" "$out" && bad="$bad /Users"
grep -qiw "$(id -un)" "$out" && bad="$bad user-name"
grep -qE 'PRIVATE KEY|BEGIN PUBLIC KEY|Bearer [A-Za-z0-9]' "$out" && bad="$bad key-or-bearer"
if [ -n "$bad" ]; then
  mv "$out" "${TMPDIR:-/tmp}/$(basename "$out").rejected"
  echo "record-panes.sh: $out holds:$bad; moved to ${TMPDIR:-/tmp} for a look, not kept" >&2
  exit 1
fi
echo "$out"
code="$(cat "$work/exit" 2>/dev/null || echo 1)"
[ "$code" = 0 ] || echo "record-panes.sh: the recipe exited $code" >&2
exit "$code"
