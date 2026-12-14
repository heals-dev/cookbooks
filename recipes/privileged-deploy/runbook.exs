# PLANNED: needs the security class (docs 23, "Security class by rule") and
# deploy correlation (docs 23, item 5). Not loaded by the playground today.
#
# The response design 23 describes: flag the privileged rollout as security
# and propose rolling back to the previous revision, never without approval.
# Written in the runbook syntax of polyglot-shop/healer/runbooks.exs;
# every key here exists today. What doesn't exist yet is said below.
%{
  name: "checkout/privileged_deploy",
  patient: "checkout",
  # Alertmanager alerts without heals_kind are vitals.
  kind: "vital",
  # The Prometheus alert's name is the signal's source.
  source: "KyvernoPrivilegedContainer",
  # heal-k8s carries the rollback, by its certificate.
  executor: "probe:k8s",
  # Only the playground's ingest token (short form HEALS_INGEST_TOKEN) may
  # trigger it. A production setup gives Alertmanager its own token with an
  # id, and names "ingest:<id>" here.
  # "ingest:token" is the token of a healer from source; the released
  # playground's is "ingest:<12 hex>", which heals init prints
  # ($HEALS_PLAYGROUND_STATE/heals-init.log).
  senders: ["ingest:token"],
  reason: "Kyverno let in a privileged checkout container (audit mode): return checkout to its previous revision.",
  # The alert can't name the rolled-out workload (Kyverno's metric carries the
  # namespace, not the name), so the workload is fixed here.
  steps: [%{remedy: "rollback_rollout", params: %{"workload" => "deployment/checkout"}}]
}

# What is missing today, so this doesn't run as the design means:
#
# 1. Security class: nothing marks this incident security, so it isn't
#    forced to approval, security isn't notified, and auto-heal on checkout
#    doesn't freeze. The closest today is the patient's autonomy mode, which
#    makes every treatment of checkout wait for approval:
#
#      Application.put_env(:healer, :healing,
#        Keyword.update!(Application.fetch_env!(:healer, :healing), :modes,
#          &Map.put(&1, "checkout", :assist)))
#
# 2. Deploy correlation: rollback_rollout refuses a deployment with no
#    rollout in the last hour (rollout_within_minutes, at most 24 h), which
#    holds here; but the incident isn't tied to the rollout that caused it,
#    so the revision rolled back to is simply the one before the current.
#
# 3. The executor: heal-k8s opens a session for a patient on its own first
#    symptom of that patient. A privileged pod that runs fine makes no
#    symptom, so there may be no probe:k8s session for checkout to bind the
#    treatment to, and the healer proposes nothing.
#
# 4. Evidence: the Kyverno policy report isn't captured into the incident;
#    only the alert's labels and annotations are (signal data).
