# Poison message (works today)

**Detector:** the payments service itself (Python SDK): a message it can't decode, after 3 failed deliveries.
**Break it:** `tools/dev/playground.sh fault poison` in heals-dev/app.
**heals should:** quarantine the message at the root (payments) only; checkout and orders open dependency incidents that close on their own.
**Check:** the treatment is `kept`; payments `dead_letters` holds the message; e2e success back to 100%.
**Recording:** heals.dev, "Watch it heal a real system", Poison message.
