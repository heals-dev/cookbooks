# Privileged deploy

A checkout revision with `privileged: true` gets into the cluster, because
the [Kyverno](https://kyverno.io/docs/) policy is in audit mode. Kyverno
records the failure, a Prometheus rule turns it into an alert, and
Alertmanager hands the alert to heals. heals opens an incident for checkout.

## What you need

- The playground up: `./playground.sh up` from the cookbooks root.
- `kubectl`, `helm`, `jq`, `docker`.

## Run it

```sh
recipes/privileged-deploy/install.sh    # Prometheus and Alertmanager, Kyverno, the policy, the alert rule
recipes/privileged-deploy/break.sh      # roll out checkout with privileged: true
recipes/privileged-deploy/check.sh      # waits for heals' incident
kubectl -n shop-checkout rollout undo deploy/checkout    # put it back
```

Run `install.sh` again after each new `./playground.sh up`, because the
healer's ingest token changes with every run.

## What happens

1. **Detector.** Kyverno's `ValidatingPolicy` `heals-disallow-privileged`
   (CEL, `validationActions: [Audit]`) lets the Deployment and its pod in
   and counts a failure. The counter is `kyverno_validating_policy_results_total`,
   with `result="fail"`. Kyverno 1.20 no longer runs `kyverno.io/v1`
   ClusterPolicy, so the policy is a ValidatingPolicy.
2. **Alert.** Prometheus scrapes Kyverno. The rule `KyvernoPrivilegedContainer`
   fires while failures are being counted, and for 10 minutes after a new
   failure series appears. It sets `heals_patient` from the namespace
   (`shop-<patient>`).
3. **heals.** Alertmanager's webhook sends the alert to the healer's
   `/ingest/alertmanager`, with the run's token. heals records a `vital`
   signal and opens an incident. The alert reaches heals 30 to 90 seconds
   after the rollout.

Seen on kind, 12 Dec 2026:

```
incident d3c90843-...: vital KyvernoPrivilegedContainer heals-disallow-privileged (error), open, 2 signals, opened by ingest:token
```

Recording: [demo.cast](demo.cast)

## What heals does

Today, heals opens the incident and keeps the alert's labels and
annotations with the signal. No runbook matches the signal, so heals
proposes nothing. The incident closes once the alert stops.

The response design 23 describes is to flag the incident as security and
propose rolling back to the previous revision, with approval required.
That needs the security class and deploy correlation, which heals doesn't
have yet. [runbook.exs](runbook.exs) writes the response with
`rollback_rollout`, a remedy that exists today. It also says what is
missing:

- heal-k8s links for checkout only after its own first symptom, and a
  privileged pod that runs fine produces none.
- The Kyverno policy report isn't captured into the incident as evidence.

Also seen on k3s v1.37.3+k3s1 in Lima (`CLUSTER=k3s`, Cilium as CNI), 12
Dec 2026:

```
incident 320147ad-...: vital KyvernoPrivilegedContainer heals-disallow-privileged (error), open, 2 signals, opened by ingest:token
```

## Files

- [policy.yaml](policy.yaml): the ValidatingPolicy, Audit only, for pods in
  `shop-*` namespaces, with autogen for Deployments.
- [rules.yml](rules.yml): the Prometheus alert rule.
- [install.sh](install.sh): [lib/alerting/](../../lib/alerting/) (the
  prometheus-community/prometheus chart 31.2.0) and
  [lib/kyverno/](../../lib/kyverno/) (the kyverno/kyverno chart 3.10.0,
  Kyverno v1.20.0), then the policy and the rule.
- [break.sh](break.sh): sets `securityContext.privileged: true` on
  checkout's container.
- [check.sh](check.sh): asserts heals' incident for checkout, with that
  source, opened through HTTP ingest.
- [runbook.exs](runbook.exs): the response, planned.
