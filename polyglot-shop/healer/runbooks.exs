# The shop's runbooks and the playground's quiet period, applied to a
# healer. playground.sh applies it in both of its modes:
#
#   the release (default)  on the running healer, through its own rpc:
#                          docker exec <healer> /app/bin/healer rpc '<this file>'
#   from source            before the healer starts (playground.exs, mix run)
#
# Its value is the runbooks' names. The release keeps what this sets until
# it restarts: playground.sh's `up` applies it again each time, and the
# playground's healer container doesn't restart on its own.
#
# Every runbook names its executor and its senders as exact principals:
# "patient:<name>" is only the service's own SDK or BEAM probe, with the
# certificate for spiffe://heals.dev/patient/<name>; "probe:k8s" is only
# heal-k8s, with the certificate for spiffe://heals.dev/probe/k8s. So the
# checkout app can't make heal-k8s roll back its own deployment, and
# heal-k8s's reports can't trigger the app's circuit breaker.
runbooks = [
  %{
    name: "checkout/payment_gateway_down",
    patient: "checkout",
    kind: "crash",
    source: "payments-gateway",
    executor: "patient:checkout",
    senders: ["patient:checkout"],
    reason: "checkout's payment gateway is failing: open the circuit to the fallback queue.",
    steps: [%{remedy: "open_circuit", params: %{}}]
  },
  %{
    name: "checkout/crash_loop_after_deploy",
    patient: "checkout",
    kind: "crash",
    source: "deployment/checkout",
    executor: "probe:k8s",
    senders: ["probe:k8s"],
    reason: "checkout is crash-looping after a deploy: return it to its previous revision.",
    steps: [%{remedy: "rollback_rollout", params: %{"workload" => "{{source}}"}}]
  },
  %{
    name: "payments/poison_message",
    patient: "payments",
    kind: "crash",
    source: "payments-consumer",
    executor: "patient:payments",
    senders: ["patient:payments"],
    reason: "A poison payment blocks the queue: quarantine it.",
    steps: [%{remedy: "quarantine_message", params: %{}}]
  },
  %{
    name: "notifications/bad_config",
    patient: "notifications",
    kind: "crash",
    source: "notifications-sender",
    executor: "patient:notifications",
    senders: ["patient:notifications"],
    reason: "Every send fails since a config push: put the last known-good config back.",
    steps: [%{remedy: "revert_config", params: %{}}]
  },
  %{
    name: "orders/orders_gave_up",
    patient: "orders",
    kind: "supervisor_gave_up",
    source: "Elixir.PatientZero.Orders.Supervisor",
    executor: "patient:orders",
    senders: ["patient:orders"],
    reason: "The orders supervisor gave up: quarantine the poison order, restart the subtree.",
    steps: [
      %{remedy: "quarantine_message", params: %{}},
      %{
        remedy: "restart_child",
        params: %{"supervisor" => "Elixir.Orders.Supervisor", "child" => "{{source}}"}
      }
    ]
  }
]

# Dependency symptoms (a "vital" signal, source "dependency_degraded",
# subject the dependency) are context, and no runbook here matches them: the
# dependency's own probe reports the root cause, and its runbook heals it.
# Once it is healed the symptoms stop and their incidents close untreated.
:ok = Healer.Healing.Runbooks.check(runbooks)
Application.put_env(:healer, :runbooks, runbooks)

# Incidents close after 45 s without signals (default 5 min), so a fault's
# incidents close, and the Scribe writes their reports, within the demo. 45 s
# is past the 10 s grace and 30 s settle window of a treatment.
Application.put_env(
  :healer,
  :triage,
  Keyword.put(Application.fetch_env!(:healer, :triage), :quiet_after_ms, 45_000)
)

Enum.map_join(runbooks, ", ", & &1.name)
