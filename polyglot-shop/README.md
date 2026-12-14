# polyglot-shop

A small shop in four languages on a local kind (or k3s) cluster, for
breaking things and watching heals fix them at the root. The end-to-end demo
for design partners. [../playground.sh](../playground.sh) runs it, from the
cookbooks root:

```sh
./playground.sh up                 # verify the release, build, cluster, deploy; waits until orders flow, then heals doctor
./playground.sh fault poison       # break payments: the cascade, the root-cause heal, the recovery
./playground.sh watch              # every incident and treatment event, and end-to-end numbers
./playground.sh status             # pods, probe sessions, each service, end-to-end numbers
./playground.sh down               # delete the cluster, stop the healer
```

Recording: [demo.cast](demo.cast), a real `./playground.sh up` and
`status` on kind, with idle time capped at 1 s (play it with
`asciinema play polyglot-shop/demo.cast`).

Needs Docker Desktop, kind (or k3s, see [../clusters/k3s.md](../clusters/k3s.md)),
kubectl, openssl, rsync, python3 and cosign. heals-dev/app and the SDK
repositories sit next to cookbooks (`../app`, `../sdk-go`, `../sdk-py`,
`../sdk-rs`), or are named with `HEALS_APP_DIR` and `HEALS_SDK_DIR` (or
`HEALS_SDK_GO`, `_PY`, `_RS`). The healer and heal-k8s are the signed
release images; with `HEALS_FROM_SOURCE=1` they are built from app instead,
which needs mise with app's Erlang and Elixir (`mise install` in app). See
[../README.md](../README.md#the-healer-the-release-or-from-source).

## The flow

```
 loadgen ──POST /orders──► orders ──POST /checkout──► checkout ──POST /charge──► payments
 (4/s, /stats)             Elixir, patient zero       Go, sdk-go   ╲              Python, sdk-py
                           BEAM probe                               ╲─POST /notify──► notifications
                                                                                      Rust, sdk-rs
```

An order goes through patient zero's pipeline in `orders` (its queue and
worker), then to `checkout`, which charges it through `payments` (the
consumer settles charges in order; a charge waits up to 450 ms) and hands a
confirmation to `notifications` (a bounded queue, drained by a sender). Plain
HTTP between Kubernetes Services, with short timeouts and retries with
backoff:

| Hop | Timeout | Retries | A failure means |
|---|---|---|---|
| loadgen → orders | 4 s | none | the order failed (`client`) |
| orders → checkout | 2.5 s | 1 after 200 ms, on connection errors only | the order failed at checkout |
| checkout → payments | 600 ms | 2 (100, 200 ms); payments dedups by order id | the order failed at payments |
| checkout → notifications | 400 ms | 1 | the order succeeds; its confirmation is pending |

`loadgen` places 4 orders a second and serves `GET /stats`: the last 10 s
and everything since start (placed, succeeded, failed, success rate, p50 and
p95 latency, confirmations pending, failures by hop). `playground.sh` prints
it as one line.

## Two modes

Every service also works on its own, so the per-service examples and fault
switches still work alone:

- **flow**: its downstream URL is set (`orders`: `CHECKOUT_URL`;
  `checkout`: `PAYMENTS_URL`, `NOTIFICATIONS_URL`) and the downstream has
  answered `/healthz`. `TRAFFIC=off` turns off a service's own background
  load; `loadgen` drives the flow.
