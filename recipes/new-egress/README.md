# New outbound connection

checkout starts sending to an address outside the cluster that it never
used before. [Cilium's Hubble](https://docs.cilium.io/en/stable/observability/hubble/)
records the flow, a Prometheus rule notices the new destination, and
Alertmanager hands the alert to heals. heals opens a security incident
for checkout, one per new destination, freezes checkout for auto-heal, and
proposes the response: capture evidence, then deny checkout's egress but
to what it calls (payments, notifications). A person approves it, and
heal-k8s carries it out; the shop keeps serving.

## What you need

- **Cilium as the cluster's CNI.** The CNI is chosen when the cluster is
  made, so this recipe makes its own variant of the playground cluster.
  [playground.sh](../../playground.sh) doesn't change.
  - **kind:** [cluster.sh](cluster.sh) creates `heals-playground` (the
    same name and kubeconfig `~/.kube/heals-playground`) from
    [kind-cilium.yaml](kind-cilium.yaml), with no default CNI, then
    installs Cilium. `./playground.sh up` then finds the cluster there and
    deploys onto it. If a playground cluster already exists, run
    `./playground.sh down` first; `cluster.sh` refuses otherwise.
  - **k3s:** start k3s with flannel and its network policy controller off
    (`--flannel-backend=none --disable-network-policy`, see
    [clusters/k3s.md](../../clusters/k3s.md)), then run
    `CLUSTER=k3s recipes/new-egress/cluster.sh`.
- The playground's healer from the release (the default; the response
  needs its approvals API and rpc).
- `kubectl`, `helm`, `jq`, `docker`, kind.

## Run it

```sh
./playground.sh down                 # if a playground is up
recipes/new-egress/cluster.sh        # kind cluster with Cilium 1.20.5 and Hubble
./playground.sh up
recipes/new-egress/install.sh        # Prometheus and Alertmanager, the alert rule
recipes/new-egress/break.sh          # checkout fetches http://1.1.1.1/ (TARGET= picks another)
recipes/new-egress/check.sh          # the incident, approved and contained, checked; then cleanup.sh
recipes/new-egress/cleanup.sh        # undo the egress deny, lift the freeze (check runs it; KEEP=1 skips)
```

A destination is new only the first time checkout uses it: the alert fires for 3 minutes and resolves, so it reaches heals
once. For another run, give break.sh and check.sh another `TARGET`.

## What happens

1. **Detector.** Hubble's flow metric has one series per source workload
   and destination IP ([cilium-values.yaml](cilium-values.yaml)). A
   destination that is new for a workload is therefore a new series.
   `break.sh` adds an ephemeral busybox container to the checkout pod. It
   shares the pod's network, so Hubble attributes the flow to checkout.
2. **Alert.** The rule `HubbleNewEgress` keeps external egress series (no
   destination namespace) from shop workloads that didn't exist 3 minutes
   earlier (`unless ... offset 3m`): a destination's first flow. It counts
   only when Prometheus scraped the same Hubble endpoint 3 minutes earlier,
   so a Prometheus or Cilium restart doesn't make every destination new. It
   leaves out:
   - the pod network (10.0.0.0/8);
   - kind's node network (172.16.0.0/12);
   - the healer's address, which every probe dials: 192.168.65.254 for
     Docker Desktop, 192.168.5.2 for Lima.

   Add your own known destinations to that list. `heals_patient` comes from
   the namespace, and `heals_subject` is the destination IP.
3. **heals.** Alertmanager's webhook sends the alert to the healer's
   `/ingest/alertmanager`, with Alertmanager's ingest token. heals records
   a `vital` signal and opens an incident, one per new destination (seen
   on kind with Cilium, 12 Dec 2026: a fetch of 1.1.1.1, then one of
   1.0.0.1, gave one incident each).

Recording: [demo.cast](demo.cast)

One series per destination IP is fine for the shop's few pods. In a large
cluster, limit `destination_ip` to the workloads you watch, or alert on
Hubble's `drop` metric behind a default-deny egress policy.

## What heals does

The shop's policy ([polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json),
signed and read by the healer at start) has a security rule: a signal from
Alertmanager's ingest token with the source `HubbleNewEgress` is a
security signal. So:

1. **Security incident.** The incident is a security incident, by rule,
   and checkout is **frozen for auto-heal**: until a person lifts it,
   every treatment of checkout waits for approval.
2. **The response waits for a person.** `checkout/new_egress` (executor
   `probe:k8s`, sender Alertmanager's principal) proposes `deny_egress` for
   `deployment/checkout`, with DNS kept and egress allowed to the
   namespaces `shop-payments` and `shop-notifications`, which checkout
   calls. heal-k8s keeps the healer's probe link open too
   (`--isolation-keep-egress`). It's a NetworkPolicy with only an Egress
   type, so checkout's ingress (orders' calls) is left as it is. The
   healer puts `capture_evidence` for the deployment's pods first.
   `deny_egress` is reversible, so one approver is enough.
   `payments/new_egress` is the same for payments (which calls nothing:
   DNS and the healer only); the [security demo](../security-demo/README.md)
   uses it.
