# Security demo: a shell, a call out, contained

One run, made to be recorded. Someone opens a shell in a payments pod
(`kubectl exec -it`) and from it calls an address outside the cluster that
payments never used. Three detectors see it, each on its own path to heals:

| Detector | What it sees | Path to heals |
|---|---|---|
| Falco | a shell with a terminal starts in a patient's pod | Falcosidekick, Alertmanager |
| Tetragon | the shell runs a program | Prometheus rule, Alertmanager |
| Cilium's Hubble | payments sends to a new destination | Prometheus rule, Alertmanager |

heals makes each a security incident, freezes payments for auto-heal and
proposes the policy's response, which waits for people. The run approves
it with the heals CLI, as the playground's two approvers:

1. **Contain the pod** (`security/shell_in_pod`, two approvers, because
   the quarantine is forward-only): capture evidence (pod spec, image
   digests, network policies, the last log lines), deny the pod's egress,
   take it out of the payments Service. It keeps running for forensics; its
   ReplicaSet starts a replacement.
2. **Deny the duplicate**: Tetragon's response is for the same pod, which
   is contained now.
3. **Deny payments' egress** (`payments/new_egress`, one approver): no
   payments pod reaches a new destination. heals applies one treatment of
   a patient at a time and verifies its health first (10 s grace, 30 s
   settle), so this waits until the first is kept.

The shop keeps serving throughout (payments runs 2 replicas for the demo),
and the run ends with a timeline from heals' database. payments stays
frozen: only a person lifts it.

## What you need

- A cluster with Cilium as its CNI: k3s in Lima without flannel
  ([clusters/k3s.md](../../clusters/k3s.md)) and
  `CLUSTER=k3s recipes/new-egress/cluster.sh`, or kind with
  `recipes/new-egress/cluster.sh`.
