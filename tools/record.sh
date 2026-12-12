#!/usr/bin/env bash
# record.sh OUT.cast COMMAND...: records a real run with asciinema 3 (120x32,
# idle time capped at 1 s): each COMMAND is typed at a prompt, then run from
# the cookbooks root. Afterwards the cast's header loses its command and
# timestamp, $HOME is shown as ~, and the cast is refused if it still holds
# the user name, an ingest token or a key.
#
#   tools/record.sh recipes/poison-message/demo.cast recipes/poison-message/run.sh
set -euo pipefail
top="$(cd "$(dirname "$0")/.." && pwd)"
out="$1"
shift
case "$out" in /*) ;; *) out="$top/$out" ;; esac
command -v asciinema >/dev/null || { echo "record.sh: asciinema 3 is needed" >&2; exit 1; }
drive="$(mktemp)"
trap 'rm -f "$drive" "$out.tmp"' EXIT
{
  echo 'set -u'
  printf 'cd %q\n' "$top"
  echo 'clear'
  for c in "$@"; do
    printf 's=%q\n' "$c"
    # Written into the driver as is: it expands there, not here.
    # shellcheck disable=SC2016,SC2028
    echo 'printf "\033[1;32m\$\033[0m "; for ((i = 0; i < ${#s}; i++)); do printf "%s" "${s:i:1}"; sleep 0.03; done; sleep 0.4; printf "\n"'
    printf '%s\n' "$c"
    echo 'sleep 1'
  done
  echo 'sleep 1'
} >"$drive"
env -i PATH="$PATH" TERM=xterm-256color LANG=en_US.UTF-8 HOME="$HOME" \
  ${CLUSTER:+CLUSTER="$CLUSTER"} ${KUBECONFIG:+KUBECONFIG="$KUBECONFIG"} \
  asciinema rec --overwrite --headless --idle-time-limit 1 --window-size 120x32 \
  -c "bash --norc --noprofile $drive" "$out.tmp" >/dev/null
python3 -I - "$out.tmp" "$out" "$HOME" "$(id -un)" <<'PY'
import json, sys
src, dst, home, user = sys.argv[1:]
lines = open(src).read().splitlines()
head = json.loads(lines[0])
for k in ("command", "timestamp", "env"):
    head.pop(k, None)
body = "\n".join(lines[1:]).replace(home, "~")
open(dst, "w").write(json.dumps(head) + "\n" + body + "\n")
PY
# The secrets this machine's playground holds: none may appear in a cast.
state="${HEALS_PLAYGROUND_STATE:-$HOME/.cache/heals-playground}"
app="${HEALS_APP_DIR:-$top/../app}"
bad=""
for f in "$state/ingest.token" "$state/cosign/password" "$app/tools/dev/keys/postgres.password" \
  "$app/tools/dev/keys/intent_log.key" "$app/tools/dev/keys/ingest.token"; do
  v="$(cat "$f" 2>/dev/null || true)"
  [ -n "$v" ] && grep -qF "$v" "$out" && bad="$bad $(basename "$f")"
done
grep -q "/Users/" "$out" && bad="$bad /Users"
grep -qiw "$(id -un)" "$out" && bad="$bad user-name"
grep -qE 'PRIVATE KEY|BEGIN PUBLIC KEY|Bearer [A-Za-z0-9]' "$out" && bad="$bad key-or-bearer"
if [ -n "$bad" ]; then
  mv "$out" "${TMPDIR:-/tmp}/$(basename "$out").rejected"
  echo "record.sh: $out holds:$bad; moved to ${TMPDIR:-/tmp} for a look, not kept" >&2
  exit 1
fi
python3 -I - "$out" <<'PY'
import json, sys
t = 0.0
for line in open(sys.argv[1]).read().splitlines()[1:]:
    if line.startswith("["):
        t += json.loads(line)[0]
print(f"record.sh: {sys.argv[1]}: {t:.0f} s of playback")
PY
