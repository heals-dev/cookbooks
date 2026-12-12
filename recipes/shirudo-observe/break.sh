#!/usr/bin/env bash
# Run ON THE LAB VM. Makes kernel-obs record a watched destination: a
# connection attempt to the cloud instance metadata address, which
# kernel-obs's shipped watch.list names. Optionally (SETUID=1), a setuid
# transition to root as well: an unprivileged user running sudo, which the
# priv table records. UNTESTED.
set -euo pipefail
echo "==> connect attempt to 169.254.169.254:80 (a watched destination)"
curl -s -m 3 -o /dev/null http://169.254.169.254/ || echo "    no answer (the attempt is still recorded)"
if [ "${SETUID:-0}" = 1 ]; then
  echo "==> setuid to root: sudo -u nobody sudo -n true"
  sudo -u nobody sudo -n true 2>/dev/null || echo "    refused (the setuid exec is still recorded)"
fi
echo "    Shirudo exports the snapshot within about 60 s (shirudo-map-export.timer)"
