# Privileged deploy

A checkout revision with `privileged: true` gets into the cluster, because
the [Kyverno](https://kyverno.io/docs/) policy is in audit mode. Kyverno
records the failure, a Prometheus rule turns it into an alert, and
Alertmanager hands the alert to heals. heals opens a security incident for
checkout, freezes it for auto-heal, and proposes to roll it back to the
previous revision, with evidence first; a person approves it.

## What you need

- The playground up from the release: `./playground.sh up` from the
  cookbooks root (the response needs its approvals API and rpc).
- `kubectl`, `helm`, `jq`, `docker`.

## Run it

```sh
recipes/privileged-deploy/install.sh    # Prometheus and Alertmanager, Kyverno, the policy, the alert rule
recipes/privileged-deploy/break.sh      # roll out checkout with privileged: true
recipes/privileged-deploy/check.sh      # the incident, approved, rolled back, checked; then lifts the freeze
```

From source (`HEALS_FROM_SOURCE=1`) Alertmanager's token is new with
every `up`: run `install.sh` again after each. Without the response
(from source), put checkout back yourself:
`kubectl -n shop-checkout rollout undo deploy/checkout`.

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
   `/ingest/alertmanager`, with Alertmanager's ingest token. heals records
   a `vital` signal and opens an incident. The alert reaches heals 30 to 90
   seconds after the rollout (seen on kind, 12 Dec 2026, and on k3s).

Recording: [demo.cast](demo.cast)

## What heals does

The shop's policy ([polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json),
signed and read by the healer at start) names `KyvernoPrivilegedContainer`
from Alertmanager's ingest token as a security signal. So:

1. **Security incident**, and checkout is **frozen for auto-heal** until a
   person lifts it.
2. **A rollback waits for a person.** `checkout/privileged_deploy`
   (executor `probe:k8s`, sender Alertmanager's principal) proposes
   `rollback_rollout` for `deployment/checkout`; the healer puts
   `capture_evidence` for the deployment's pods first (their spec, with
   `privileged: true`, and image digests). The alert names the namespace,
   not the deployment (Kyverno's metric doesn't carry it), so the runbook
   names it. A rollback is reversible: one approver.
3. **Approval and rollback.** `check.sh` approves with the heals CLI;
   heal-k8s keeps the evidence and rolls checkout back to its previous
   revision, which isn't privileged. heal-k8s refuses a deployment that
   rolled out too long ago, or is paused or mid-change, and one marked
   `heals.dev/no-rollback`.
4. **Kept**, and checkout stays frozen; `check.sh` lifts the freeze at the
   end (`./playground.sh lift checkout`; `KEEP=1` leaves it).

Seen on k3s v1.37.3+k3s1 in Lima with Cilium 1.20.5 and Kyverno 1.20.0,
healer and heal-k8s v0.1.1, 14 Dec 2026 (times UTC):

```
==> checkout: new revision with securityContext.privileged: true
    revision 6 is running privileged
    policy report: Deployment/checkout fail=0  Pod/checkout-7df7f9b464-tlfnt fail=0  
==> waiting for heals' incident: patient checkout, source KyvernoPrivilegedContainer
    incident 88b21bf4: vital KyvernoPrivilegedContainer heals-disallow-privileged (error), opened by ingest:ef3e341e7f5e
    ok    opened by Alertmanager's ingest token (ingest:ef3e341e7f5e)
==> heals: a security incident, auto-heal frozen, a rollback waiting for approval
    treatment e1d6263d (checkout/privileged_deploy) for incident 88b21bf4: awaiting_approval
      0. capture_evidence {"workload": "deployment/checkout"}
      1. rollback_rollout {"workload": "deployment/checkout"}
    ok    the treatment is a security one
    ok    it waits for approval
    ok    evidence comes first (capture_evidence)
    ok    checkout is frozen for auto-heal (02:56:44 88b21bf4)
    now: revision 6, privileged=true
==> approval (the heals CLI in the healer's container)
    playground: heals approve f9ffa13b --steps-hash 4052c6925831... -> approved, 0 more needed
      02:56:44.837 proposed security
      02:56:44.842 approval_requested needs 1 approval(s)
      02:56:50.696 approval by playground
      02:56:50.698 approved by playground
      02:56:50.702 apply_intent step 0 capture_evidence
      02:56:50.730 evidence step 0: 3743 bytes, sha384 e785fb593fbef4ea...
      02:56:50.731 applied step 0 in 16 ms
      02:56:50.733 apply_intent step 1 rollback_rollout
      02:56:50.753 applied step 1 in 12 ms
      02:56:50.756 verifying grace 10000 ms, settle 30000 ms
==> what heals did
    evidence: 0 3743 e785fb593fbef4ea true (step bytes sha384 logs_captured)
    ok    evidence was captured before anything changed
    now: revision 7, privileged=
    ok    checkout's template is no longer privileged
    ok    the rollback is a new revision (past 6)
    ok    the shop serves: e2e 100% within 10 s (lowest 10 s window seen 84%)
==> the verdict, after the settle window
    ok    the treatment is kept
    ok    checkout is still frozen: only a person lifts it
==> lift checkout's freeze (KEEP=1 skips it)
    security freeze on checkout lifted (by playground)
==> ok: Kyverno -> Prometheus -> Alertmanager -> heals: security incident, approved, evidence, rolled back, shop serving
```

What heals doesn't do: tie the incident to the rollout that caused it
(deploy correlation, design 23 item 5). The revision rolled back to is the
one before the current, which is the right one when the privileged
revision is the newest. The Kyverno policy report isn't captured as
evidence; the pods' spec is.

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
- [check.sh](check.sh): the incident, and the response checked end to
  end.
- The runbook is in [polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json):
  `checkout/privileged_deploy`.
