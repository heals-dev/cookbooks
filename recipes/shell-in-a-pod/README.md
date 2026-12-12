# Shell in a pod

Someone runs `kubectl exec -it` into the payments pod and gets a shell.
Two detectors see it, each on its own path to heals, and heals opens an
incident for payments from each:

- [Falco](https://falco.org/docs/) sees the shell start. The alert goes
  through [Falcosidekick](https://github.com/falcosecurity/falcosidekick) and
  Alertmanager.
- [Tetragon](https://tetragon.io/docs/) sees the shell run programs. Its
  metrics go through Prometheus and Alertmanager.

Install either one, or both.

## What you need

- The playground up: `./playground.sh up` from the cookbooks root.
- A kernel with BTF, for Falco's modern eBPF probe. Docker Desktop's
  kernel (7.0.14-linuxkit) has it, and so does Lima's Ubuntu 24.04 kernel
  (6.8).
- `kubectl`, `helm`, `jq`, `docker`, `script`.

## Run it

```sh
recipes/shell-in-a-pod/install.sh            # Prometheus and Alertmanager, then Falco and Falcosidekick
recipes/shell-in-a-pod/install-tetragon.sh   # and/or: Tetragon, its TracingPolicy and alert rule
recipes/shell-in-a-pod/break.sh              # kubectl exec -it into payments: id; uname -a
recipes/shell-in-a-pod/check.sh              # waits for heals' incident from Falco
recipes/shell-in-a-pod/check-tetragon.sh     # waits for heals' incident from Tetragon
```

Run `install.sh` again after each new `./playground.sh up`, because the
healer's ingest token changes with every run.

## What happens

1. **Detector.** Our Falco rule, `heals shell in a patient pod`, fires when
   a shell with a terminal starts in a container whose pod carries the
   `heals.dev/patient` label. Every shop pod carries it, and Falco's
   container plugin reads it from the container runtime.
2. **Alert.** Falcosidekick posts the event to Alertmanager's v2 API.
   - `heals_patient` is the pod's `heals.dev/patient` label (Falcosidekick
     `templatedfields`).
   - `heals_subject` is `pod/<name>`.
   - The event's other fields arrive as labels too: image digest, command
     line, user.
3. **heals.** Alertmanager's webhook sends the alert to the healer's
   `/ingest/alertmanager`, with the run's token. heals records a `vital`
   signal and opens an incident.

Seen on kind (Docker Desktop), 12 Dec 2026:

```
incident f5a3cc50-...: vital heals shell in a patient pod pod/payments-789466778b-lck6j (critical), open, 1 signals, opened by ingest:token
```

Recording: [demo.cast](demo.cast)

Two settings the recipe depends on:

- **`rule_matching: all`.** Falco's default rule `Terminal shell in
  container` matches the same event first. With the default `first`, our
  rule never fires.
- **Falcosidekick's `endpoint: /api/v2/alerts`.** Its default is `/api/v1/alerts`,
  which Alertmanager 0.27 and later no longer serve.

Falcosidekick can't post to heals directly. Its Alertmanager output sends a
JSON array of alerts, and heals takes the webhook format, so the alert goes
through a real Alertmanager.

On arm64, Falco also logs that its TOCTOU mitigation for `open` and `creat`
couldn't attach. It says detection isn't affected.

### Tetragon

1. **Detector.** The TracingPolicy `heals-shell-exec` hooks the kernel's
   exec check (`security_bprm_creds_for_exec`) in pods labelled
   `heals.dev/patient`. It keeps the execs whose caller is a shell: the
   shell running `id` and `uname`. Each match is counted in
   `tetragon_policy_events_total`, with the namespace, workload, pod and
   binary as labels. The policy doesn't match the exec *of* the shell
   because, under `kubectl exec`, runc makes that exec before the process
   belongs to the pod. Tetragon then counts it with no namespace or pod (seen
   on kind), so heals couldn't tell whose it is.
2. **Alert.** Prometheus scrapes Tetragon. The rule `TetragonShellExec`
   sets `heals_patient` from the namespace and `heals_subject` to
   `pod/<name>`.
3. **heals.** Alertmanager's webhook, as above.

Seen on kind (Docker Desktop), 12 Dec 2026. The kprobe loaded on Docker
Desktop's kernel:

```
tetragon_policy_events_total{binary="/usr/bin/sh",hook="kprobe:security_bprm_creds_for_exec",namespace="shop-payments",pod="payments-789466778b-955pq",policy="heals-shell-exec",workload="payments"} 2
incident 4898608b-...: vital TetragonShellExec pod/payments-789466778b-955pq (critical), open, 1 signals, opened by ingest:token
```

Tetragon's JSON events (the `export-stdout` container) carry more: the
full process tree and the binary's arguments. Shipping them to heals as
OTLP logs, through Fluent Bit or Vector, is the richer path. The metric is
enough to open the incident.

## What heals does

Today, heals opens the incident and keeps the Falco fields with the signal.
No runbook matches the signal, so heals proposes nothing. The alert expires
after 5 minutes, and the incident closes once it has been quiet.

The response design 23 describes is to treat this as security. heals would
ask for approval, capture evidence (pod spec, image digest, recent logs),
then quarantine the pod out of its Service while it keeps running for
forensics. That needs the security class, evidence capture and a
quarantine remedy, which heals doesn't have yet.

The closest remedy that exists is heal-k8s's `isolate_workload`. It cuts
the pod's traffic with a NetworkPolicy and leaves the pod running, but it
doesn't take the pod out of the Service. [runbook.exs](runbook.exs) writes
the response with it. It also notes that the playground's heal-k8s role
lacks the permissions to isolate (networkpolicies create and delete, pods
patch).

Both detectors also work on k3s v1.37.3+k3s1 in Lima (`CLUSTER=k3s`,
Ubuntu 24.04 kernel 6.8), 12 Dec 2026:

```
incident 5bde06ee-...: vital heals shell in a patient pod pod/payments-6b68d967f4-xxmcg (critical), open, 1 signals, opened by ingest:token
incident ecfd951e-...: vital TetragonShellExec pod/payments-6b68d967f4-xxmcg (critical), open, 1 signals, opened by ingest:token
```

## Files

- [falco-values.yaml](falco-values.yaml): Falco with the modern eBPF
  probe, our rule and Falcosidekick's Alertmanager output. Uses the
  falcosecurity/falco chart 9.2.2 (Falco 0.45.2, container plugin 0.7.6,
  Falcosidekick 2.35.1).
- [install.sh](install.sh): [lib/alerting/](../../lib/alerting/) (the
  prometheus-community/prometheus chart 31.2.0), then Falco. It fails if
  Falco can't open its eBPF probe.
- [tetragon-values.yaml](tetragon-values.yaml): the cilium/tetragon chart
  1.8.0, with metrics scraped by Prometheus.
- [tetragon-policy.yaml](tetragon-policy.yaml): the TracingPolicy.
- [tetragon-rules.yml](tetragon-rules.yml): the Prometheus alert rule.
- [install-tetragon.sh](install-tetragon.sh): lib/alerting, Tetragon, the
  policy and the rule.
- [check-tetragon.sh](check-tetragon.sh): asserts heals' incident from
  Tetragon.
- [break.sh](break.sh): the `kubectl exec -it`.
- [check.sh](check.sh): asserts heals' incident for payments, with that
  source, opened through HTTP ingest.
- [runbook.exs](runbook.exs): the response, planned.
