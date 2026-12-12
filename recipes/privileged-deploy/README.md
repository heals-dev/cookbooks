# Privileged deploy (needs: security class)

**Detector:** Kyverno, policy in audit mode.
**Break it:** roll out a deployment with `privileged: true`.
**heals should:** flag it as security and propose rolling back to the previous revision.
**Check:** the previous revision runs; the policy report is in the incident.
