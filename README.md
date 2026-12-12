# heals cookbooks

Recipes that break something real and show what heals does about it. Your
detectors detect; heals contains, restores known-good and leaves proof.

Every recipe runs against the polyglot shop from heals-dev/app
(`examples/polyglot-shop`, started with `tools/dev/playground.sh up`), on
kind unless it says otherwise. Each has: the detector, how to break it, what
heals should do, and how to check it happened.

| Recipe | Detector | Status |
|---|---|---|
| [poison-message](recipes/poison-message) | the service's own SDK | works today |
| [bad-deploy](recipes/bad-deploy) | heal-k8s | works today |
| [shell-in-a-pod](recipes/shell-in-a-pod) | Falco, Tetragon | needs the security class |
| [new-egress](recipes/new-egress) | Cilium with Hubble | needs the security class and an egress remedy |
| [unsigned-image](recipes/unsigned-image) | cosign | needs signed known-good |
| [config-drift](recipes/config-drift) | AIDE, auditd | needs the drift pack |
| [privileged-deploy](recipes/privileged-deploy) | Kyverno | needs the security class |
| [shirudo-observe](recipes/shirudo-observe) | Shirudo (eBPF) | needs a lab VM and the security class |

heals doesn't ship its own eBPF: Falco, Tetragon, Cilium and Shirudo bring
it, and heals responds through its own signed, policy-gated remedies. The
design is in heals-dev/docs, `23-security-response.md`.
