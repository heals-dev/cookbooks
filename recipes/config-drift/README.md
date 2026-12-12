# Config drift (needs: drift pack)

**Detector:** AIDE or auditd on the edge host.
**Break it:** edit nginx.conf with no change record.
**heals should:** restore the known-good config and verify its hash.
**Check:** the file hash matches the recorded known-good.
