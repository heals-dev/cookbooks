# Poison message (works today)

**Detector:** the payments service itself (Python SDK): a message it can't
decode, after 3 failed deliveries.
**Break it:** `tools/dev/playground.sh fault poison` in heals-dev/app.
**heals does:** quarantines the message at the root (payments) only;
checkout and orders open dependency incidents that close on their own.
**Recording:** heals.dev, "Watch it heal a real system", Poison message.

## Run it

With the playground up (`tools/dev/playground.sh up` in heals-dev/app, which
sits next to this repository, or set `HEALS_APP`):

```sh
recipes/poison-message/run.sh
```

It runs the fault through the playground (which prints the cascade, the
heal and the recovery), then checks the outcome and exits non-zero if any
check fails:

- the `payments/poison_message` treatment is `kept` (table `treatments` in
  the playground's database);
- no other patient was treated: checkout and orders only had dependency
  incidents (`dependency_degraded`), which closed untreated;
- every incident of the fault has closed;
- payments' `/status` lists one more message in `dead_letters`;
- the load generator's success rate over the last 10 s is back to 100%.

Tested on kind (Docker Desktop), 12 Dec 2026: all checks pass.

`CLUSTER=k3s` is refused: the playground's faults need its kind cluster
(see [clusters/k3s.md](../../clusters/k3s.md)).
