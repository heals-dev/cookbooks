# PLANNED: needs signed known-good (docs 23, "Known-good means signed") and
# the security class (item 1). Not loaded by the playground.
#
# The response design 23 describes: refuse to heal onto the unsigned
# digest; propose a rollback to the last signed digest, with approval.
#
# Elixir runbook syntax (config :healer, :runbooks; polyglot-shop/healer/policy.json
# has the same keys as JSON); every key exists
# today. What doesn't exist is below.
%{
  name: "checkout/unsigned_image",
  patient: "checkout",
  kind: "vital",
  source: "KyvernoUnsignedImage",
  executor: "probe:k8s",
  # Only the playground's ingest token may trigger it. In production give
  # Alertmanager its own token with an id and name "ingest:<id>" here.
  # "ingest:token" is the token of a healer from source; the released
  # playground's is "ingest:<12 hex>", which heals init prints
  # ($HEALS_PLAYGROUND_STATE/heals-init.log).
  senders: ["ingest:token"],
  reason: "checkout runs an image digest the shop's key didn't sign: return it to the last signed one.",
  steps: [%{remedy: "rollback_rollout", params: %{"workload" => "deployment/checkout"}}]
}

# Why this isn't the planned response yet:
#
# 1. Signed known-good: heals records no image digests and checks no
#    signatures. rollback_rollout goes back to the previous ReplicaSet's
#    template, which here is the same tag (heals-registry:5000/heals/checkout:shop):
#    with imagePullPolicy Always it pulls the tag again and gets the unsigned
#    digest back. The planned remedy records each deployment's last digest
#    that verified (cosign) and rolls back to that digest, pinned
#    (image@sha256:...), and refuses any heal onto a digest it can't verify.
# 2. Security class: nothing forces approval or freezes auto-heal on
#    checkout; the closest today is the patient's autonomy mode, :assist.
# 3. A heal-k8s session for checkout opens only on heal-k8s's own first
#    symptom of checkout; an unsigned image that runs fine makes none.