- **standalone**: a downstream URL that isn't set, or that hasn't answered
  yet, is simulated and succeeds at once; each service makes its own
  background traffic (orders: patient zero's, the others: one every 500 ms).
  A service checks its downstream every 2 s and switches to flow when it
  first answers; readiness waits up to 10 s for that first answer. Once in
  flow, a failing downstream is a dependency failure, never simulated away.

`GET /status` on each service says which mode each hop is in. Each listens
on `LISTEN_ADDR` (host:port), by default `127.0.0.1:8080`, so its
unauthenticated fault switches are for this machine only; the manifests set
`:8080`. Run one standalone, for example (against a dev healer, or with `HEALS_HEALER` unset
for no probe):

```sh
cd polyglot-shop/payments && LISTEN_ADDR=127.0.0.1:18091 python main.py   # with the SDK installed
curl -XPOST localhost:18091/fault/poison; curl localhost:18091/status
```

## Faults, the cascade, and the root cause

| Fault | Root service | What cascades | Dependency symptoms | Heal (on the root only) |
|---|---|---|---|---|
| `poison` | payments: a poison message at the head of the queue; reported after 3 failed deliveries (about 2.5 s) | charges stall, checkout's charges time out, orders fail at payments or checkout | checkout: `payments`; orders: `checkout` | `quarantine_message` |
| `bad_config` | notifications: a config push names a relay that doesn't exist; reported after 3 s of failed sends | the confirmation queue fills; checkout can't hand confirmations over; orders still succeed (degraded, not down) | checkout: `notifications` | `revert_config` |
| `gateway` | checkout: its payment gateway client fails; reported on the first failed charge | orders fail at checkout | orders: `checkout` | `open_circuit` (charges queued for later settlement) |
| `crash_loop` | orders: a poison order; the worker crashes until its supervisor gives up | intake stops: orders fail at orders | none (nothing calls orders but loadgen, which isn't a patient) | `quarantine_message` + `restart_child` |
| `bad_deploy` | checkout: a new revision that panics 3 s after start (no surge, so the old pod goes first) | orders fail at checkout | orders: `checkout` | heal-k8s `rollback_rollout` |

A service hurt by another's fault reports a **dependency symptom**: a signal
of kind `vital`, source `dependency_degraded`, subject the dependency (the
probe protocol's signal kinds are a fixed list; a `dependency` kind of its
own would be a protocol change). No runbook matches it, and the health
contract counts only crashes and supervisors giving up, so these symptoms
never start, block or undo a treatment. They are context: their incidents
open, show in `watch` and in the Scribe's reports, stop getting signals once
the root is healed, and close on their own (after 45 s without signals in the
playground, [healer/policy.json](healer/policy.json)) with the outcome `untreated`.

The runbook that acts is the root service's own, triggered only by that
service's own probe (exact principals: `patient:<name>`, or `probe:k8s` for
the rollback). checkout's circuit breaker is not used for a payments
failure: opening it would change a healthy service and defer every charge to
hide a fault that payments' own runbook fixes in under a second, and its
verification would be confounded by that fix. The circuit stays the remedy
for checkout's own gateway client.

Each service reports its own fault after its normal retry budget, as a real
service would (payments after three deliveries, notifications after 3 s of
failures); that is the window in which the cascade shows. The heal then
takes well under a second, and each treatment is kept after the 10 s grace
and 30 s settle window.

`fault <name>` prints, as it happens: the end-to-end line every 2 s, each
incident as it opens (which service signalled what), the root treatment's
intent log, the recovery, a table of the fault's incidents (signals, status,
treatment), and the Scribe's reports (`Healer.Learning`'s `report`, through
the release's rpc, or `mix healer.learning report` from source): the root
incident's in full, the dependency incidents' header and treatments
(`None.`). `HEALS_PLAYGROUND_REPORTS=0` skips the reports.

## How it fits together

```
 kind cluster "heals-playground"                         this machine
 ┌──────────────────────────────────────────────┐
 │ shop-checkout       checkout (Go SDK)  ──────┼──┐
 │ shop-payments       payments (Py SDK)  ──────┼──┤   mutual TLS 1.3, ML-KEM-1024
 │ shop-notifications  notifications (Rust SDK)─┼──┤   host.docker.internal:17443
 │ shop-orders         orders (BEAM probe) ─────┼──┤   ┌──────────────────────────────┐
 │ heals               heal-k8s (release) ──────┼──┴──►│ healer (release image)       │
 └──────────────────────────────────────────────┘      │ 127.0.0.1:17443, the signed  │
                                                        │ policy: healer/policy.json   │
                                                        │ Postgres in a container      │
                                                        └──────────────────────────────┘
```

