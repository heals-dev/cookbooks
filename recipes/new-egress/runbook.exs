# PLANNED: needs the security class (docs 23, item 1) and an egress-deny
# remedy (item 4). Not loaded by the playground.
#
# The response design 23 describes: ask for approval, then deny checkout's
# egress with a CiliumNetworkPolicy, and keep the pod for forensics.
#
# There is no egress-deny remedy and no CiliumNetworkPolicy remedy. The
# closest one that exists is heal-k8s's isolate_workload: a Kubernetes
# NetworkPolicy (which Cilium enforces) that cuts the workload's traffic
# both ways, keeps DNS unless told not to, keeps heal-k8s's
# --isolation-keep-egress entries (the healer's address, so the patient's
# own probe keeps reporting), and opens only the allow rules in params. To
# get close to "deny egress only", allow the ingress the shop needs: orders
# calls checkout on 8080.
#
# Runbook syntax of polyglot-shop/healer/runbooks.exs; every key
# exists today.
%{
  name: "checkout/new_egress",
  patient: "checkout",
  kind: "vital",
  source: "HubbleNewEgress",
  executor: "probe:k8s",
  # Only the playground's ingest token may trigger it. In production give
  # Alertmanager its own token with an id and name "ingest:<id>" here.
  # "ingest:token" is the token of a healer from source; the released
  # playground's is "ingest:<12 hex>", which heals init prints
  # ($HEALS_PLAYGROUND_STATE/heals-init.log).
  senders: ["ingest:token"],
  reason: "checkout sent to an address outside the cluster it never used: cut its egress, keep it running.",
  steps: [
    %{
      remedy: "isolate_workload",
      params: %{
        "workload" => "deployment/checkout",
        "allow_ingress" => [
          %{"namespace" => "shop-orders", "ports" => [%{"port" => 8080, "protocol" => "TCP"}]}
        ]
      }
    }
  ]
}

# What is missing today:
#
# 1. Security class: nothing forces approval or freezes auto-heal on
#    checkout. The closest today is the patient's autonomy mode, :assist
#    (isolate_workload is level 3, which waits for approval there).
# 2. Egress deny and CiliumNetworkPolicy: isolate_workload also cuts
#    checkout's own calls to payments and notifications (no allow_egress
#    here), so checkout stops working. A CiliumNetworkPolicy remedy could
#    deny only world egress, or allow egress to named domains (toFQDNs).
# 3. A NetworkPolicy ends new connections only: Cilium doesn't cut flows
#    that were established before it. heal-k8s says so in its result.
# 4. The playground's heal-k8s may not isolate (heal-k8s-act lacks
#    networkpolicies create and delete), and links for checkout only after
#    its own first symptom of checkout.
