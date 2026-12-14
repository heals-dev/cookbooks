#!/usr/bin/env bash
# heals-feed.sh: what heals does, as it does it: each incident it opens and
# each entry it appends to its intent log (treatments proposed, approved,
# applied, verified, kept or rolled back, security freezes, evidence), one
# line each, from the healer's database. For a recording pane
# (tools/record-panes.sh); Ctrl-C stops it.
#
#   tools/heals-feed.sh            # from now on
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../lib/common.sh"

last="$(psql_q "select coalesce(max(seq), 0) from intent_log")"
since="$(db_now)"
seen=" "
dim=$'\033[2m' bold=$'\033[1m' red=$'\033[31m' green=$'\033[32m' yellow=$'\033[33m' off=$'\033[0m'

colour() {
  case "$1" in
    *kept* | *lifted*) printf '%s' "$green" ;;
    *refused* | *rolled_back* | *failed* | *security* | *freeze* | *quarantine* | *deny*) printf '%s' "$red" ;;
    *approv* | *proposed* | *apply* | *verif*) printf '%s' "$yellow" ;;
    *) printf '' ;;
  esac
}

printf '%swatching heals: incidents and intent log entries from now%s\n' "$dim" "$off"
while :; do
  # Incidents opened since the start, at heals' time of opening (first_seen_at
  # is the alert's own clock, which can differ from the healer's).
  while IFS='|' read -r id kind source sev at; do
    [ -n "$id" ] || continue
    case "$seen" in *" $id "*) continue ;; esac
    seen="$seen$id "
    printf '%s %sincident%s %s %s %s(%s)%s\n' "$at" "$bold" "$off" "$kind" "${source:0:48}" "$dim" "$sev" "$off"
  done < <(psql_q "select left(id::text, 8), kind, source, severity,
      to_char(inserted_at at time zone 'utc', 'HH24:MI:SS')
    from incidents where floor(extract(epoch from inserted_at) * 1000000) > :'since'::bigint
    order by inserted_at" since="$since")

  # The intent log, in order.
  while IFS='|' read -r seq at event patient what; do
    [ -n "$seq" ] || continue
    last="$seq"
    printf '%s %s%-18s%s %s %s%s%s\n' "$at" "$(colour "$event")" "$event" "$off" "$patient" "$dim" "${what:0:60}" "$off"
  done < <(psql_q "select l.seq, to_char(l.at at time zone 'utc', 'HH24:MI:SS'), l.event,
      coalesce(t.patient, l.data->>'patient', ''),
      coalesce(l.data->>'remedy', t.runbook, l.data->>'reason', '')
    from intent_log l left join treatments t on t.id = l.treatment_id
    where l.seq > :'last'::bigint order by l.seq limit 100" last="$last")
  sleep 0.5
done