- **One namespace per patient.** Whoever can create pods in a patient's
  namespace speaks for it (heals-dev/app's `probes/heal_k8s/README.md`), so the services don't
  share one. heal-k8s maps each patient to its namespace
  (`--patients checkout=shop-checkout;...`), reads and watches only those
  namespaces and may only update Deployments and ConfigMaps, and read
  ReplicaSets and NetworkPolicies, in the shop's namespaces
  ([deploy/heal-k8s.yaml](deploy/heal-k8s.yaml)).
- **The healer runs on this machine**, not in the cluster: the release
  image with its Postgres ([healer/compose.yaml](healer/compose.yaml),
  Compose project `heals-playground`), its ports published on 127.0.0.1
  only, with mutual TLS and no plaintext listener. From source
  (`HEALS_FROM_SOURCE=1`) it is the same `mix run` as the other dev demos,
  bound to 127.0.0.1. Docker Desktop forwards `host.docker.internal` to this
  machine's loopback (Lima forwards 192.168.5.2 the same way), so the
  healer stays on loopback either way. Its certificate names `HEALS_HOST`
  (`host.docker.internal` under kind, `192.168.5.2` under k3s); every probe
  and SDK checks that name, the CA and the URI SAN `spiffe://heals.dev/healer`.
- **Certificates:** `heals init` from the healer image makes one per patient
  (`spiffe://heals.dev/patient/<name>`) and one for heal-k8s
  (`spiffe://heals.dev/probe/k8s`), in `~/.cache/heals-playground/heals`
  (from source: app's `tools/dev/certs.sh`, and one more healer certificate
  for `HEALS_HOST` from the same dev CA); each goes into its namespace as
  Secret `heals-probe`. ConfigMap `heals-healer` carries the healer's
  address and its public signing key, which every probe pins.
- **Policy** ([healer/policy.json](healer/policy.json)): the healer's
  policy file (`HEALS_POLICY_FILE`), signed by the playground's policy key
  with `heals policy sign`, read at start in either mode: the runbooks
  (they replace the image's sample ones), the security signal rule and a
  45 s quiet period. `@ALERTMANAGER@` in it stands for the recipes'
  Alertmanager ingest principal, which `playground.sh` fills in before
  signing (JSON has no comments, so the file's notes are here). Each
  runbook names its executor and senders as exact principals:
  `patient:<name>` for the service's own probe, `probe:k8s` for heal-k8s,
  `ingest:<12 hex>` for Alertmanager. So checkout's SDK can't make heal-k8s
  roll back the deployment, heal-k8s's reports can't open checkout's
  circuit, and only Alertmanager's alerts (the security recipes': Falco,
  Tetragon, Hubble) can quarantine a pod or deny egress. The security
  runbooks (`security/shell_in_pod`, `security/shell_in_pod_tetragon`,
  `checkout/new_egress`, `payments/new_egress`) are the recipes'
  responses: see [shell-in-a-pod](../recipes/shell-in-a-pod/README.md) and
  [new-egress](../recipes/new-egress/README.md).
- **One more namespace**, `shop-loadgen`, for the load generator; it isn't a
  patient and has no probe.
- **Autonomy:** the healer's default, `assist`. Every remedy the faults
  use is level 1 or 2, which `assist` runs without approval; the healer
  still checks the verdict, the offered remedies, budgets and flapping
  first, then verifies each treatment (10 s grace, 30 s settle) and keeps
  it or rolls it back. The security runbooks' remedies are level 3, and a
  security incident waits for approval whatever the level, and freezes its
  patient's auto-heal until a person lifts it (`./playground.sh lift
  <patient>`).

## How the SDKs are vendored

None of the SDKs is published. `playground.sh up` copies the working trees of
cookbooks and the sibling repositories (without `.git`, build output or virtualenvs) into a
staging build context, `~/.cache/heals-playground/context`, laid out as:

```
context/
  app/        libs/ protocol/ patients/patient_zero/ probes/heal_k8s/
  cookbooks/  polyglot-shop/
  sdk-go/  sdk-py/  sdk-rs/
```

- **Go:** [checkout/go.mod](checkout/go.mod) has `replace github.com/heals-dev/sdk-go => ../../../sdk-go`,
  which is `cookbooks/../sdk-go` both in your checkout and in the context.
- **Rust:** [notifications/Cargo.toml](notifications/Cargo.toml) has `heals = { path = "../../../sdk-rs" }`, the same way.
- **Python:** [payments/Dockerfile](payments/Dockerfile) runs `pip install /src/sdk-py` from the copy.
- **Elixir:** [orders/mix.exs](orders/mix.exs) uses heals-dev/app's `libs/heal_probe` and
  `patients/patient_zero` as path dependencies (`../../../app/...`).

Images are tagged with their content id and loaded into kind, or imported
into k3s's containerd (`imagePullPolicy: Never`); nothing is pushed anywhere.
The release's heal-k8s is pulled by the node, by digest. From source, heal-k8s
is built from the context's `app/probes/heal_k8s` the same way as the services.

## Files

| Path | What |
|---|---|
| [checkout/](checkout/), [payments/](payments/), [notifications/](notifications/), [orders/](orders/) | The services and their Dockerfiles |
| [loadgen/](loadgen/) | The load generator (Go, standard library) |
| [heal-k8s/Dockerfile](heal-k8s/Dockerfile) | heal-k8s (app's `probes/heal_k8s`) as an image for the cluster, from source only |
| [deploy/namespaces.yaml](deploy/namespaces.yaml), [deploy/shop.yaml](deploy/shop.yaml), [deploy/heal-k8s.yaml](deploy/heal-k8s.yaml), [deploy/loadgen.yaml](deploy/loadgen.yaml) | Namespaces, the four Deployments and Services in flow mode, heal-k8s with its RBAC, the load generator |
| [healer/policy.json](healer/policy.json) | The healing policy: the shop's runbooks (none for dependency symptoms), the security recipes' runbooks and security signal rule, a 45 s quiet period; signed and read by the healer in either mode |
| [healer/compose.yaml](healer/compose.yaml) | The released healer and its Postgres, as `up` runs them |
| [healer/playground.exs](healer/playground.exs) | From source: starts the healer (it reads the signed policy) and logs each probe session with its principal |

Moved here from heals-dev/app (`examples/polyglot-shop`, app commit
`0fbb814`) on 12 Dec 2026. The runs recorded that day, and what each fault
shows: heals-dev/docs, `20-playground.md` and `17-testing.md`.
