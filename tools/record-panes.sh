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
# With DEMO_DETECTORS (say "falco tetragon hubble"), each detector gets its
# own pane along the bottom, showing what it saw in DEMO_NS as it saw it:
#
#   +----------------------------+----------------------------+
#   | the recipe                 | pods / app logs / heals    |
#   +---------+---------+--------+-------------+--------------+
#   | falco   | tetragon         | hubble (traffic out)       |
#   +---------+------------------+----------------------------+
#
# Next to OUT.cast goes OUT.layout.json: each pane's place in the terminal
# (columns and rows), so a player can point at a pane.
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
for t in tmux asciinema kubectl jq perl; do command -v "$t" >/dev/null || { echo "record-panes.sh: $t is needed" >&2; exit 1; }; done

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
# The detectors' own events, one short line each, with the pod by its short
# id (the end of its name, as in the pods pane). Each line is stamped with the
# time it arrived (UTC, like heals'): the detectors' own clocks can differ.
# Every stream is retried: a dropped connection must not empty a pane.
# Expanded by each pane's own shell, not here.
# shellcheck disable=SC2016
fit='w=$(tmux display -p -t "$TMUX_PANE" "#{pane_width}" 2>/dev/null); export W=$(( ${w:-80} - 1 ))'
# Stamps each line with its arrival time and cuts it to W visible
# characters, keeping its colors (cut would count the escape codes).
cat >"$work/clip.pl" <<'EOF'
$| = 1;
while (<STDIN>) {
  chomp; my @t = gmtime; my ($o, $n) = ("", 0);
  $_ = sprintf("%02d:%02d:%02d %s", @t[2, 1, 0], $_);
  while (/\G(\e\[[0-9;]*m|.)/gs) { my $t = $1; if ($t =~ /^\e/) { $o .= $t } elsif ($n < $ENV{W}) { $o .= $t; $n++ } }
  print "$o\e[0m\n";
}
EOF
cat >"$work/falco.sh" <<EOF
$fit
printf '\033[2mFalco: rules that matched in $ns\033[0m\n'
while :; do
  kubectl -n falco logs ds/falco -c falco -f --since=1s 2>/dev/null |
    jq -R --unbuffered -r --arg ns $ns 'fromjson? | select(.output_fields["k8s.ns.name"] == \$ns)
      | "\(if .priority == "Critical" then "\u001b[31m" else "" end)\(.rule)\u001b[0m \u001b[2mpod \(.output_fields["k8s.pod.name"] | split("-") | last), \(.output_fields["proc.name"])\u001b[0m"' |
    perl $work/clip.pl
  sleep 1
done
EOF
cat >"$work/tetragon.sh" <<EOF
$fit
printf '\033[2mTetragon: programs started in $ns\033[0m\n'
while :; do
  kubectl -n kube-system exec ds/tetragon -c tetragon -- tetra getevents -o json --namespace $ns 2>/dev/null |
    jq -R --unbuffered -r 'fromjson? | (.process_exec // .process_kprobe) as \$e | select(\$e)
      | select((\$e.process.binary // "") | startswith("/proc/self") | not)
      | "\(if .process_kprobe then "\u001b[31mmatched\u001b[0m " else "" end)\(\$e.process.binary | split("/") | last) \(\$e.process.arguments // "" | gsub("\\\\s+"; " ") | .[0:24]) \u001b[2mpod \(\$e.process.pod.name // "-" | split("-") | last), from \(\$e.parent.binary // "" | split("/") | last | if startswith("containerd-shim") then "runtime" else . end)\u001b[0m"' |
    perl $work/clip.pl
  sleep 1
done
EOF
cat >"$work/hubble.sh" <<EOF
$fit
printf '\033[2mHubble: $ns calling out of the cluster\033[0m\n'
while :; do
  kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe -f --from-namespace $ns --to-identity world -o compact 2>/dev/null |
    perl -ne 'BEGIN { \$| = 1 }
      next if /:174(43|80|90) /; next unless /Flags: SYN\)/;
      next unless /^\w+ +\d+ \S+ \S+?-(\w+):\d+ .*?(?:->|<>|x>) (\S+) .*?(FORWARDED|DROPPED)/;
      printf "pod %s -> %s %s\n", \$1, \$2, \$3 eq "DROPPED" ? "\e[31mDROPPED\e[0m" : \$3;' |
    perl $work/clip.pl
  sleep 1
done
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
run() { echo "bash --norc --noprofile $work/$1.sh"; }
split() { tmux split-window -P -F '#{pane_id}' "$@"; }
recipe="$(tmux display -p -t "$session:0.0" '#{pane_id}')"
tmux select-pane -t "$recipe" -T "recipe"
read -r -a detectors <<<"${DEMO_DETECTORS:-}"
n=${#detectors[@]}
if [ "$n" -gt 0 ]; then
  # The detectors in a row along the bottom, equal widths.
  last="$(split -v -t "$recipe" -l "${DEMO_DETECTOR_ROWS:-15}" "$(run "${detectors[0]}")")"
  tmux select-pane -t "$last" -T "${detectors[0]}"
  for ((i = 1; i < n; i++)); do
    last="$(split -h -t "$last" -l "$(( 100 * (n - i) / (n - i + 1) ))%" "$(run "${detectors[i]}")")"
    tmux select-pane -t "$last" -T "${detectors[i]}"
  done
fi
pods="$(split -h -t "$recipe" -l 50% "$(run pods)")"
tmux select-pane -t "$pods" -T "pods ($ns)"
if [ "$n" -gt 0 ]; then
  logs="$(split -v -t "$pods" -l 70% "$(run logs)")"
  tmux select-pane -t "$logs" -T "logs (app=$app)"
  heals="$(split -v -t "$logs" -l 75% "$(run heals)")"
else
  logs="$(split -v -t "$pods" -l 66% "$(run logs)")"
  tmux select-pane -t "$logs" -T "logs (app=$app)"
  heals="$(split -v -t "$logs" -l 50% "$(run heals)")"
fi
tmux select-pane -t "$heals" -T "heals"
tmux select-pane -t "$recipe"

# Where each pane is, by the first word of its title.
tmux list-panes -t "$session" -F '#{pane_title}|#{pane_left}|#{pane_top}|#{pane_width}|#{pane_height}' |
  python3 -I -c '
import json, sys
cols, rows, out = sys.argv[1:]
panes = {}
for line in sys.stdin:
    title, *box = line.rstrip("\n").split("|")
    panes[title.split()[0]] = [int(v) for v in box]
json.dump({"cols": int(cols), "rows": int(rows), "panes": panes}, open(out, "w"), indent=1)
' "$cols" "$rows" "${out%.cast}.layout.json"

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
