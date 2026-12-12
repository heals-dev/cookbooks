#!/usr/bin/env bash
# Run as root ON THE LAB VM, after Shirudo is installed and initialized
# (shirudo init, from the initrd; see the README). Installs the kernel-obs
# package and an OpenTelemetry Collector that forwards its snapshots to
# heals. UNTESTED: written from Shirudo's documentation, not run.
#
#   PACKAGE=oci://quay.io/namespace/kernel-obs:0.0.1 \
#   PACKAGE_FINGERPRINT=<sha256 the publisher gave you> \
#   HEALS_PATIENT=edge-1 HEALS_INGEST_URL=https://healer.lab:7480 \
#   HEALS_INGEST_TOKEN_FILE=/root/heals-ingest.token HEALS_INGEST_CA=/etc/heals/ca.crt \
#   ./install-vm.sh
set -euo pipefail
die() { printf 'install-vm.sh: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }
for v in PACKAGE PACKAGE_FINGERPRINT HEALS_PATIENT HEALS_INGEST_URL HEALS_INGEST_TOKEN_FILE HEALS_INGEST_CA; do
  [ -n "${!v:-}" ] || die "set $v"
done
[ "$(id -u)" = 0 ] || die "run as root"
command -v shirudo >/dev/null || die "shirudo isn't installed (docs.shirudo.dev, Quickstart)"
[ -e /dev/tpmrm0 ] || die "no TPM 2.0 resource manager (/dev/tpmrm0): Shirudo has no mode without one"
shirudo status >/dev/null || die "shirudo status failed: is it initialized?"

say "kernel-obs: check the package's signing key before anything else"
fp="$(shirudo bpm key fingerprint "$PACKAGE")"
grep -qi "$PACKAGE_FINGERPRINT" <<<"$fp" || die "fingerprint mismatch: $fp"
shirudo bpm install "$PACKAGE"
grep -q kernel-obs <<<"$(shirudo upatch list)" || die "kernel-obs isn't listed by shirudo upatch list"

say "OpenTelemetry Collector contrib 0.145.0 (checksum-verified)"
arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
case "$arch" in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; esac
base=https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v0.145.0
tar="otelcol-contrib_0.145.0_linux_${arch}.tar.gz"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$tar" "$base/$tar"
curl -fsSL -o "$tmp/sums" "$base/opentelemetry-collector-releases_otelcol-contrib_checksums.txt"
(cd "$tmp" && grep " $tar\$" sums | sha256sum -c -) || die "checksum mismatch for $tar"
tar -xzf "$tmp/$tar" -C "$tmp" otelcol-contrib
install -m 0755 "$tmp/otelcol-contrib" /usr/local/bin/otelcol-contrib
install -d -m 0750 /etc/heals-otelcol
install -m 0640 "$(dirname "$0")/otelcol.yaml" /etc/heals-otelcol/config.yaml
umask 077
cat >/etc/heals-otelcol/env <<ENV
HEALS_PATIENT=$HEALS_PATIENT
HEALS_INGEST_URL=$HEALS_INGEST_URL
HEALS_INGEST_TOKEN=$(cat "$HEALS_INGEST_TOKEN_FILE")
HEALS_INGEST_CA=$HEALS_INGEST_CA
ENV
cat >/etc/systemd/system/heals-otelcol.service <<'UNIT'
[Unit]
Description=OpenTelemetry Collector: Shirudo kernel-obs to heals
After=network-online.target

[Service]
EnvironmentFile=/etc/heals-otelcol/env
ExecStart=/usr/local/bin/otelcol-contrib --config=/etc/heals-otelcol/config.yaml
DynamicUser=yes
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now heals-otelcol.service

say "now point Shirudo's map export at the collector"
cat <<'NOTE'
    In the signed config image's etc/shirudo/shirudo.conf (the target ignores
    /etc/shirudo/shirudo.conf while a config image is active):

        map_export.otel_endpoint = http://127.0.0.1:4318

    Plain HTTP is allowed to localhost without map_export.otel_insecure. Build
    and roll out the config image as Shirudo's telemetry docs describe, then:
        systemctl list-timers 'shirudo-*'     # shirudo-map-export.timer runs every 60 s
NOTE
