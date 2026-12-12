# Bad deploy

A new checkout revision panics 3 s after it starts. heal-k8s sees the crash
loop and reports it. heals then has heal-k8s roll checkout back to the
revision that worked (`rollback_rollout`).

**Detector:** heal-k8s, which watches the checkout deployment's pods.
**Break it:** `tools/dev/playground.sh fault bad_deploy`, which sets
`RELEASE=v2 FAULT=crash` on checkout.
**heals does:** runs the runbook `checkout/crash_loop_after_deploy`. Its
executor and only sender is heal-k8s (`probe:k8s`). The runbook rolls the
deployment back to its previous revision.

## Run it

You need the playground up (`tools/dev/playground.sh up` in heals-dev/app)
and app at or after `0fbb814`. Since `c26cd24`, `rollback_rollout` first
checks that no isolation holds the deployment, which means listing
NetworkPolicies. `0fbb814` gives the playground's heal-k8s role permission
to read them. Without it, heal-k8s refuses the step
(`rejected:invalid_params`) and `run.sh` stops with that message before it
breaks anything.

```sh
recipes/bad-deploy/run.sh
```

It runs the fault through the playground, then checks the outcome. It
exits non-zero if any check fails:

- the `checkout/crash_loop_after_deploy` treatment is `kept`, and its
  executor was `probe:k8s`;
- checkout's template is back: `RELEASE` as before, no `FAULT`, the same
  image;
- the rollback is a new revision, past the bad one;
- checkout is rolled out and available;
- the load generator's success rate over the last 10 s is back to 100%.

Tested on kind (Docker Desktop), 12 Dec 2026, with app `0fbb814`: all checks
pass. Before that fix, the healer proposed the rollback twice, heal-k8s
refused both (`invalid_params`), and a third proposal was denied as
`flapping`. The flapping guard counts treatments of the same fingerprint
over 10 minutes. After a failed run, wait 10 minutes before you run the
recipe again.

`CLUSTER=k3s` is refused: the playground's faults need its kind cluster
(see [clusters/k3s.md](../../clusters/k3s.md)).
