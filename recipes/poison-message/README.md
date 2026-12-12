# Poison message

A message that payments can't decode blocks its queue. Charges stall, and
checkout and orders start to fail too. heals quarantines the message at
the root, in payments only. checkout and orders report dependency
symptoms, and their incidents close on their own once payments recovers.

## What you need

- The playground up: `./playground.sh up` from the cookbooks root (or
  `CLUSTER=k3s ./playground.sh up`).
- `kubectl`, `docker`, `jq`.

## Run it

```sh
recipes/poison-message/run.sh
```

It runs `./playground.sh fault poison`, which prints the cascade, the heal
and the recovery. Then it checks the outcome and exits non-zero if any
check fails:

- the `payments/poison_message` treatment is `kept`;
- no other patient was treated: checkout and orders only had dependency
  incidents (`dependency_degraded`), which closed untreated;
- every incident of the fault has closed;
- payments' `/status` lists one more message in `dead_letters`;
- the load generator's success rate over the last 10 s is back to 100%.

## What happens

1. **Detector.** payments, through its own SDK (sdk-py), reports a `crash`
   from `payments-consumer` after 3 failed deliveries of the same message.
   It reports over the probe link, with mutual TLS, as `patient:payments`.
2. **heals.** The runbook `payments/poison_message` in
   [polyglot-shop/healer/playground.exs](../../polyglot-shop/healer/playground.exs)
   matches. The policy gate allows it without approval (level 2 in
   `assist`), and the SDK runs `quarantine_message`. The healer verifies
   the treatment (10 s grace, 30 s settle) and keeps it.
3. **Recovery.** checkout and orders, which reported `dependency_degraded`,
   go quiet. Their incidents close after 45 s without signals.

Seen on kind (Docker Desktop), 12 Dec 2026, from cookbooks:

```
incident  patient       kind source subject                                            signals  status  treatment
a73ea9f3  orders        vital dependency_degraded checkout                                   3  closed  none
dfd29486  checkout      vital dependency_degraded payments                                   1  closed  none
d2f245dc  payments      crash payments-consumer payments                                     1  closed  payments/poison_message kept
    payments dead_letters: 0 before, 1 now (["poison_1"])
```

Recording: [demo.cast](demo.cast)

The same run passed on k3s v1.37.3+k3s1 in Lima (`CLUSTER=k3s`), with
treatment `kept` and `dead_letters` `["poison_1"]`.

## What heals does

Today, it does all of the above with no human involved: the remedy is
reversible, low-level and the patient's own.

There's a recording on heals.dev, "Watch it heal a real system", Poison
message.

## Files

- [run.sh](run.sh): the fault, then the checks.
