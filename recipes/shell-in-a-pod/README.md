# Shell in a pod

Someone runs `kubectl exec -it` into the payments pod and gets a shell.
Falco sees the shell start, and Falcosidekick posts the event to
Alertmanager. Alertmanager forwards it to heals, which opens an incident
for payments.

```
Falco (modern eBPF) -> Falcosidekick -> Alertmanager /api/v2/alerts
  -> Alertmanager webhook -> heals /ingest/alertmanager (heals_patient=payments)
```

Falcosidekick's Alertmanager output posts to Alertmanager's own API, as a
JSON array of alerts. heals' endpoint takes the webhook format, an object
with `alerts` and a status per alert. So the event goes through a real
Alertmanager, the same one the other recipes use
([lib/alerting](../../lib/alerting)).

## What's here

| File | What it is |
|---|---|
| `falco-values.yaml` | Falco with the modern eBPF probe, our rule, `rule_matching: all`, and Falcosidekick's Alertmanager output |
| `install.sh` | Prometheus and Alertmanager, then Falco. It fails if Falco can't open its eBPF probe. |
| `break.sh` | `kubectl exec -it` into the payments pod, running `id; uname -a` |
| `check.sh` | Waits for heals' incident: patient `payments`, source `heals shell in a patient pod`, opened by an ingest token |
| `runbook.exs` | The response design 23 describes, as a runbook. It needs features heals doesn't have yet (see below). |

Pinned versions: falcosecurity/falco chart 9.2.2 (Falco 0.45.2, container
plugin 0.7.6, Falcosidekick 2.35.1) and prometheus-community/prometheus
chart 31.2.0.

## The rule

`heals shell in a patient pod` fires when a shell starts with a terminal in
a container whose pod carries the `heals.dev/patient` label. Every shop pod
carries it. Falco's container plugin reads pod labels from the container
runtime, so neither the k8smeta plugin nor the metacollector is needed.
Falcosidekick turns the event into alert labels:

- `heals_patient` is the pod's `heals.dev/patient` label;
- `heals_subject` is `pod/<name>`.

Both come from a `templatedfields` setting, because Alertmanager label names
can't hold the brackets of `k8s.pod.label[heals.dev/patient]`. The rest of
the event's fields (image digest, command line, user, namespace) arrive as
labels too, and heals keeps them with the signal.

Two details from testing:

- **`rule_matching: all` is required.** Falco's default rule `Terminal shell
  in container` matches the same event first. With the default
  `rule_matching: first`, our rule never fires.
- **Falcosidekick needs `endpoint: /api/v2/alerts`.** Its default is
  `/api/v1/alerts`, and Alertmanager 0.27 and later serve only v2.

## Prerequisites

- The playground is up: `tools/dev/playground.sh up` in heals-dev/app.
- A kernel with BTF, for Falco's modern eBPF probe. Docker Desktop's
  (7.0.14-linuxkit) has it. So does Lima's Ubuntu 24.04 kernel (6.8).
- `kubectl`, `helm`, `jq`, `docker`, `script`.

## Run it

```sh
recipes/shell-in-a-pod/install.sh
recipes/shell-in-a-pod/break.sh
recipes/shell-in-a-pod/check.sh
```

After each new `playground.sh up`, run `install.sh` again: the ingest token
changes with every run.

## What heals does

The alert becomes a `vital` signal: patient `payments`, source `heals shell
in a patient pod`, subject `pod/<name>`, severity `critical` (Falcosidekick
maps Falco's `CRITICAL` priority). heals opens an incident for it. No
runbook matches the signal, so heals proposes nothing. The alert expires
after 5 minutes (`expireafter`), and the incident closes once it has been
quiet.

Tested on kind (Docker Desktop, kernel 7.0.14-linuxkit), 12 Dec 2026.
Falco opened its modern eBPF probe. Its TOCTOU mitigation for the `open`
and `creat` tracepoints couldn't attach on arm64, which Falco says doesn't
affect detection. heals opened:

```
incident f5a3cc50-...: vital heals shell in a patient pod pod/payments-789466778b-lck6j (critical), open, 1 signals, opened by ingest:token
```

The response design 23 describes is to treat this as security: ask for
approval, capture evidence (pod spec, image digest, recent logs), then
quarantine the pod out of its service while it keeps running for
forensics. Responding that way needs the security class, evidence capture
and a quarantine remedy, which heals doesn't have yet. The closest remedy
that exists is heal-k8s's `isolate_workload`. It cuts the pod's traffic
with a NetworkPolicy and leaves the pod running, but it doesn't take the
pod out of the Service's endpoints. `runbook.exs` uses it. It also records
that the playground's heal-k8s role lacks the permissions to isolate
(networkpolicies create and delete, pods patch).

Tetragon would be a second detector for the same event. It isn't in this
recipe yet, and it is untested.

## On k3s

`CLUSTER=k3s` with your kubeconfig on a k3s context. Alertmanager then
sends to 192.168.5.2 (Lima's host address). Falco's CRI collector already
lists k3s's containerd socket (`/run/k3s/containerd/containerd.sock`).
Written, untested on k3s, because the shop doesn't run there yet.
