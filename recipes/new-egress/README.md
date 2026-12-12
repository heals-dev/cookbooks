# New outbound connection

checkout starts sending to an address outside the cluster that it never
used before. Cilium's Hubble records the flow, and Prometheus alerts on the
new destination. Alertmanager hands the alert to heals, which opens an
incident for checkout.

```
Cilium + Hubble flow metrics -> Prometheus rule (new external destination)
  -> Alertmanager -> heals /ingest/alertmanager (heals_patient=checkout)
```

## The cluster: a variant of the playground's

Hubble needs Cilium as the cluster's CNI, and the CNI is chosen when the
cluster is made. So this recipe makes its own variant of the playground
cluster, without changing the playground:

- **kind:** `cluster.sh` creates `heals-playground` (same name, same
  kubeconfig `~/.kube/heals-playground`) from `kind-cilium.yaml`, which has
  `disableDefaultCNI: true`, then installs Cilium. When you then run
  `tools/dev/playground.sh up`, it finds the cluster already there and
  deploys the shop onto it. Run `playground.sh down` first if a playground
  cluster exists; `cluster.sh` refuses otherwise.
- **k3s:** start k3s with flannel and its network policy controller off
  (`--flannel-backend=none --disable-network-policy`, see
  [clusters/k3s.md](../../clusters/k3s.md)). Then run
  `CLUSTER=k3s cluster.sh`, which installs Cilium into the current context.

Everything else in the playground works on the variant. All the other
recipes were tested on it too.

## What's here

| File | What it is |
|---|---|
| `kind-cilium.yaml` | kind config: no default CNI, node image `kindest/node:v1.34.0` pinned by digest (kind v0.30.0) |
| `cilium-values.yaml` | Cilium with Hubble, Hubble Relay and flow metrics. Labels: source namespace and workload, destination namespace and IP, direction. |
| `cluster.sh` | Creates the kind variant and installs Cilium, or installs Cilium on k3s |
| `rules.yml` | The Prometheus alert `HubbleNewEgress` |
| `install.sh` | Prometheus and Alertmanager ([lib/alerting](../../lib/alerting)) and the rule. It checks that Cilium is there. |
| `break.sh` | An ephemeral busybox container in the checkout pod fetches `http://1.1.1.1/` (`TARGET=` picks another address) |
| `check.sh` | Waits for heals' incident: patient `checkout`, source `HubbleNewEgress`, opened by an ingest token |
| `runbook.exs` | The response design 23 describes, as a runbook. It needs features heals doesn't have yet (see below). |

Pinned versions: cilium/cilium chart 1.20.5, prometheus-community/prometheus
chart 31.2.0, busybox 1.37.0.

## "Never called before", as a rule

Hubble's flow metric has one series per source workload and destination
IP. A destination that is new for a workload is therefore a new series.
The rule keeps external egress series (no destination namespace) that
didn't exist 30 minutes earlier (`unless ... offset 30m`). It leaves out:

- the pod network (10.0.0.0/8);
- kind's node network (172.16.0.0/12);
- the healer's address, which every patient's probe dials: 192.168.65.254
  for Docker Desktop's host, 192.168.5.2 for Lima's.

Add your own known destinations to that list. `heals_patient` comes from
the namespace (`shop-<patient>`). `heals_subject` is the destination IP, so
each new destination gets its own incident.

One series per destination IP is fine for the shop's few pods. In a large
cluster, limit `destination_ip` to the workloads you watch, or alert on
Hubble's `drop` metric behind a default-deny egress policy.

## Run it

```sh
tools/dev/playground.sh down                 # in heals-dev/app, if a playground is up
recipes/new-egress/cluster.sh
tools/dev/playground.sh up                   # in heals-dev/app
recipes/new-egress/install.sh
recipes/new-egress/break.sh
recipes/new-egress/check.sh
```

## What heals does

The alert becomes a `vital` signal: patient `checkout`, source
`HubbleNewEgress`, subject the destination IP, severity `warning`. heals
opens an incident for it. No runbook matches the signal, so heals proposes
nothing. Once the destination is 30 minutes old, it no longer counts as
new, the alert stops, and the incident closes.

Tested on kind (Docker Desktop, Cilium 1.20.5 as CNI), 12 Dec 2026:

```
shop-checkout/checkout-65cbf88bb-zkrhh -> http://1.1.1.1/ (ephemeral container, busybox 1.37.0)
connected
incident af76a86a-...: vital HubbleNewEgress  (warning), open, 1 signals, opened by ingest:token
```

That first incident has no subject, because the rule didn't set
`heals_subject` yet. With the subject added, `TARGET=1.0.0.1` gave one
incident per destination:

```
5245a7c0-...|HubbleNewEgress|1.0.0.1|1|ingest:token
8987fd70-...|HubbleNewEgress|1.1.1.1|1|ingest:token
```

The response design 23 describes is to ask for approval, then deny
checkout's egress with a CiliumNetworkPolicy and keep the pod for
forensics. That needs the security class and an egress-deny remedy, which
heals doesn't have yet. There is also no CiliumNetworkPolicy remedy. The
closest remedy that exists is heal-k8s's `isolate_workload`, a Kubernetes
NetworkPolicy, which Cilium enforces. It cuts both directions, keeps DNS
and the healer's address, and opens only the allow rules you give it.
`runbook.exs` uses it, with ingress from orders allowed. It also notes
that this cuts checkout's own calls to payments, and that the playground's
heal-k8s role can't create NetworkPolicies yet.

## On k3s

Written, untested. `CLUSTER=k3s recipes/new-egress/cluster.sh` installs
Cilium with the same values. With k3s's flannel off, nodes stay `NotReady`
until Cilium runs. The shop doesn't run on k3s yet.
