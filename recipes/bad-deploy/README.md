# Bad deploy (works today)

**Detector:** heal-k8s watching the checkout deployment's pods.
**Break it:** `tools/dev/playground.sh fault bad_deploy` (a revision that panics 3 s after start).
**heals should:** roll the deployment back to the revision that worked (`rollback_rollout`).
**Check:** revision and `RELEASE` back to the previous values; treatment `kept`.