3. **Approval and containment.** `check.sh` approves with the heals CLI
   (`heals approve <id> --steps-hash <hash>`, the token on stdin); heal-k8s
   captures the evidence, kept in the healer's database with its SHA-384 in
   the intent log, then makes `heals-deny-egress-<id>`.
4. **Blocked, and the shop serves.** A second fetch of the destination
   gets no answer, Hubble's verdict for it is `DROPPED`, and orders still
   go through checkout to payments.
5. **Kept.** A containment is kept whatever the verdict, and checkout
   stays frozen: only a person lifts it (`./playground.sh lift checkout`).
   `cleanup.sh` does that and deletes the policy. Until then, heal-k8s
   refuses to roll checkout back (bad-deploy): a deployment it denied
   egress isn't rolled back.

Seen on k3s v1.37.3+k3s1 in Lima with Cilium 1.20.5, healer and heal-k8s
v0.1.1, 14 Dec 2026 (`TARGET=1.0.0.2`, times UTC):

```
==> shop-checkout/checkout-7df7f9b464-8hzg2 -> http://1.0.0.2/ (ephemeral container, busybox 1.37.0)
    connected (either way, Hubble sees the flow)
==> waiting for heals' incident: patient checkout, source HubbleNewEgress (scrape, rule, Alertmanager: up to 4 minutes)
    incident 32fb144c: vital HubbleNewEgress 1.0.0.2 (warning), opened by ingest:ef3e341e7f5e
    ok    opened by Alertmanager's ingest token (ingest:ef3e341e7f5e)
==> heals: a security incident, auto-heal frozen, a treatment waiting for approval
    treatment 678f8ddb (checkout/new_egress) for incident 32fb144c: awaiting_approval
      0. capture_evidence {"workload": "deployment/checkout"}
      1. deny_egress {"dns": true, "workload": "deployment/checkout", "allow_egress": [{"namespace": "shop-payments"}, {"namespace": "shop-notifications"}]}
    ok    the treatment is a security one
    ok    it waits for approval
    ok    evidence comes first (capture_evidence)
    ok    checkout is frozen for auto-heal (02:54:34 32fb144c)
==> approval (the heals CLI in the healer's container; deny_egress is reversible: one person)
    playground: heals approve e00cc01f --steps-hash d5a9ba83a828... -> approved, 0 more needed
      02:54:34.786 proposed needs_approval
      02:54:34.791 approval_requested needs 1 approval(s)
      02:54:36.219 approval by playground
      02:54:36.221 approved by playground
      02:54:36.225 apply_intent step 0 capture_evidence
      02:54:36.244 evidence step 0: 4561 bytes, sha384 84cd91bffbe0aedf...
      02:54:36.245 applied step 0 in 10 ms
      02:54:36.246 apply_intent step 1 deny_egress
      02:54:36.257 applied step 1 in 4 ms
      02:54:36.259 verifying grace 10000 ms, settle 30000 ms
==> what heals did
    evidence: 0 4561 84cd91bffbe0aedf true (step bytes sha384 logs_captured)
    ok    evidence was captured before anything changed
    ok    deployment/checkout's egress is denied (NetworkPolicy heals-deny-egress-4358e456bb2118e1)
    ok    checkout-7df7f9b464-8hzg2 -> http://1.0.0.2/ again: no answer
    Hubble, shop-checkout -> 1.0.0.2 in the last 10 minutes: DROPPED 10
    ok    Hubble saw the new attempt dropped
    ok    the shop serves: e2e 100% of 40 orders in the last 10 s
==> the verdict, after the settle window (kept: containment stays, whatever the verdict)
    ok    the treatment is kept
    ok    the shop still serves after it: 100%
    ok    checkout is still frozen: only a person lifts it
==> cleanup (KEEP=1 skips it)
    deleted shop-checkout networkpolicy.networking.k8s.io/heals-deny-egress-4358e456bb2118e1
    security freeze on checkout lifted (by playground)
==> ok: Hubble -> Prometheus -> Alertmanager -> heals: security incident, approved, evidence, egress denied, destination dropped, shop serving
```

Cilium enforces the Kubernetes NetworkPolicy; a CiliumNetworkPolicy (with
egress to named domains, `toFQDNs`) isn't a heal-k8s remedy. New
connections only: a connection opened before the policy may survive.

## Files

- [kind-cilium.yaml](kind-cilium.yaml): kind config with no default CNI.
  Node image `kindest/node:v1.34.0`, pinned by digest (kind v0.30.0).
- [cilium-values.yaml](cilium-values.yaml): the cilium/cilium chart 1.20.5,
  with Hubble, Hubble Relay and flow metrics.
- [cluster.sh](cluster.sh): the kind variant with Cilium, or Cilium on
  k3s.
- [rules.yml](rules.yml): the Prometheus alert rule.
- [install.sh](install.sh): [lib/alerting/](../../lib/alerting/) and the
  rule. It checks that Cilium is there.
- [break.sh](break.sh): the outbound fetch, from busybox 1.37.0.
- [check.sh](check.sh): the incident, and the response checked end to end
  ([lib/security.sh](../../lib/security.sh), `egress_response`).
- [cleanup.sh](cleanup.sh): deletes the egress policy, lifts the freeze.
- The runbooks are in [polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json):
  `checkout/new_egress`, `payments/new_egress`.
