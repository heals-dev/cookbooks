# Shell in a pod

Someone runs `kubectl exec -it` into the payments pod and gets a shell.
Two detectors see it, each on its own path to heals, and heals opens a
security incident for payments from each, freezes payments for auto-heal,
and proposes the response: capture evidence, deny the pod's egress, take
the pod out of its Service while it keeps running for forensics. Two
people approve it, and heal-k8s carries it out.

- [Falco](https://falco.org/docs/) sees the shell start. The alert goes
  through [Falcosidekick](https://github.com/falcosecurity/falcosidekick) and
  Alertmanager.
- [Tetragon](https://tetragon.io/docs/) sees the shell run programs. Its
  metrics go through Prometheus and Alertmanager.

Install either one, or both.

## What you need

- The playground up from the release: `./playground.sh up` from the
  cookbooks root (the response needs its approvals API and rpc; from
  source, `HEALS_FROM_SOURCE=1`, only the detection runs).
- A kernel with BTF, for Falco's modern eBPF probe. Docker Desktop's
  kernel (7.0.14-linuxkit) has it, and so does Lima's Ubuntu 24.04 kernel
  (6.8).
- `kubectl`, `helm`, `jq`, `docker`, `script`.

## Run it

```sh
recipes/shell-in-a-pod/install.sh            # Prometheus and Alertmanager, then Falco and Falcosidekick
recipes/shell-in-a-pod/install-tetragon.sh   # and/or: Tetragon, its TracingPolicy and alert rule
recipes/shell-in-a-pod/break.sh              # kubectl exec -it into payments: id; uname -a
recipes/shell-in-a-pod/check.sh              # Falco's incident, approved and contained, checked; then cleanup.sh
recipes/shell-in-a-pod/check-tetragon.sh     # Tetragon's: a duplicate once Falco's contained the pod, denied
recipes/shell-in-a-pod/cleanup.sh            # undo the containment, lift the freeze (the checks run it; KEEP=1 skips)
```

Alertmanager sends with its own ingest token (sender `alertmanager`, which
`heals init` keeps from one `up` to the next). From source
(`HEALS_FROM_SOURCE=1`) the token is new with every `up`: run `install.sh`
again after each.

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
   `/ingest/alertmanager`, with Alertmanager's ingest token. heals records
   a `vital` signal and opens an incident. The response is under [What
   heals does](#what-heals-does).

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
   `pod/<name>`. It fires for 3 minutes after the pod's last match, as
   one alert: a second shell in the same pod within that time is no new
   signal. It resolves before Alertmanager would send it again.
3. **heals.** Alertmanager's webhook, as above.

The policy leaves out the container's own process tree (`matchPIDs`: PID 1
and what it forks): a program's own shell scripts aren't a shell someone
opened. Without it, the orders release, which starts through `sh`, counted
as a shell in the orders pod at every start, and heals proposed to
quarantine it. A `kubectl exec` process is started next to PID 1, so it
still counts; so does `kubectl debug` into an ephemeral container that
shares the pod's processes (`--target`), but not one with its own (there
the shell is PID 1).

Seen on kind (Docker Desktop), 12 Dec 2026, before the response existed
(the kprobe loads on Docker Desktop's kernel):

```
tetragon_policy_events_total{binary="/usr/bin/sh",hook="kprobe:security_bprm_creds_for_exec",namespace="shop-payments",pod="payments-789466778b-955pq",policy="heals-shell-exec",workload="payments"} 2
```

Tetragon's JSON events (the `export-stdout` container) carry more: the
full process tree and the binary's arguments. Shipping them to heals as
OTLP logs, through Fluent Bit or Vector, is the richer path. The metric is
enough to open the incident.

## What heals does

The shop's policy ([polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json),
signed and read by the healer at start) has a security rule: a signal from
Alertmanager's ingest token with the source `heals shell in a patient pod`
(Falco's rule) or `TetragonShellExec` is a security signal. So, for each
alert:

1. **Security incident.** The incident is a security incident, by rule.
   payments is **frozen for auto-heal**: until a person lifts it, every
   treatment of payments, by any executor, waits for approval.
2. **The response waits for people.** The runbook for the source
   (`security/shell_in_pod` for Falco, `security/shell_in_pod_tetragon`
   for Tetragon; patient `*`, executor `probe:k8s`, sender Alertmanager's
   principal) proposes, for `{{subject}}`, the pod:
   - `deny_egress` on the pod (no DNS): heal-k8s labels the pod and makes
     a NetworkPolicy that denies its egress but to the healer's probe link
     (`--isolation-keep-egress`), so its own probe keeps reporting;
   - `quarantine_pod`: the labels its Service and ReplicaSet select it by
     come off (recorded on the pod), so the Service drops it and the
     ReplicaSet starts a replacement, while the pod keeps running for
     forensics. Its egress is denied first, by a label that stays: heal-k8s
     refuses a quarantine that would take a pod out of a policy's hold.

   The healer puts `capture_evidence` first: the pod spec, image digests,
   the NetworkPolicies that select it, and (heal-k8s runs with
   `--evidence-logs` in the playground) the last 50 log lines of each
   container, redacted best-effort. `quarantine_pod` is forward-only, so
   the request needs **two approvers**: the playground's `playground` and
   `security` (both made by `heals init`).
3. **Approval.** `check.sh` approves with the heals CLI in the healer's
   container, each approver's token on stdin, by the steps hash the API
   shows (`heals approvals`, `heals approve <id> --steps-hash <hash>`).
   It scales payments to 2 replicas first, so the shop keeps serving
   while one pod is quarantined.
4. **Containment.** heal-k8s runs the steps in order; the evidence is kept
   in the healer's database (`treatment_evidence`), its SHA-384 in the
   intent log, before the next step is sent.
5. **Kept.** A containment is kept whatever the verdict after the settle
   window, and payments stays frozen: only a person lifts it
   (`./playground.sh lift payments`, which calls
   `Healer.Healing.Security.lift/2` in the healer and is recorded in the
   intent log). `cleanup.sh` does that, deletes the egress policy and the
   quarantined pod, and scales payments back.

Seen on k3s v1.37.3+k3s1 in Lima with Cilium 1.20.5, healer and heal-k8s
v0.1.1, 14 Dec 2026 (`check.sh`, times UTC):

```
==> kubectl exec -it into shop-payments/payments-569779d9b5-kwvkh: sh -c 'id; uname -a'
uid=65532 gid=65532 groups=65532
Linux payments-569779d9b5-kwvkh 6.8.0-106-generic #106-Ubuntu SMP PREEMPT_DYNAMIC Fri Mar  6 07:44:40 UTC 2026 aarch64 GNU/Linux
==> waiting for heals' incident: patient payments, source heals shell in a patient pod
    incident fcabf3dd: vital heals shell in a patient pod pod/payments-569779d9b5-kwvkh (critical), opened by ingest:ef3e341e7f5e
    ok    opened by Alertmanager's ingest token (ingest:ef3e341e7f5e)
==> heals: a security incident, auto-heal frozen, a treatment waiting for approval
    treatment c3f46f88 (security/shell_in_pod) for incident fcabf3dd: awaiting_approval
      0. capture_evidence {"workload": "pod/payments-569779d9b5-kwvkh"}
      1. deny_egress {"dns": false, "workload": "pod/payments-569779d9b5-kwvkh"}
      2. quarantine_pod {"workload": "pod/payments-569779d9b5-kwvkh"}
    ok    the treatment is a security one
    ok    it waits for approval
    ok    evidence comes first (capture_evidence)
    ok    payments is frozen for auto-heal (03:06:49 fcabf3dd)
    payments scaled to 2 replicas, so it keeps serving while one is quarantined
==> approval (the heals CLI in the healer's container; quarantine is forward-only: two people)
    playground: heals approve 48445c37 --steps-hash 4dd178d7dc85... -> pending, 1 more needed
    security: heals approve 48445c37 --steps-hash 4dd178d7dc85... -> approved, 0 more needed
      03:06:49.489 proposed needs_approval
      03:06:49.494 approval_requested needs 2 approval(s)
      03:06:57.556 approval by playground
      03:06:58.359 approval by security
      03:06:58.362 approved by playground, security
      03:06:58.365 apply_intent step 0 capture_evidence
      03:06:58.391 evidence step 0: 3296 bytes, sha384 500abbe4097659df...
      03:06:58.392 applied step 0 in 15 ms
      03:06:58.393 apply_intent step 1 deny_egress
      03:06:58.422 applied step 1 in 20 ms
      03:06:58.425 apply_intent step 2 quarantine_pod
      03:06:58.581 applied step 2 in 102 ms
      03:06:58.583 verifying grace 10000 ms, settle 30000 ms
==> what heals did
    evidence: 0 3296 500abbe4097659df true (step bytes sha384 logs_captured)
    ok    evidence was captured before anything changed
    ok    the evidence holds the containers' last log lines (--evidence-logs)
    ok    the pod's egress is denied (NetworkPolicy heals-deny-egress-ae439d4c94b73b98)
    ok    pod/payments-569779d9b5-kwvkh is quarantined (heals.dev/quarantined label)
    ok    pod/payments-569779d9b5-kwvkh is out of the payments Service
    ok    pod/payments-569779d9b5-kwvkh keeps running, for forensics
    ok    from it, any other address is blocked: the healer's ingest 192.168.5.2:17480 blocked (within 14 s)
    ok    from it, the healer's probe link (192.168.5.2:17443) stays open (heal-k8s keeps it)
    payments Service: payments-569779d9b5-cmrt6 payments-569779d9b5-sc79t
    ok    the shop serves: e2e 100% of 40 orders in the last 10 s
==> the verdict, after the settle window (kept: containment stays, whatever the verdict)
    ok    the treatment is kept
    ok    payments is still frozen: only a person lifts it
==> cleanup (KEEP=1 skips it)
    deleted shop-payments networkpolicy.networking.k8s.io/heals-deny-egress-ae439d4c94b73b98
    deleted the quarantined shop-payments pod/payments-569779d9b5-kwvkh
    security freeze on payments lifted (by playground)
    payments scaled back to 1 replica
==> ok: Falco -> Falcosidekick -> Alertmanager -> heals: security incident, approved by two people, evidence, egress denied, quarantined, shop serving
```

When both detectors are installed, each alert gets its treatment for the
same pod. Falco's arrives in seconds, Tetragon's after a scrape, a rule
evaluation and Alertmanager's wait (30 to 60 s). Whichever is approved
first contains the pod; the other is then a duplicate, and its check
denies it with that reason (heals keeps both incidents, and both froze or
kept payments frozen).

Two things to know:

- **Cilium takes a few seconds to enforce the pod's new policy**: the
  checks saw new connections still go out for 3 s to about 30 s after
  heal-k8s reported the step applied (the pod's new label gives it a new
  Cilium identity, then its policy is regenerated); the check waits for it
  and says how long it took. Connections opened before the policy may survive
  (heal-k8s says so in the step's result; the playground doesn't set
  `--networkpolicy-ends-established`).
- **What the response leaves** is for a person: the quarantined pod (with
  its labels recorded in the annotation `heals.dev/quarantined-labels`),
  the `heals-deny-egress-<id>` policy, and the freeze.
- **Health checks that start a shell look like a shell.** Tetragon's
  policy counts every shell a patient's container starts outside its own
  process tree, and an exec probe such as `sh -c "pg_isready ..."` is one,
  every few seconds. Falco's rule needs a terminal, so it stays quiet.
  Run the check without a shell (`command: [pg_isready, -U, app]`) or use
  an `httpGet` or `tcpSocket` probe. On a pilot, one such probe kept
  `TetragonShellExec` firing for hours; when Alertmanager restarted, the
  alert reached heals again and froze the patient.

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
- [break.sh](break.sh): the `kubectl exec -it`.
- [check.sh](check.sh): Falco's incident, and the response checked end to
  end ([lib/security.sh](../../lib/security.sh), `shell_response`).
- [check-tetragon.sh](check-tetragon.sh): the same for Tetragon's.
- [cleanup.sh](cleanup.sh): undoes the containment and lifts the freeze.
- The runbooks are in [polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json):
  `security/shell_in_pod`, `security/shell_in_pod_tetragon`.
