# New outbound connection

checkout starts sending to an address outside the cluster that it never
used before. [Cilium's Hubble](https://docs.cilium.io/en/stable/observability/hubble/)
records the flow, a Prometheus rule notices the new destination, and
Alertmanager hands the alert to heals. heals opens an incident for
checkout, one per new destination.

## What you need

- **Cilium as the cluster's CNI.** The CNI is chosen when the cluster is
  made, so this recipe makes its own variant of the playground cluster.
  [playground.sh](../../playground.sh) doesn't change.
  - **kind:** [cluster.sh](cluster.sh) creates `heals-playground` (the
    same name and kubeconfig `~/.kube/heals-playground`) from
    [kind-cilium.yaml](kind-cilium.yaml), with no default CNI, then
    installs Cilium. `./playground.sh up` then finds the cluster there and
    deploys onto it. If a playground cluster already exists, run
    `./playground.sh down` first; `cluster.sh` refuses otherwise.
  - **k3s:** start k3s with flannel and its network policy controller off
    (`--flannel-backend=none --disable-network-policy`, see
    [clusters/k3s.md](../../clusters/k3s.md)), then run
    `CLUSTER=k3s recipes/new-egress/cluster.sh`.
- `kubectl`, `helm`, `jq`, `docker`, kind.

## Run it

```sh
./playground.sh down                 # if a playground is up
recipes/new-egress/cluster.sh        # kind cluster with Cilium 1.20.5 and Hubble
./playground.sh up
recipes/new-egress/install.sh        # Prometheus and Alertmanager, the alert rule
recipes/new-egress/break.sh          # checkout fetches http://1.1.1.1/ (TARGET= picks another)
recipes/new-egress/check.sh          # waits for heals' incident
```

## What happens

1. **Detector.** Hubble's flow metric has one series per source workload
   and destination IP ([cilium-values.yaml](cilium-values.yaml)). A
   destination that is new for a workload is therefore a new series.
   `break.sh` adds an ephemeral busybox container to the checkout pod. It
   shares the pod's network, so Hubble attributes the flow to checkout.
2. **Alert.** The rule `HubbleNewEgress` keeps external egress series (no
   destination namespace) from shop workloads that didn't exist 30 minutes
   earlier (`unless ... offset 30m`). It leaves out:
   - the pod network (10.0.0.0/8);
   - kind's node network (172.16.0.0/12);
   - the healer's address, which every probe dials: 192.168.65.254 for
     Docker Desktop, 192.168.5.2 for Lima.

   Add your own known destinations to that list. `heals_patient` comes from
   the namespace, and `heals_subject` is the destination IP.
3. **heals.** Alertmanager's webhook sends the alert to the healer's
   `/ingest/alertmanager`, with the run's token. heals records a `vital`
   signal and opens an incident.

Seen on kind with Cilium, 12 Dec 2026. A fetch of 1.1.1.1 and then one of
1.0.0.1 gave one incident each:

```
8987fd70-...|HubbleNewEgress|1.1.1.1|1|ingest:token
5245a7c0-...|HubbleNewEgress|1.0.0.1|1|ingest:token
```

Recording: [demo.cast](demo.cast)

One series per destination IP is fine for the shop's few pods. In a large
cluster, limit `destination_ip` to the workloads you watch, or alert on
Hubble's `drop` metric behind a default-deny egress policy.

## What heals does

Today, heals opens the incident. No runbook matches the signal, so heals
proposes nothing. Once the destination is 30 minutes old, it no longer
counts as new, the alert stops, and the incident closes.

The response design 23 describes is to ask for approval, then deny
checkout's egress with a CiliumNetworkPolicy and keep the pod for
forensics. That needs the security class and an egress-deny remedy, which
heals doesn't have yet. There is no CiliumNetworkPolicy remedy either.

The closest remedy that exists is heal-k8s's `isolate_workload`, a
Kubernetes NetworkPolicy, which Cilium enforces. It cuts both directions,
keeps DNS and the healer's address, and opens only the allow rules it is
given. [runbook.exs](runbook.exs) uses it, with ingress from orders
allowed. It also notes two limits:

- it cuts checkout's own calls to payments;
- the playground's heal-k8s role can't create NetworkPolicies.

Also seen on k3s v1.37.3+k3s1 in Lima, started without flannel, with
Cilium installed by `CLUSTER=k3s cluster.sh`, 12 Dec 2026:

```
incident c32cef52-...: vital HubbleNewEgress 1.1.1.1 (warning), open, 1 signals, opened by ingest:token
```

## Files

- [kind-cilium.yaml](kind-cilium.yaml): kind config with no default CNI.
  Node image `kindest/node:v1.34.0`, pinned by digest (kind v0.30.0).
- [cilium-values.yaml](cilium-values.yaml): the cilium/cilium chart 1.20.5,
  with Hubble, Hubble Relay and flow metrics.
- [cluster.sh](cluster.sh): the kind variant with Cilium, or Cilium on
  k3s.
- [rules.yml](rules.yml): the Prometheus alert rule.
- [install.sh](install.sh): [lib/alerting/](../../lib/alerting/) and the
  rule. It checks that Cilium is there.
- [break.sh](break.sh): the outbound fetch, from busybox 1.37.0.
- [check.sh](check.sh): asserts heals' incident for checkout, with that
  source, opened through HTTP ingest.
- [runbook.exs](runbook.exs): the response, planned.
