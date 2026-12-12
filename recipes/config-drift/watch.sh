#!/bin/sh
# The drift watcher's loop, run in the cluster (alpine/k8s image: kubectl,
# jq, curl). Every 15 s it lists the ConfigMaps labelled heals.dev/drift-watch
# and compares the SHA-256 of each one's data with its
# heals.dev/known-good-sha256 annotation, which pin.sh sets with a change
# record. A mismatch is a change nobody recorded: it posts an alert to
# Alertmanager's v2 API, for the ConfigMap's heals.dev/patient, and repeats
# it while the drift lasts (each alert ends 2 minutes after its last post).
set -eu
am="${ALERTMANAGER:-http://prometheus-alertmanager.monitoring.svc:9093}"
while true; do
  kubectl get configmaps -A -l heals.dev/drift-watch=true -o json | jq -c '.items[]' | while read -r cm; do
    ns="$(echo "$cm" | jq -r .metadata.namespace)"
    name="$(echo "$cm" | jq -r .metadata.name)"
    patient="$(echo "$cm" | jq -r '.metadata.labels["heals.dev/patient"] // empty')"
    want="$(echo "$cm" | jq -r '.metadata.annotations["heals.dev/known-good-sha256"] // empty')"
    record="$(echo "$cm" | jq -r '.metadata.annotations["heals.dev/change-record"] // empty')"
    have="$(echo "$cm" | jq -cS '.data // {}' | sha256sum | cut -d' ' -f1)"
    [ -n "$patient" ] && [ -n "$want" ] || continue
    [ "$have" = "$want" ] && continue
    echo "drift: $ns/$name sha256 $have, known-good $want (last change record: ${record:-none})"
    jq -n --arg p "$patient" --arg ns "$ns" --arg n "$name" --arg have "$have" --arg want "$want" \
      --arg rec "$record" --arg ends "$(date -u -d @$(( $(date +%s) + 120 )) +%Y-%m-%dT%H:%M:%SZ)" \
      '[{labels: {alertname: "ConfigMapDrift", heals_patient: $p, heals_subject: ("configmap/" + $n),
                  namespace: $ns, severity: "warning"},
         annotations: {summary: ("ConfigMap " + $ns + "/" + $n + " changed with no change record"),
                       sha256: $have, known_good_sha256: $want, last_change_record: $rec},
         endsAt: $ends}]' |
      curl -sf -XPOST -H 'Content-Type: application/json' --data-binary @- "$am/api/v2/alerts" >/dev/null ||
      echo "posting to $am failed"
  done
  sleep 15
done
