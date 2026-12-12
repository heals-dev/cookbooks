# Unsigned image (needs: signed known-good)

**Detector:** cosign verification (or Kyverno verifyImages in audit mode).
**Break it:** push an unsigned checkout image under the same tag and roll it out.
**heals should:** refuse to heal onto the unsigned digest; propose rollback to the last signed digest.
**Check:** the running digest is the recorded signed one.
