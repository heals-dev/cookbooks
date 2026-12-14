# Bad deploy

A new checkout revision panics 3 s after it starts. heal-k8s sees the crash
loop and reports it. heals has heal-k8s roll checkout back to the revision
that worked.

## What you need

- The playground up: `./playground.sh up` from the cookbooks root (or
  `CLUSTER=k3s ./playground.sh up`).
- checkout neither frozen nor contained by a security recipe: run
  new-egress's or privileged-deploy's cleanup first (their checks do).
  While checkout is frozen, the rollback waits for approval; while heal-k8s
  denies checkout's egress, it refuses to roll checkout back. Passed on k3s
  with Cilium and v0.1.1 on 14 Dec 2026, right after new-egress.
- The heal-k8s role in
  [polyglot-shop/deploy/heal-k8s.yaml](../../polyglot-shop/deploy/heal-k8s.yaml)
  must grant `get` and `list` on NetworkPolicies. `rollback_rollout`
  first checks that no isolation holds the deployment, which means listing
  NetworkPolicies (since app `c26cd24`). Without that permission, heal-k8s
  refuses the step (`rejected:invalid_params`). `run.sh` checks for the
  permission and stops before it breaks anything.
- `kubectl`, `docker`, `jq`.

## Run it

```sh
recipes/bad-deploy/run.sh
```

It runs `./playground.sh fault bad_deploy`, which sets `RELEASE=v2
FAULT=crash` on checkout. Then it checks the outcome and exits non-zero if
any check fails:

- the `checkout/crash_loop_after_deploy` treatment is `kept`, and its
  executor was `probe:k8s`;
- checkout's template is back: `RELEASE` as before, no `FAULT`, the same
  image;
- the rollback is a new revision, past the bad one;
- checkout is rolled out and available;
- the load generator's success rate over the last 10 s is back to 100%.

## What happens

1. **Detector.** heal-k8s watches the shop's pods. It reports a `crash`
   for `deployment/checkout` (subject `container/app`) over the probe link,
   with mutual TLS, as `probe:k8s`.
2. **heals.** The runbook `checkout/crash_loop_after_deploy` in
   [polyglot-shop/healer/policy.json](../../polyglot-shop/healer/policy.json)
   matches. Its executor and only sender is `probe:k8s`, so checkout's own
   SDK can't trigger a rollback. heal-k8s runs `rollback_rollout`, and the
   healer verifies the treatment and keeps it.

Seen on kind (Docker Desktop), 12 Dec 2026, from cookbooks:

```
    checkout/crash_loop_after_deploy treatment: kept probe:k8s
    after: revision 3, RELEASE=v1, FAULT=, image heals-playground/checkout:e8a4a078b490
```

Recording: [demo.cast](demo.cast)

Every check also passed on k3s v1.37.3+k3s1 in Lima (`CLUSTER=k3s`).

If a run fails, wait 10 minutes before you try again. The healer's
flapping guard denies a third treatment of the same fingerprint within 10
minutes (seen when the NetworkPolicy permission was missing).

## What heals does

Today, it does all of the above with no human involved: the remedy is
reversible, and heal-k8s checks that the rollout is recent (within an hour
by default).

## Files

- [run.sh](run.sh): the permission check, the fault, then the checks.
