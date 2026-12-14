# k3s instead of kind

kind is the default cluster. Every script here also takes `CLUSTER=k3s`.
It then uses an existing k3s cluster, by your current kubeconfig context,
instead of creating a kind cluster. k3s in a Linux VM is also the better
home for kernel-level detectors such as Falco and Tetragon.

## Start k3s in Lima (Mac)

You need Lima 2.1.1 (`brew install lima`). k3s v1.37.3+k3s1 is pinned in
[lima-k3s.yaml](lima-k3s.yaml).

```sh
limactl start --name heals-k3s --tty=false clusters/lima-k3s.yaml
export KUBECONFIG="$HOME/.lima/heals-k3s/copied-from-guest/kubeconfig.yaml"
kubectl get nodes        # lima-heals-k3s Ready, v1.37.3+k3s1
```

For [the new-egress recipe](../recipes/new-egress/README.md), Cilium must
be the CNI. Start k3s with flannel and its network policy controller off,
then install Cilium with the recipe's `cluster.sh`:

```sh
limactl start --name heals-k3s --tty=false \
  --set '.param.k3sExec="--flannel-backend=none --disable-network-policy"' clusters/lima-k3s.yaml
CLUSTER=k3s recipes/new-egress/cluster.sh
```

The node stays `NotReady` until Cilium runs.

Colima is an alternative: `colima start --kubernetes` (k3s inside, on Lima).
Its VM sees the Mac at the same address.

## Many connections at once (recordings)

Lima forwards the API port (6443) to the Mac. Under many connections at
once (a recording's watches and log follows next to a demo's `kubectl
exec`), that forward can hang: `kubectl` then times out from the Mac while
k3s inside the VM is fine. An OpenSSH tunnel holds up; the API's
certificate names 127.0.0.1, so TLS still verifies:

```sh
ssh -F ~/.lima/heals-k3s/ssh.config -f -N -L 16443:127.0.0.1:6443 lima-heals-k3s
sed 's#127.0.0.1:6443#127.0.0.1:16443#' ~/.lima/heals-k3s/copied-from-guest/kubeconfig.yaml >~/.kube/heals-k3s-tunnel
export KUBECONFIG=~/.kube/heals-k3s-tunnel
```

If the forward has hung already, `limactl stop heals-k3s` and `limactl
start heals-k3s` clear it (the cluster keeps its state).

## How pods reach the healer

The healer runs on the Mac, on 127.0.0.1 (probe link 17443, HTTP ingest
17480).

- **kind on Docker Desktop:** pods reach the Mac as `host.docker.internal`.
- **Lima:** pods reach the Mac's loopback at **192.168.5.2**, Lima's host
  address. The VM calls it `host.lima.internal`, but pods resolve names
  through CoreDNS, which doesn't know that name. So the scripts use the IP.

The address is the variable `HEALS_HOST`. It defaults to
`host.docker.internal` under `CLUSTER=kind` and to `192.168.5.2` under
`CLUSTER=k3s`. Set it yourself for a k3s VM elsewhere: a Linux VM reaches
its host at its gateway address. [playground.sh](../playground.sh) uses
`HEALS_HOST` for the `heals-healer` ConfigMap the probes dial, and for the
healer certificate's subject alternative name: `IP:` for an address,
`DNS:` for a name. When the address changes, it issues the certificate
again. The recipes use the same address for Alertmanager's webhook
([lib/common.sh](../lib/common.sh)).

This was checked on Lima k3s: a pod's `wget http://192.168.5.2:17480/healthz`
answered `ok` from the playground healer on the Mac.

## Images

k3s has no `kind load`. [playground.sh](../playground.sh) still builds the
images with Docker on the Mac, then imports each one into k3s's containerd:

```sh
docker save heals-playground/checkout:<tag> | limactl shell heals-k3s sudo k3s ctr images import -
```

The shell on the node is the variable `HEALS_K3S_SHELL`, by default
`limactl shell heals-k3s`. For a Linux VM, use `ssh <vm>`. The manifests
use `imagePullPolicy: Never`, so the imported images are the ones that run.
The VM must have the Mac's CPU architecture (arm64 on Apple silicon), as
Lima's default VM does.

## The playground on k3s

Tested on 12 Dec 2026 with Lima 2.1.1 and k3s v1.37.3+k3s1 (Ubuntu 24.04,
arm64):

- `up` linked every probe over mutual TLS to the healer at 192.168.5.2,
  using the certificate's `IP:` SAN, and the flow came up;
- poison-message's and bad-deploy's `run.sh` passed;
- `down` removed the shop.

A second run, on a VM started without flannel and with Cilium installed by
`CLUSTER=k3s recipes/new-egress/cluster.sh`, ran the security recipes end
to end. Each opened its incident in heals through the Alertmanager
webhook:

- privileged-deploy (Kyverno);
- shell-in-a-pod (Falco and Tetragon; kernel 6.8 has the BTF both need);
- new-egress (Hubble).

```sh
CLUSTER=k3s ./playground.sh up
CLUSTER=k3s recipes/poison-message/run.sh
CLUSTER=k3s ./playground.sh down   # deletes the shop's namespaces; k3s stays
```

On 14 Dec 2026 the same VM (no flannel, Cilium 1.20.5) ran the security
response end to end with the v0.1.1 release and its signed policy file:
shell-in-a-pod (Falco and Tetragon), new-egress, privileged-deploy and the
[security demo](../recipes/security-demo/README.md), each approved with the
heals CLI and contained by heal-k8s (NetworkPolicies, which Cilium
enforces), and bad-deploy's rollback after them.