- The playground up from the release: `./playground.sh up`.
- The detectors: `recipes/shell-in-a-pod/install.sh` (Falco),
  `recipes/shell-in-a-pod/install-tetragon.sh` and
  `recipes/new-egress/install.sh` (Hubble's rule).
- `kubectl`, `jq`, `docker`, `script`.

## Run it

```sh
CLUSTER=k3s recipes/security-demo/run.sh            # the demo (about 3 minutes)
CLUSTER=k3s recipes/security-demo/run.sh cleanup    # delete the policies and the quarantined pod, lift the freeze
```

- `TARGET` (default 1.0.0.1) is the outside address. A destination is new
  for 30 minutes after payments first used it, so pick another for a second
  run within that time (1.0.0.2, 1.1.1.2, 94.140.14.14, 208.67.222.222
  answer HTTP).
- `PACE` (default 2) is the pause between steps, in seconds.
- heals treats a patient at most 3 times in 10 minutes per executor
  (its budget); the demo needs 2, and says when to run again if an earlier
  run used them.

## What happens

Seen on k3s v1.37.3+k3s1 in Lima with Cilium 1.20.5, Falco 0.45.2,
Tetragon 1.8.0, healer and heal-k8s v0.1.1, 14 Dec 2026 (`TARGET=208.67.222.222`,
times UTC):

```
==> the shop, before
    payments-569779d9b5-bvllq  Running
    payments-569779d9b5-kwvkh  Running
    payments Service -> payments-569779d9b5-bvllq payments-569779d9b5-kwvkh
    e2e last 10 s: 40 orders, 100% ok
    security freezes: none; heal-k8s policies: none
==> +  0s  the attack: a shell in payments-569779d9b5-bvllq, and a call out to 208.67.222.222
    kubectl -n shop-payments exec -it payments-569779d9b5-bvllq -- sh
      $ id
      uid=65532 gid=65532 groups=65532
      $ python3 -c "urlopen(\"http://208.67.222.222/\")"
      HTTP 404
==> +  2s  the detectors -> Alertmanager -> heals
    +  6s  falco     incident 9726c54a: heals shell in a patient pod pod/payments-569779d9b5-bvllq
    + 30s  tetragon  incident db3e3e93: TetragonShellExec pod/payments-569779d9b5-bvllq
    + 47s  hubble    incident de754ac5: HubbleNewEgress 208.67.222.222
==> + 49s  heals: security incidents, payments frozen, responses waiting for people
    payments frozen for auto-heal since 03:02:50 UTC, by incident 9726c54a
    heals approvals (as the playground approver):
      b27e18c6-fa58-4062-a2d7-7f569d5dd8c3  payments  level 3 forward-only  capture_evidence, deny_egress, quarantine_pod  approvals 0/2  expires 2026-12-14T03:32:50.891669Z
      34a5e164-175f-43ce-8bff-b221e22b729b  payments  level 3 forward-only  capture_evidence, deny_egress, quarantine_pod  approvals 0/2  expires 2026-12-14T03:33:14.159316Z
      fa8b7c9d-fc8a-4679-9ae0-282ab0891428  payments  level 3 reversible  capture_evidence, deny_egress  approvals 0/1  expires 2026-12-14T03:33:31.649084Z
==> + 52s  contain the pod: evidence, deny its egress, out of its Service (two people approve)
      0. capture_evidence {"workload": "pod/payments-569779d9b5-bvllq"}
      1. deny_egress {"dns": false, "workload": "pod/payments-569779d9b5-bvllq"}
      2. quarantine_pod {"workload": "pod/payments-569779d9b5-bvllq"}
    playground: heals approve b27e18c6 --steps-hash 6b66ac1bd4d3... -> pending, 1 more needed
    security: heals approve b27e18c6 --steps-hash 6b66ac1bd4d3... -> approved, 0 more needed
      03:03:38.984 approved by playground, security
      03:03:38.987 apply_intent step 0 capture_evidence
      03:03:39.003 evidence step 0: 3296 bytes, sha384 9c26b45a37ae346d...
      03:03:39.004 applied step 0 in 7 ms
      03:03:39.030 applied step 1 in 17 ms
      03:03:39.200 applied step 2 in 59 ms
    payments-569779d9b5-bvllq  Running  quarantined ba270fb275cdf2fd
    payments-569779d9b5-kwvkh  Running
    payments-569779d9b5-lmgjd  Running
    payments Service -> payments-569779d9b5-kwvkh payments-569779d9b5-lmgjd
    from payments-569779d9b5-bvllq: 208.67.222.222 blocked (within 29 s)
    e2e last 10 s: 39 orders, 100% ok
    Tetragon's response is for the same pod, contained now:
    playground: heals deny 34a5e164 --reason "duplicate: payments-569779d9b5-bvllq is contained already"
==> + 87s  heals verifies payments' health after the containment (10 s grace, 30 s settle)
    384e4705 security/shell_in_pod: kept
    e2e last 10 s: 40 orders, 100% ok
==> + 97s  deny payments' egress: no new destination from any payments pod (one person approves)
      0. capture_evidence {"workload": "deployment/payments"}
      1. deny_egress {"dns": true, "workload": "deployment/payments"}
    playground: heals approve fa8b7c9d --steps-hash 1e51fe60026e... -> approved, 0 more needed
      03:04:23.224 approved by playground
      03:04:23.227 apply_intent step 0 capture_evidence
      03:04:23.246 evidence step 0: 6412 bytes, sha384 14e0a62c06fa5cc6...
      03:04:23.247 applied step 0 in 8 ms
      03:04:23.259 applied step 1 in 3 ms
    from payments-569779d9b5-kwvkh (serving): 208.67.222.222 blocked (within 3 s)
==> +103s  what changed
    payments-569779d9b5-bvllq  Running  quarantined ba270fb275cdf2fd
    payments-569779d9b5-kwvkh  Running
    payments-569779d9b5-lmgjd  Running
    payments Service -> payments-569779d9b5-kwvkh payments-569779d9b5-lmgjd
    NetworkPolicy heals-deny-egress-2ed6300f06a638f1  denies the egress of deployment/payments
    NetworkPolicy heals-deny-egress-c23441e3dcca16cd  denies the egress of pod/payments-569779d9b5-bvllq
    Hubble, shop-payments -> 208.67.222.222 (recent flows): DROPPED 6
    e2e last 10 s: 40 orders, 100% ok
==> +106s  the verdict (kept: containment stays whatever the verdict, until a person lifts it)
    51b8db99 payments/new_egress: kept
    e2e last 10 s: 40 orders, 100% ok
==> timeline (heals' database; + seconds since the attack)
    +   5.1s  incident 9726c54a opened: heals shell in a patient pod (from ingest:ef3e341e7f5e)
    +   5.1s  payments frozen for auto-heal (security)
    +   5.1s  security/shell_in_pod: proposed (needs_approval)
    +  28.4s  incident db3e3e93 opened: TetragonShellExec (from ingest:ef3e341e7f5e)
    +  28.4s  security/shell_in_pod_tetragon: proposed (needs_approval)
    +  45.9s  incident de754ac5 opened: HubbleNewEgress (from ingest:ef3e341e7f5e)
    +  45.9s  payments/new_egress: proposed (needs_approval)
    +  52.4s  security/shell_in_pod: approval by playground
    +  53.2s  security/shell_in_pod: approval by security
    +  53.2s  security/shell_in_pod: approved
    +  53.2s  security/shell_in_pod: evidence 3296 bytes, sha384 9c26b45a37ae...
    +  53.2s  security/shell_in_pod: applied step 0 in 7 ms
    +  53.3s  security/shell_in_pod: applied step 1 in 17 ms
    +  53.4s  security/shell_in_pod: applied step 2 in 59 ms
    +  53.4s  security/shell_in_pod: verifying
    +  84.5s  security/shell_in_pod_tetragon: approval_denied
    +  93.4s  security/shell_in_pod: kept
    +  97.4s  payments/new_egress: approval by playground
    +  97.4s  payments/new_egress: approved
    +  97.5s  payments/new_egress: evidence 6412 bytes, sha384 14e0a62c06fa...
    +  97.5s  payments/new_egress: applied step 0 in 8 ms
    +  97.5s  payments/new_egress: applied step 1 in 3 ms
    +  97.5s  payments/new_egress: verifying
    + 137.5s  payments/new_egress: kept
==> payments is still frozen: only a person lifts it
    frozen since 03:02:50 UTC
    lift it, delete the policies and the quarantined pod: recipes/security-demo/run.sh cleanup
    (or only the freeze: ./playground.sh lift payments)
```

Read in the run:

- **Detection to a waiting response**: Falco 5 s, Tetragon 28 s, Hubble
  46 s after the attack (Falco goes straight to Alertmanager; the other two
  wait for a Prometheus scrape and a rule evaluation). heals froze payments
  and proposed the response within 0.1 s of the first incident.
- **Approval to containment**: under 250 ms for evidence, egress deny and
  quarantine (heal-k8s's own step times: 7, 17 and 59 ms).
- **Enforcement lags the apply**: the quarantined pod's new connections
  were refused 29 s after heal-k8s applied its egress deny (Cilium gives a
  pod whose labels change a new identity, then regenerates its policy;
  between 3 s and about 30 s in these runs). The deployment-wide deny, on
  labels the pods already had, took effect within 3 s. The pod was out of
  the Service at once.
- **One treatment of a patient at a time**: payments' egress deny waits for
  the first treatment's settle window (40 s); approving it earlier is
  refused (busy).
- **The shop**: 100% of orders through every 10 s window.

## Files

- [run.sh](run.sh): the demo and its cleanup. The checks and helpers are
  [lib/security.sh](../../lib/security.sh)'s, which the shell-in-a-pod and
  new-egress checks use too.
- The runbooks and the security rule are in
  [polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json).
