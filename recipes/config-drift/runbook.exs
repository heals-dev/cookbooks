# PLANNED: needs a ConfigMap revert-to-known-good remedy (the drift pack,
# docs 23 "Restore the known-good config and verify its hash"). Not loaded
# by the playground.
#
# The response: put checkout-flags back to its last pinned content and
# verify that its hash matches heals.dev/known-good-sha256 again.
#
# heal-k8s has no such remedy. What it has for ConfigMaps is set_flag: it
# sets one flagd flag's defaultVariant and/or state in a ConfigMap labelled
# for the patient, reversibly. When the drift is a flag flip, as in this
# recipe, that is the closest existing response: set the flag back.
#
# Elixir runbook syntax (config :healer, :runbooks; polyglot-shop/healer/policy.json
# has the same keys as JSON); every key exists.
%{
  name: "checkout/config_drift",
  patient: "checkout",
  kind: "vital",
  source: "ConfigMapDrift",
  subject: "configmap/checkout-flags",
  executor: "probe:k8s",
  # Only the playground's ingest token may trigger it. In production give
  # Alertmanager its own token with an id and name "ingest:<id>" here.
  # "ingest:token" is the token of a healer from source; the released
  # playground's is "ingest:<12 hex>", which heals init prints
  # ($HEALS_PLAYGROUND_STATE/heals-init.log).
  senders: ["ingest:token"],
  reason: "checkout-flags changed with no change record: put fast-checkout back to its known-good variant.",
  steps: [
    %{
      remedy: "set_flag",
      params: %{
        "configmap" => "checkout-flags",
        "namespace" => "shop-checkout",
        "flag" => "fast-checkout",
        "variant" => "off"
      }
    }
  ]
}

# What is missing:
#
# 1. A revert remedy: the runbook above hard-codes the known-good variant;
#    a hand edit of anything else (another key, another flag) isn't covered.
#    heals would need the known-good content itself (a stored copy, or the
#    deploy's source of truth), a remedy that writes it back whole, and a
#    check of the hash afterwards.
# 2. The playground's heal-k8s role grants configmaps get, list and update,
#    so set_flag itself is allowed there; but heal-k8s opens a session for
#    checkout only on its own first symptom of checkout, and a flag flip
#    makes none, so there may be no session to bind to.
# 3. Approval: a config change by heals is level 2, which assist runs
#    without approval; drift that may be an attack wants the security class.
