# Shell in a pod (needs: security class)

**Detector:** Falco or Tetragon on the cluster.
**Break it:** `kubectl exec` a shell into the payments pod.
**heals should:** treat it as security: ask for approval, capture evidence (pod spec, image digest, recent logs), then quarantine the pod out of its service while it keeps running for forensics.
**Check:** the pod has no service endpoints; the evidence is in the incident report.
