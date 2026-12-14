# Security demo: a shell, a call out, contained

Someone opens a shell in a payments pod (`kubectl exec -it`) and from it
calls an address outside the cluster that payments never used. One run,
made to be recorded. Three detectors see it, each on its own path to heals:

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
  only the first time payments calls it (until Cilium restarts), so give
  each run its own (`tools/record-demo.sh` picks one).
- `PACE` (default 2) is the pause between steps, in seconds.
- heals treats a patient at most 3 times in 10 minutes per executor
  (its budget); the demo needs 2, and says when to run again if an earlier
  run used them.

## What happens

Seen on k3s v1.37.3+k3s1 in Lima with Cilium 1.20.5, Falco 0.45.2,
Tetragon 1.8.0, healer and heal-k8s built from heals-dev/app main (16d4702, since released in v0.1.2;
heal-k8s with `--networkpolicy-check=cilium`), 14 Dec 2026
(`TARGET=9.9.9.11`, times UTC). This is the run in the recording:

```
==> the shop, before
    payments-569779d9b5-d9lfs  Running
    payments-569779d9b5-lrrfn  Running
    payments Service -> payments-569779d9b5-d9lfs payments-569779d9b5-lrrfn
    e2e last 10 s: 40 orders, 92% ok
    security freezes: none; heal-k8s policies: none
==> +  0s  the attack: a shell in payments-569779d9b5-lrrfn, and a call out to 9.9.9.11
    kubectl -n shop-payments exec -it payments-569779d9b5-lrrfn -- sh
      $ id
      uid=65532 gid=65532 groups=65532
      $ python3 -c "urlopen(\"http://9.9.9.11/\")"
      no answer: URLError
==> +  7s  the detectors -> Alertmanager -> heals
    +  7s  falco     incident bbdba2d8: heals shell in a patient pod pod/payments-569779d9b5-lrrfn
    + 11s  tetragon  incident 51686ece: TetragonShellExec pod/payments-569779d9b5-lrrfn
    + 22s  hubble    incident 08d38981: HubbleNewEgress 9.9.9.11
==> + 24s  heals: security incidents, payments frozen, responses waiting for people
    payments frozen for auto-heal since 10:38:06 UTC, by incident bbdba2d8
    heals approvals (as the playground approver):
      1dc098ed-fcd0-48fa-9a2b-50f4ea1c6e2d  payments  level 3 forward-only  capture_evidence, deny_egress, quarantine_pod  approvals 0/2  expires 2026-12-14T11:08:06.338075Z
      62fac5fe-6358-448a-9da8-1273d9907d52  payments  level 3 forward-only  capture_evidence, deny_egress, quarantine_pod  approvals 0/2  expires 2026-12-14T11:08:12.417699Z
      725f8a79-4cf9-43d5-877d-3f528c24ad0f  payments  level 3 reversible  capture_evidence, deny_egress  approvals 0/1  expires 2026-12-14T11:08:22.899404Z
==> + 27s  contain the pod: evidence, deny its egress, out of its Service (two people approve)
      0. capture_evidence {"workload": "pod/payments-569779d9b5-lrrfn"}
      1. deny_egress {"dns": false, "workload": "pod/payments-569779d9b5-lrrfn"}
      2. quarantine_pod {"workload": "pod/payments-569779d9b5-lrrfn"}
    playground: heals approve 1dc098ed --steps-hash b1d795a5ce25... -> pending, 1 more needed
    security: heals approve 1dc098ed --steps-hash b1d795a5ce25... -> approved, 0 more needed
      10:38:30.048 approved by playground, security
      10:38:30.051 apply_intent step 0 capture_evidence
      10:38:30.066 evidence step 0: 3296 bytes, sha384 5298520d28b36912...
      10:38:30.067 applied step 0 in 6 ms
      10:38:43.037 applied step 1 in 13111 ms
      10:38:43.094 applied step 2 in 24 ms
    payments-569779d9b5-d9lfs  Running
    payments-569779d9b5-lrrfn  Running  quarantined dfcb97d630986143
    payments-569779d9b5-wchpr  Running
    payments Service -> payments-569779d9b5-d9lfs payments-569779d9b5-wchpr
    from payments-569779d9b5-lrrfn: 9.9.9.11 blocked (within 3 s)
    e2e last 10 s: 40 orders, 100% ok
    Tetragon's response is for the same pod, contained now:
    playground: heals deny 62fac5fe --reason "duplicate: payments-569779d9b5-lrrfn is contained already"
==> + 48s  heals verifies payments' health after the containment (10 s grace, 30 s settle)
    5e974757 security/shell_in_pod: kept
    e2e last 10 s: 40 orders, 100% ok
==> + 85s  deny payments' egress: no new destination from any payments pod (one person approves)
      0. capture_evidence {"workload": "deployment/payments"}
      1. deny_egress {"dns": true, "workload": "deployment/payments"}
    playground: heals approve 725f8a79 --steps-hash c32ddc92b172... -> approved, 0 more needed
      10:39:27.377 approved by playground
      10:39:27.380 apply_intent step 0 capture_evidence
      10:39:27.401 evidence step 0: 7132 bytes, sha384 57a336afa551e81e...
      10:39:27.401 applied step 0 in 8 ms
      10:39:27.419 applied step 1 in 9 ms
    from payments-569779d9b5-d9lfs (serving): 9.9.9.11 blocked (within 3 s)
==> + 91s  what changed
    payments-569779d9b5-d9lfs  Running
    payments-569779d9b5-lrrfn  Running  quarantined dfcb97d630986143
    payments-569779d9b5-wchpr  Running
    payments Service -> payments-569779d9b5-d9lfs payments-569779d9b5-wchpr
    NetworkPolicy heals-deny-egress-c5c9f20a215e1416  denies the egress of pod/payments-569779d9b5-lrrfn
    NetworkPolicy heals-deny-egress-e5e3c5019e170439  denies the egress of deployment/payments
    Hubble, shop-payments -> 9.9.9.11 (recent flows): DROPPED 6
    e2e last 10 s: 40 orders, 100% ok
==> + 94s  the verdict (kept: containment stays whatever the verdict, until a person lifts it)
    360615c6 payments/new_egress: kept
    e2e last 10 s: 40 orders, 100% ok
==> timeline (heals' database; + seconds since the attack)
    +   5.1s  incident bbdba2d8 opened: heals shell in a patient pod (from ingest:ef3e341e7f5e)
    +   5.1s  payments frozen for auto-heal (security)
    +   5.1s  security/shell_in_pod: proposed (needs_approval)
    +  11.1s  incident 51686ece opened: TetragonShellExec (from ingest:ef3e341e7f5e)
    +  11.2s  security/shell_in_pod_tetragon: proposed (needs_approval)
    +  21.6s  incident 08d38981 opened: HubbleNewEgress (from ingest:ef3e341e7f5e)
    +  21.6s  payments/new_egress: proposed (needs_approval)
    +  28.0s  security/shell_in_pod: approval by playground
    +  28.8s  security/shell_in_pod: approval by security
    +  28.8s  security/shell_in_pod: approved
    +  28.8s  security/shell_in_pod: evidence 3296 bytes, sha384 5298520d28b3...
    +  28.8s  security/shell_in_pod: applied step 0 in 6 ms
    +  41.8s  security/shell_in_pod: applied step 1 in 13111 ms
    +  41.8s  security/shell_in_pod: applied step 2 in 24 ms
    +  41.8s  security/shell_in_pod: verifying
    +  46.7s  security/shell_in_pod_tetragon: approval_denied
    +  81.9s  security/shell_in_pod: kept
    +  86.1s  payments/new_egress: approval by playground
    +  86.1s  payments/new_egress: approved
    +  86.1s  payments/new_egress: evidence 7132 bytes, sha384 57a336afa551...
    +  86.1s  payments/new_egress: applied step 0 in 8 ms
    +  86.2s  payments/new_egress: applied step 1 in 9 ms
    +  86.2s  payments/new_egress: verifying
    + 126.2s  payments/new_egress: kept
==> payments is still frozen: only a person lifts it
    frozen since 10:38:06 UTC
    lift it, delete the policies and the quarantined pod: recipes/security-demo/run.sh cleanup
    (or only the freeze: ./playground.sh lift payments)
```

Read in the run:

- **Detection to a waiting response**: Falco 7 s, Tetragon 11 s, Hubble
  22 s after the attack (Falco goes straight to Alertmanager; the other two
  wait for a Prometheus scrape and a rule evaluation). heals froze payments
  and proposed the response within 0.1 s of the first incident.
- **Approval to containment**: evidence in 6 ms; the egress deny is
  reported applied once Cilium enforces it on the pod, 13 s later (Cilium
  gives a pod whose labels change a new identity, then regenerates its
  policy); the quarantine in 24 ms. The pod's next call was blocked within
  3 s, and Hubble shows its calls dropped from then on. The deployment-wide
  deny, on labels the pods already had, was enforced at once.
- **One treatment of a patient at a time**: payments' egress deny waits for
  the first treatment's settle window (40 s); approving it earlier is
  refused (busy).
- **The shop**: 100% of orders through every 10 s window from the attack
  on (92% in the window before it: checkout had just come back from a bad
  deploy).

## Files

- [run.sh](run.sh): the demo and its cleanup. The checks and helpers are
  [lib/security.sh](../../lib/security.sh)'s, which the shell-in-a-pod and
  new-egress checks use too.
- The runbooks and the security rule are in
  [polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json).
