# Privileged deploy

A checkout revision with `privileged: true` gets into the cluster, because
Kyverno's policy is in audit mode. Kyverno records it, Prometheus turns the
record into an alert, and Alertmanager hands the alert to heals, which opens
an incident for checkout.

```
Kyverno (Audit) -> kyverno_validating_policy_results_total -> Prometheus rule
  -> Alertmanager -> heals /ingest/alertmanager (heals_patient=checkout)
```

## What's here

| File | What it is |
|---|---|
| `policy.yaml` | Kyverno `ValidatingPolicy` (CEL), `validationActions: [Audit]`, for pods in `shop-*` namespaces, with autogen for Deployments. Kyverno 1.20 no longer runs `kyverno.io/v1` ClusterPolicy. |
| `rules.yml` | The Prometheus alert `KyvernoPrivilegedContainer`. It sets `heals_patient` from the namespace (`shop-<patient>`). |
| `install.sh` | Prometheus and Alertmanager ([lib/alerting](../../lib/alerting)), Kyverno ([lib/kyverno](../../lib/kyverno)), the policy and the rule |
| `break.sh` | Sets `securityContext.privileged: true` on checkout's container and rolls it out |
| `check.sh` | Waits for heals' incident (patient `checkout`, source `KyvernoPrivilegedContainer`, opened by an ingest token) |
| `runbook.exs` | The response design 23 describes, as a runbook. It needs features heals doesn't have yet (see below). |

Pinned versions: kyverno/kyverno chart 3.10.0 (Kyverno v1.20.0) and
prometheus-community/prometheus chart 31.2.0 (Prometheus v3.17.0,
Alertmanager v0.35.1).

## Prerequisites

- The playground is up: `tools/dev/playground.sh up` in heals-dev/app. Its
  healer serves HTTP ingest on 127.0.0.1:17480, with a random token for each
  run in `~/.cache/heals-playground/ingest.token`.
- `kubectl`, `helm`, `jq`, `docker`.

## Run it

```sh
recipes/privileged-deploy/install.sh
recipes/privileged-deploy/break.sh
recipes/privileged-deploy/check.sh
kubectl -n shop-checkout rollout undo deploy/checkout   # put it back
```

`install.sh` puts the run's ingest token into the Secret
`monitoring/heals-ingest`, and Alertmanager sends it as a bearer token. A
new `playground.sh up` makes a new token, so run `install.sh` again
afterwards.

The alert reaches heals 30 to 90 seconds after the rollout. That time is
the scrape (15 s), the rule evaluation (15 s) and Alertmanager's `group_wait`
(5 s).

## What heals does

The alert has no `heals_kind`, so it becomes a `vital` signal: patient
`checkout`, source `KyvernoPrivilegedContainer`, subject
`heals-disallow-privileged`, severity `error`. heals opens an incident for
it. The alert's labels and annotations are kept with the signal. No runbook
matches the signal, so heals proposes nothing. The incident closes once the
alert stops firing (10 minutes after the last failure Kyverno counted).

Tested on kind (the playground cluster, with Cilium as its CNI), 12 Dec 2026:

```
incident d3c90843-...: vital KyvernoPrivilegedContainer heals-disallow-privileged (error), open, 2 signals, opened by ingest:token
```

The response design 23 describes is to treat the incident as a security
one and propose rolling back to the previous revision, with approval
required. That needs the security class and deploy correlation, which heals
doesn't have yet. `runbook.exs` writes the response in the playground's
runbook syntax. It also says what is still missing:

- **Security class.** Nothing forces this incident to approval or freezes
  auto-heal. The closest thing today is the patient's autonomy mode,
  `:assist`.
- **A heal-k8s session.** heal-k8s links for checkout only after it has
  reported a symptom of its own. A privileged pod that runs fine produces
  none.
- **Evidence.** The Kyverno policy report isn't captured into the incident.

## On k3s

`CLUSTER=k3s` with your kubeconfig on a k3s context. Under Lima, pods reach
the healer at 192.168.5.2 (see [clusters/k3s.md](../../clusters/k3s.md)).
Nothing in this recipe is specific to kind. The shop itself doesn't run on
k3s yet, so `break.sh` has no checkout to change there. Written, untested
on k3s.
