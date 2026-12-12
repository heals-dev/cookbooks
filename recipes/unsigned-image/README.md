# Unsigned image

checkout runs from a local registry, and its good image is signed with
[cosign](https://docs.sigstore.dev/cosign/signing/overview/). Someone pushes an
unsigned image under the same tag and rolls checkout out onto it.
[Kyverno](https://kyverno.io/docs/)'s ImageValidatingPolicy, in audit mode,
lets the image run and records that no signature verifies. A Prometheus
rule turns the record into an alert, and Alertmanager hands it to heals.
heals then receives a signal for checkout.

## What you need

- The playground up on kind: `./playground.sh up` from the cookbooks root.
- `cosign` (tested with v3.1.6), `kubectl`, `helm`, `jq`, `docker`, `curl`,
  `python3`.

## Run it

```sh
recipes/unsigned-image/install.sh    # registry, test key, signed image, Kyverno policy, alert rule
recipes/unsigned-image/break.sh      # unsigned image under the same tag, rolled out
recipes/unsigned-image/check.sh      # waits for heals' signal
```

`install.sh` switches checkout to `heals-registry:5000/heals/checkout:shop`
with `imagePullPolicy: Always`. To put the playground's own image back, run
`./playground.sh up` again.

## What happens

1. **Registry.** [registry.sh](registry.sh) runs `registry:2.8.3` as the
   container `heals-registry` on kind's Docker network, which is kind's
   local-registry pattern. Your machine pushes to it as `localhost:5001`, and
   the cluster pulls from it as `heals-registry:5000`. The playground's
   kind cluster is made without containerd's registry `config_path`, so the
   script turns it on in the node and restarts containerd. Running pods
   keep running.
2. **Signing.** `install.sh` makes a cosign key pair for the run in
   `~/.cache/heals-playground/cosign` (mode 0600, random password), never
   in this repository. It pushes the playground's checkout image and signs
   its digest, with no transparency log, and with the identity the cluster
   sees (`--sign-container-identity heals-registry:5000/heals/checkout`). It
   also keeps that digest as the known-good one.
3. **Detector.** The ImageValidatingPolicy `heals-signed-images` checks
   every image from `heals-registry:5000/*` in `shop-*` namespaces against
   the run's public key, with `validationActions: [Audit]`. The signed image
   passes. The unsigned one fails with "no signatures found" and is counted
   in `kyverno_image_validating_policy_results_total`.
4. **Alert.** The rule `KyvernoUnsignedImage` sets `heals_patient` from the
   namespace. Alertmanager's webhook sends it to heals.

Seen on kind, 12 Dec 2026. `break.sh` printed:

```
the tag now names sha256:d1e47f15...; signed was sha256:35ce494c...
running: heals-registry:5000/heals/checkout@sha256:d1e47f15...
```

heals received the alert's two signals (Deployment and Pod) 19 s after the
break. They went into the open incident `6aa39a3c`, `KyvernoUnsignedImage`
for checkout, opened by `ingest:token`. That incident had been opened 5
minutes earlier, by the same alert from a manual try on the previous
cluster. `check.sh` therefore asserts on signals heals received after
`break.sh` ran, not on when an incident was opened.

## What heals does

Today, heals receives the signal and keeps it in the checkout incident. No
runbook matches the signal, so heals proposes nothing.

The response design 23 describes is to refuse to heal onto the unsigned
digest and propose a rollback to the last signed digest, with approval.
That needs signed known-good, which heals doesn't have yet. heals would
record each deployment's last digest that verified, roll back to that
digest pinned (`image@sha256:...`), and refuse any heal onto a digest it
can't verify. [runbook.exs](runbook.exs) writes the response with today's
`rollback_rollout` and explains why that isn't enough here. The previous
revision names the same tag, and with `imagePullPolicy: Always` it would
pull the unsigned digest again.

On k3s: not written. The registry needs k3s's `registries.yaml` instead of
kind's containerd config.

## Files

- [registry.sh](registry.sh): the local registry, and containerd in the
  kind node set to pull it over HTTP.
- [policy.yaml](policy.yaml): the ImageValidatingPolicy (Audit), with a
  placeholder for the run's public key.
- [rules.yml](rules.yml): the Prometheus alert rule.
- [install.sh](install.sh): the registry,
  [lib/alerting/](../../lib/alerting/), [lib/kyverno/](../../lib/kyverno/)
  (Kyverno v1.20.0), the key, the signed image, the policy and the rule.
- [digest.sh](digest.sh): the digest the registry serves for the tag.
- [break.sh](break.sh): the unsigned push and rollout.
- [check.sh](check.sh): asserts heals' signal for checkout, with that
  source, received through HTTP ingest after the break.
- [runbook.exs](runbook.exs): the response, planned.
