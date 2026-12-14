# PLANNED: needs the security class and evidence capture (docs 23, items 1
# and 3), and a quarantine remedy (item 4). Not loaded by the playground.
#
# The response design 23 describes: treat it as security, ask for approval,
# capture evidence (pod spec, image digest, recent logs), then quarantine the
# pod out of its service while it keeps running for forensics.
#
# "Quarantine out of its service" doesn't exist as a remedy. The closest one
# that does is heal-k8s's isolate_workload: a NetworkPolicy that cuts the
# pod's traffic (ingress and egress, DNS kept unless "dns" => false) and
# leaves it running. It doesn't take the pod out of the Service's endpoints:
# the Service still routes to it, and those connections fail.
#
# Runbook syntax of polyglot-shop/healer/runbooks.exs; every key
# exists today.
%{
  name: "payments/shell_in_pod",
  patient: "payments",
  kind: "vital",
  # The Falco rule's name: Falcosidekick sends it as the alertname.
  source: "heals shell in a patient pod",
  executor: "probe:k8s",
  # Only the playground's ingest token may trigger it. In production give
  # Alertmanager its own token with an id and name "ingest:<id>" here.
  # "ingest:token" is the token of a healer from source; the released
  # playground's is "ingest:<12 hex>", which heals init prints
  # ($HEALS_PLAYGROUND_STATE/heals-init.log).
  senders: ["ingest:token"],
  reason: "An interactive shell was opened in a payments pod: cut that pod's traffic, keep it running for forensics.",
  # The alert's heals_subject is "pod/<name>" (falco-values.yaml), which is
  # the form isolate_workload takes.
  steps: [%{remedy: "isolate_workload", params: %{"workload" => "{{subject}}", "dns" => false}}]
}

# What is missing today:
#
# 1. Security class: nothing forces approval or freezes auto-heal on
#    payments. The closest today is the patient's autonomy mode:
#      Application.put_env(:healer, :healing,
#        Keyword.update!(Application.fetch_env!(:healer, :healing), :modes,
#          &Map.put(&1, "payments", :assist)))
#    (isolate_workload is level 3, which in assist waits for approval.)
# 2. Evidence before action: the pod spec, image digest and recent logs are
#    not captured into the incident. The Falco event's fields (image digest,
#    command line, user) are in the signal's data, as alert labels.
# 3. Quarantine out of the Service: not a remedy yet; isolate_workload above
#    is the closest.
# 4. The playground's heal-k8s may not isolate: its role (heal-k8s-act in
#    examples/polyglot-shop/deploy/heal-k8s.yaml) lacks networkpolicies
#    create and delete and pods patch, which isolate_workload needs
#    (probes/heal_k8s/deploy/rbac.yaml has them).
# 5. heal-k8s opens a session for payments only after its own first symptom
#    of payments; a shell makes none, so there may be no session to bind to.
