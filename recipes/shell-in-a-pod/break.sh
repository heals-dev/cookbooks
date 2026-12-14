#!/usr/bin/env bash
# An interactive shell in the payments pod (kubectl exec -it), which runs a
# harmless command and leaves.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
source "$here/../../lib/common.sh"
need kubectl script
mark_break shell-in-a-pod
# By the Service's label: a pod heals quarantined has lost it.
pod="$(kubectl -n shop-payments get pods -l app=payments -o jsonpath='{.items[0].metadata.name}')"
say "kubectl exec -it into shop-payments/$pod: sh -c 'id; uname -a'"
# script(1) gives kubectl a terminal, so the shell has one too (-t), as a
# person's would; Falco's rule asks for that.
script -q /dev/null kubectl -n shop-payments exec -it "$pod" -- sh -c 'id; uname -a' </dev/null | tr -d '\r\004' | sed 's/\^D//g'
