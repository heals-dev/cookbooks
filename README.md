# heals cookbooks

Recipes that break something real and show what heals does about it.

heals is a self-hosted healer. It doesn't try to be another detector. Your
detectors detect; heals contains, restores known-good and leaves proof.
Each recipe wires one detector (Falco, Cilium's Hubble, Kyverno, or the
service's own heals SDK) into heals, breaks something on purpose, and
checks with real commands that heals saw it, and where heals can already
act, that it acted.

Everything runs against the **polyglot shop**, a small shop in four
languages, on a local cluster with a healer on your machine. heals ships no
eBPF of its own: Falco and Cilium bring it, and heals responds through its
own signed, policy-gated remedies. The design is in heals-dev/docs,
`23-security-response.md`.

## What you need

- The heals repositories checked out next to this one:

  ```
  afaik/            (any parent folder)
    app/            heals-dev/app: the healer, heal-k8s, dev certificates and Postgres
    cookbooks/      this repository
    sdk-go/  sdk-py/  sdk-rs/
  ```

  `HEALS_APP_DIR` and `HEALS_SDK_DIR` point elsewhere if yours differ.
- [mise](https://mise.jdx.dev) with app's Erlang and Elixir (`mise install` in
  app), for the healer.
- One of:
  - **Docker Desktop and kind** (the default). Tested with Docker Desktop
    29.9.3 and kind v0.30.0 on an Apple silicon Mac.
  - **k3s in a Lima VM**: see [clusters/k3s.md](clusters/k3s.md). Docker
    Desktop is still used to build the images.
- `kubectl`, `helm`, `jq`, `openssl`, `rsync`, `python3`; `shellcheck` to
  check the scripts.

## Quick start

```sh
./playground.sh up                      # build, cluster, healer, deploy; waits until orders flow end to end
recipes/poison-message/run.sh           # or any recipe below
./playground.sh down                    # delete the cluster, stop the healer
```

For k3s, put `CLUSTER=k3s` in front of each command. `./playground.sh fault
<name>`, `watch` and `status` drive the shop by hand.

## Recipes

| Recipe | Detector | How the alert reaches heals | Heals side | Detector to heals |
|---|---|---|---|---|
| [poison-message](recipes/poison-message/README.md) | the payments service's own SDK (Python) | probe link (mutual TLS) | quarantines the message at the root | tested on kind and k3s (Lima) |
| [bad-deploy](recipes/bad-deploy/README.md) | heal-k8s | probe link (mutual TLS) | rolls the deployment back | tested on kind and k3s (Lima) |
| [shell-in-a-pod](recipes/shell-in-a-pod/README.md) | Falco 0.45 (modern eBPF); Tetragon 1.8 | Falcosidekick, Alertmanager webhook; Tetragon metrics, Prometheus rule, Alertmanager webhook | opens an incident; quarantine needs the security class and a quarantine remedy | tested on kind and k3s (Lima) |
| [new-egress](recipes/new-egress/README.md) | Cilium 1.20 with Hubble | Hubble metrics, Prometheus rule, Alertmanager webhook | opens an incident; denying egress needs the security class and an egress remedy | tested on kind and k3s (Lima), Cilium as CNI |
| [privileged-deploy](recipes/privileged-deploy/README.md) | Kyverno 1.20, audit mode | Kyverno metrics, Prometheus rule, Alertmanager webhook | opens an incident; the rollback proposal needs the security class | tested on kind and k3s (Lima) |
| [unsigned-image](recipes/unsigned-image/README.md) | cosign, Kyverno 1.20 ImageValidatingPolicy (audit) | Kyverno metrics, Prometheus rule, Alertmanager webhook | opens an incident; refusing unsigned digests needs signed known-good | tested on kind |
| [config-drift](recipes/config-drift/README.md) | a ConfigMap hash watcher (AIDE or auditd on VMs) | Alertmanager v2 API, Alertmanager webhook | opens an incident; reverting to known-good needs a revert remedy (drift pack) | tested on kind (VM variant untested) |
| [shirudo-observe](recipes/shirudo-observe/README.md) | Shirudo kernel-obs (eBPF) | OTLP/HTTP, OpenTelemetry Collector on the VM, heals OTLP ingest | would open an incident; containment needs the security class and a host executor | written, untested (needs a lab VM) |

The recipes that work through the Alertmanager webhook share one Prometheus
and Alertmanager, [lib/alerting/](lib/alerting/). Alertmanager posts to the
healer's `/ingest/alertmanager` with the playground's ingest token, and
every alert carries `heals_patient`. Pods reach the healer on your machine
as `host.docker.internal` under kind, or as 192.168.5.2 under Lima
([lib/common.sh](lib/common.sh)).

## The polyglot shop

[polyglot-shop/](polyglot-shop/README.md) is four services, each its own
patient in its own namespace, each linked to the healer over mutual TLS:

| Service | Language | heals integration | Its fault |
|---|---|---|---|
| orders | Elixir | patient zero with the BEAM probe (`heal_probe`) | `crash_loop`: the supervisor gives up |
| checkout | Go | sdk-go; heal-k8s watches its deployment | `gateway`: its payment gateway fails; `bad_deploy`: a revision that panics |
| payments | Python | sdk-py | `poison`: a message it can't decode blocks the queue |
| notifications | Rust | sdk-rs | `bad_config`: a config push breaks every send |

A load generator places 4 orders a second: orders, then checkout, then
payments, with notifications for the confirmation. Each service has an HTTP
fault switch (`POST /fault/<name>`). `./playground.sh fault <name>` flips it
and follows what happens. The failure cascades to the services downstream,
which report it as a dependency symptom. heals treats only the root
service, by its runbook in
[polyglot-shop/healer/playground.exs](polyglot-shop/healer/playground.exs).
The dependency incidents then close on their own.

## In this repository

- [playground.sh](playground.sh): builds the shop's images, makes the
  cluster, starts the healer from app, deploys, and runs faults.
- [polyglot-shop/](polyglot-shop/): the services, manifests and runbooks.
- [recipes/](recipes/): one folder per recipe.
- [lib/common.sh](lib/common.sh): what the recipe scripts share.
  [lib/alerting/](lib/alerting/) is Prometheus and Alertmanager;
  [lib/kyverno/](lib/kyverno/) is Kyverno.
- [clusters/k3s.md](clusters/k3s.md) and
  [clusters/lima-k3s.yaml](clusters/lima-k3s.yaml): k3s in Lima.
- [tools/check-playground.sh](tools/check-playground.sh): the playground's
  safety checks (ingest token, no plaintext, parameterised SQL) and
  shellcheck.
- [tools/check-links.py](tools/check-links.py): checks that every relative
  link in these READMEs resolves.
