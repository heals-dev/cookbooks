# New outbound connection (needs: security class, egress remedy)

**Detector:** Cilium with Hubble (flow logs).
**Break it:** make checkout call an address it never called before.
**heals should:** ask for approval, then deny the pod's egress with a CiliumNetworkPolicy; keep the pod for forensics.
**Check:** the flow is denied in Hubble; the policy and its undo are in the intent log.
