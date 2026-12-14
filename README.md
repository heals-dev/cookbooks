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
    app/            heals-dev/app: the BEAM probe libraries orders is built with
    cookbooks/      this repository
    sdk-go/  sdk-py/  sdk-rs/
  ```

  `HEALS_APP_DIR` and `HEALS_SDK_DIR` point elsewhere if yours differ.
- [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) 2
  or later: `up` runs the released healer and heal-k8s only once their
  signatures verify.
- One of:
  - **Docker Desktop and kind** (the default). Tested with Docker Desktop
    29.9.3 and kind v0.30.0 on an Apple silicon Mac.
  - **k3s in a Lima VM**: see [clusters/k3s.md](clusters/k3s.md). Docker
    Desktop is still used to build the images and run the healer.
- `kubectl`, `helm`, `jq`, `openssl`, `rsync`, `python3`; `shellcheck` to
  check the scripts.
- From source only (`HEALS_FROM_SOURCE=1`): [mise](https://mise.jdx.dev)
  with app's Erlang and Elixir (`mise install` in app).

## Quick start

```sh
./playground.sh up                      # verify the release, healer, cluster, deploy; ends with heals doctor
recipes/poison-message/run.sh           # or any recipe below
./playground.sh down                    # delete the cluster, stop the healer
```

For k3s, put `CLUSTER=k3s` in front of each command. `./playground.sh fault
<name>`, `watch` and `status` drive the shop by hand; `./playground.sh
doctor` runs `heals doctor` again.

## The healer: the release, or from source

By default the playground runs heals as released: the healer and heal-k8s
from the v0.1.1 images, by the digests pinned at the top of
[playground.sh](playground.sh) (`heals_version`, `healer_image`,
`heal_k8s_image`). `up` checks each with `cosign verify` against the
identity of heals-dev/app's release workflow for that tag, and stops if
cosign is missing or a signature doesn't verify. Then:

1. `heals init`, from the healer image, writes the playground's CA,
   certificates, keys and tokens into `~/.cache/heals-playground/heals`: the
   healer's certificate (for `host.docker.internal` under kind, 192.168.5.2
   under k3s, and `localhost`), one per service, one for heal-k8s
   (`probe:k8s`, a multi-patient probe for every service), the signing key
   whose public half every probe pins, the policy key (`ca/policy.key.json`),
   two ingest tokens (sender `playground`, and `alertmanager` for the
   recipes' Alertmanager) and two approvers (`playground` and `security`: a
   forward-only step, such as quarantining a pod, needs two people). `up`
   runs it again each time; what exists is kept, so the tokens and their
   principals stay.
2. The healer and its Postgres start in containers, as heals-dev/app's
   `deploy/compose` runs them (read-only root filesystems, no capabilities),
   from [polyglot-shop/healer/compose.yaml](polyglot-shop/healer/compose.yaml):
   the probe link on 127.0.0.1:17443 (mutual TLS), HTTP ingest on
   127.0.0.1:17480 (TLS and the token), the approvals API on
   127.0.0.1:17490. Nothing is published off this machine's loopback.
3. The healing policy is a signed file: the shop's runbooks, the security
   recipes' runbooks and security signal rules, and a 45 s quiet period,
   from [polyglot-shop/healer/policy.json](polyglot-shop/healer/policy.json).
   `up` fills in Alertmanager's ingest principal (`@ALERTMANAGER@`), writes
   it to `heals/healer/policy.json` and signs it with `heals policy sign`
   from the image. The healer reads it at start, and only signed; when the
   policy (or the approvers) changed, `up` recreates the healer, since a
   Compose bind mount keeps the file it was given. After an edit,
   `./playground.sh policy` signs it and recreates the healer.
4. heal-k8s runs in the cluster from its image, with `--offer-smoke`, and
   with what the security response needs: `--networkpolicy-enforced`,
   `--isolation-keep-egress` (the healer's probe link) and
   `--evidence-logs` (evidence includes the last log lines of the
   containers, redacted best-effort; the shop logs no secrets), and the RBAC
   for them ([polyglot-shop/deploy/heal-k8s.yaml](polyglot-shop/deploy/heal-k8s.yaml)).
   The four services and the load generator are built from source: they
   are the demo apps that use the SDKs.
5. When every probe has linked and orders flow, `up` runs `heals doctor
   --rpc '/app/bin/healer rpc' --smoke` in the healer's container: every
   line `pass` or `skip`, and a real heal of notifications with
   `smoke_noop`, carried by heal-k8s, that changes nothing. The healer
   allows one smoke heal per patient every 10 minutes:
   `HEALS_PLAYGROUND_SMOKE_PATIENT` picks another patient.

To try an unreleased healer or heal-k8s, run `up` with `HEALS_FROM_SOURCE=1`.
The healer then runs from app's `apps/healer` (mise, `mix run`) as a process
on 127.0.0.1:17443, with app's dev certificates and a database
(`heals_playground`) in app's dev Postgres, and heal-k8s is built from
`probes/heal_k8s`. It reads the same policy file, signed by a policy key
made for the playground in `~/.cache/heals-playground/policy.key.json` (with
app's `apps/heals_cli`). `up` records the mode; `fault`, `status` and `down`
follow it. Run `down` before switching modes. The security recipes' response
(approvals through the heals CLI, `lift`) needs the release.

## Recipes

| Recipe | Detector | How the alert reaches heals | Heals side | Detector to heals |
|---|---|---|---|---|
| [poison-message](recipes/poison-message/README.md) | the payments service's own SDK (Python) | probe link (mutual TLS) | quarantines the message at the root | tested on kind and k3s (Lima) |
| [bad-deploy](recipes/bad-deploy/README.md) | heal-k8s | probe link (mutual TLS) | rolls the deployment back | tested on kind and k3s (Lima) |
| [shell-in-a-pod](recipes/shell-in-a-pod/README.md) | Falco 0.45 (modern eBPF); Tetragon 1.8 | Falcosidekick, Alertmanager webhook; Tetragon metrics, Prometheus rule, Alertmanager webhook | opens a security incident and freezes payments; after two approvals, saves evidence, denies the pod's egress and takes the pod out of its Service | response tested on k3s (Lima) with Cilium; detection also on kind |
| [new-egress](recipes/new-egress/README.md) | Cilium 1.20 with Hubble | Hubble metrics, Prometheus rule, Alertmanager webhook | opens a security incident and freezes checkout; after approval, saves evidence and lets checkout reach only its dependencies | response tested on k3s (Lima), Cilium as CNI |
| [security-demo](recipes/security-demo/README.md) | Falco, Tetragon and Hubble together | as above | contains a shell and an outbound call in payments end to end, and prints a timeline | tested on k3s (Lima), Cilium as CNI |
| [privileged-deploy](recipes/privileged-deploy/README.md) | Kyverno 1.20, audit mode | Kyverno metrics, Prometheus rule, Alertmanager webhook | opens a security incident and freezes checkout; after approval, saves evidence and rolls back to the previous revision | response tested on k3s (Lima); detection also on kind |
| [unsigned-image](recipes/unsigned-image/README.md) | cosign, Kyverno 1.20 ImageValidatingPolicy (audit) | Kyverno metrics, Prometheus rule, Alertmanager webhook | opens an incident; refusing unsigned digests needs signed known-good | tested on kind |
| [config-drift](recipes/config-drift/README.md) | a ConfigMap hash watcher (AIDE or auditd on VMs) | Alertmanager v2 API, Alertmanager webhook | opens an incident; reverting to known-good needs a revert remedy (drift pack) | tested on kind (VM variant untested) |
| [shirudo-observe](recipes/shirudo-observe/README.md) | Shirudo kernel-obs (eBPF) | OTLP/HTTP, OpenTelemetry Collector on the VM, heals OTLP ingest | would open an incident; containment needs the security class and a host executor | written, untested (needs a lab VM) |

The recipes that work through the Alertmanager webhook share one Prometheus
and Alertmanager, [lib/alerting/](lib/alerting/). Alertmanager posts to the
healer's `/ingest/alertmanager` over TLS (it checks the healer's certificate
against the playground's CA) with its own ingest token (sender
`alertmanager`), and every alert carries `heals_patient`. The policy's
security rule names that sender, for the security recipes' alerts only
(by alert name), so their incidents are security incidents. Pods reach the healer on your machine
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
[polyglot-shop/healer/policy.json](polyglot-shop/healer/policy.json).
The dependency incidents then close on their own.

## In this repository

- [playground.sh](playground.sh): verifies and starts the released healer
  (or builds it from app), builds the shop's images, makes the cluster,
  deploys, runs `heals doctor`, and runs faults.
- [polyglot-shop/](polyglot-shop/): the services, manifests and runbooks.
- [recipes/](recipes/): one folder per recipe.
- [lib/common.sh](lib/common.sh): what the recipe scripts share;
  [lib/security.sh](lib/security.sh), what the security recipes share
  (approvals, checks, undo).
  [lib/alerting/](lib/alerting/) is Prometheus and Alertmanager;
  [lib/kyverno/](lib/kyverno/) is Kyverno.
- [clusters/k3s.md](clusters/k3s.md) and
  [clusters/lima-k3s.yaml](clusters/lima-k3s.yaml): k3s in Lima.
- [tools/check-playground.sh](tools/check-playground.sh): the playground's
  safety checks (ingest token, no plaintext, release images pinned by digest
  and verified, loopback only, parameterised SQL) and shellcheck.
- [tools/check-links.py](tools/check-links.py): checks that every relative
  link in these READMEs resolves.
