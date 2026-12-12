# Config drift

Someone edits a patient's ConfigMap by hand, with no change record: they
turn on checkout's `fast-checkout` feature flag with `kubectl edit`. A
small watcher in the cluster compares the ConfigMap's content with the hash
recorded at the last reviewed change, sees the difference, and alerts
through Alertmanager. heals then receives a signal for checkout.

## What you need

- The playground up: `./playground.sh up` from the cookbooks root.
- `kubectl`, `helm`, `jq`, `shasum`, `docker`.

## Run it

```sh
recipes/config-drift/install.sh    # the ConfigMap, pinned as known-good; the watcher; Alertmanager
recipes/config-drift/break.sh      # the hand edit
recipes/config-drift/check.sh      # waits for heals' signal
recipes/config-drift/pin.sh CHG-1234   # what a reviewed change would do instead: record the new hash
```

## What happens

1. **Known-good.** [configmap.yaml](configmap.yaml) is checkout's flag
   configuration, in flagd's format, labelled `heals.dev/patient: checkout`
   and `heals.dev/drift-watch: "true"`. [pin.sh](pin.sh) records the
   SHA-256 of its data (sorted, compact JSON) in the annotation
   `heals.dev/known-good-sha256`, with the change record in
   `heals.dev/change-record`. That is the step a deploy pipeline would run
   after a reviewed change.
2. **Detector.** The watcher ([watch.sh](watch.sh), in
   [watcher.yaml](watcher.yaml)) is one pod that may only read ConfigMaps.
   Every 15 s it hashes each watched ConfigMap's data. A hash that differs
   from `heals.dev/known-good-sha256` is a change nobody recorded.
3. **Alert.** For each drifted ConfigMap, the watcher posts an alert to
   Alertmanager's v2 API:
   - `alertname: ConfigMapDrift`;
   - `heals_patient` from the ConfigMap's `heals.dev/patient`;
   - `heals_subject: configmap/<name>`;
   - both hashes and the last change record in the annotations.

   It posts again every 15 s while the drift lasts. Alertmanager's webhook
   sends the alert to heals.

Seen on kind, 12 Dec 2026. The watcher's hash of the pinned content
matched the one `pin.sh` recorded on the Mac, so there was no false drift.
After the edit, the watcher logged:

```
drift: shop-checkout/checkout-flags sha256 aae1ee32..., known-good dbf55e47... (last change record: CHG-install)
```

heals then opened:

```
incident 8125faaf-...: vital ConfigMapDrift configmap/checkout-flags (warning), open, 1 signals, opened by ingest:token
```

Recording: [demo.cast](demo.cast)

This watcher is deliberately simple. It trusts the annotation, so anyone
who may edit the ConfigMap can also re-pin it. A real setup keeps the
known-good hash where the editor can't reach it, such as the Git commit
the deploy came from. A Kyverno policy can also catch the edit at
admission, but only by refusing it or recording it. It can't tell a
reviewed change from a hand edit without the same kind of change record.

## What heals does

Today, heals receives the signal and opens an incident for checkout. No
runbook matches the signal, so heals proposes nothing.

The response is to put the ConfigMap back to its known-good content and
verify the hash. heal-k8s has no remedy for that. Its only ConfigMap remedy
is `set_flag`, which sets one flagd flag's variant or state, reversibly.
When the drift is a flag flip, as here, that is the closest response, and
[runbook.exs](runbook.exs) uses it with the known-good variant written in.
A real revert needs a remedy, part of the drift pack, that holds the
known-good content itself, writes it back whole and checks the hash
afterwards. heals doesn't have it yet.

## On VMs: AIDE or auditd

On a host, the same check is a file-integrity tool. AIDE compares files
with its database, and auditd records writes to watched paths, such as
`-w /etc/nginx/nginx.conf -p wa`. Either one's report, shipped as OTLP logs
with `heals.patient` set (an OpenTelemetry Collector's filelog receiver,
as in [shirudo-observe](../shirudo-observe/README.md)), reaches heals the
same way. Restoring the file needs a host-side executor. This variant is
untested.

## Files

- [configmap.yaml](configmap.yaml): checkout's flag ConfigMap.
- [pin.sh](pin.sh): records the known-good hash and a change record.
- [watch.sh](watch.sh): the watcher's loop.
- [watcher.yaml](watcher.yaml): the watcher's namespace, read-only RBAC
  and Deployment (alpine/k8s 1.34.1, pinned by digest).
- [install.sh](install.sh): [lib/alerting/](../../lib/alerting/), the
  ConfigMap pinned, and the watcher.
- [break.sh](break.sh): the hand edit.
- [check.sh](check.sh): asserts heals' signal for checkout, with source
  `ConfigMapDrift`, received through HTTP ingest after the break.
- [runbook.exs](runbook.exs): the closest response, `set_flag`, planned.
