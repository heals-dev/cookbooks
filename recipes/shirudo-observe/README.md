# Shirudo observes, heals responds

[Shirudo](https://github.com/shirudo-dev/shirudo) is a BPF-based security
platform for Linux. Its `kernel-obs` package observes, and never enforces:

- program executions;
- network peers, and connections to watched destinations;
- DNS answers;
- privilege transitions, such as setuid to root;
- opens of watched credential and persistence files.

On a lab VM, something connects to a watched destination, or makes a setuid
transition to root. kernel-obs records it, and Shirudo exports the
snapshot as OTLP. A collector on the VM turns it into an error log for the
VM's patient and forwards it to heals. heals opens an incident.

**This recipe is untested.** It is written from Shirudo's README and its
documentation at [docs.shirudo.dev](https://docs.shirudo.dev), and has not
been run. Shirudo can't run on a Mac, under kind or on Lima's stock
kernels, for the reasons below. Treat every step as a plan to check on a
real lab VM.

## What you need

A dedicated lab VM. Shirudo's
[system requirements](https://docs.shirudo.dev/operate/plan/system-requirements.html)
say:

- **Kernel:** a bpf-next kernel with Shirudo's kernel patches and the
  signed-loader ABI (the test kernel reports `7.4.0-rc1-bpf-next+`; "a
  release number does not identify such a kernel"). It needs BPF LSM, BTF,
  ML-DSA and dm-verity options, and module signing.
- **TPM 2.0** through `/dev/tpmrm0`, with a SHA-256 PCR bank. "There is no
  mode without a TPM." A software TPM (swtpm) does for a lab, as Shirudo's
  own test VM uses.
- **Boot:** a unified kernel image through `systemd-stub`, an initrd built
  by dracut with systemd 256 or newer, and the kernel command line
  `bpf.keyring_unsealed=1 dm_verity.keyring_unsealed=1`. Enforcement starts
  when `shirudo init` attaches its guards from the initrd.
- x86-64 or arm64. clang 23 for the operator packages, which conflict with
  the target packages, so the operator is another machine.
- Shirudo says it isn't production-ready yet.

Start from Shirudo's
[local VM quickstart](https://docs.shirudo.dev/start/quickstart.html). It
builds such a VM.

You also need a healer that the VM can reach, with HTTP ingest on TLS and a
token for the VM's patient, plus `curl` on the VM. Off loopback, heals'
ingest needs both TLS and a token. The playground's healer listens on
loopback only.

## Run it

On the lab VM, once Shirudo is initialized:

```sh
PACKAGE=oci://quay.io/namespace/kernel-obs:0.0.1 \
PACKAGE_FINGERPRINT=<the key fingerprint the publisher gave you> \
HEALS_PATIENT=edge-1 HEALS_INGEST_URL=https://healer.lab:7480 \
HEALS_INGEST_TOKEN_FILE=/root/heals-ingest.token HEALS_INGEST_CA=/etc/heals/ca.crt \
sudo -E recipes/shirudo-observe/install-vm.sh

recipes/shirudo-observe/break.sh            # SETUID=1 adds a setuid-to-root transition
```

Then, where heals' database is:

```sh
HEALS_PATIENT=edge-1 WINDOW=5 recipes/shirudo-observe/check.sh
```

## What happens

1. **Detector.** kernel-obs keeps per-interval tables in a BPF arena:
   - `watch`: attempts toward the addresses in its `watch.list`. The
     shipped list names cloud instance metadata addresses and public
     DNS-over-HTTPS resolvers.
   - `priv`: setuid to root, ptrace attach, module loads and more.

   The lists are compiled into the signed upatch, so nothing is configured
   on the target. Changing them means rebuilding the package, or
   `shirudo bpm config update`.
2. **Export.** Every 60 s, `shirudo-map-export.timer` exports each table
   as OTLP/HTTP JSON log records:
   - severity `INFO`;
   - event name `shirudo.bpf.map.snapshot`;
   - attributes `shirudo.upatch.name` and `shirudo.map.name`;
   - resource `service.name=shirudo` and `host.name`.

   Plain HTTP is allowed to localhost only. The endpoint is
   `map_export.otel_endpoint` in Shirudo's signed config image
   ([telemetry docs](https://docs.shirudo.dev/operate/run/telemetry.html)).
3. **Collector.** heals turns only ERROR log records into signals, and
   takes the patient from the resource attribute `heals.patient` (else
   `service.name`). So [otelcol.yaml](otelcol.yaml) runs the OpenTelemetry
   Collector contrib 0.145.0 on the VM, on `127.0.0.1:4318`. It keeps the
   non-empty `priv` and `watch` snapshots of kernel-obs, marks them ERROR,
   sets `exception.type` to `kernel_obs.<table>`, which becomes heals'
   subject, and sets `heals.patient`. It then exports OTLP/HTTP protobuf to
   heals' ingest with the bearer token.
4. **heals.** A `log` signal for the patient, with source `shirudo` and
   subject `kernel_obs.watch` or `kernel_obs.priv`. heals opens an incident.

Not seen yet: there is no recorded output, because this hasn't run.

Three things to check on a real VM:

- The filter treats any non-empty `priv` or `watch` snapshot as an alert.
  The docs don't show the decoded body's fields, so the filter can't yet
  pick only setuid records. Narrow it with an OTTL condition on the body
  once you've seen one (`shirudo upatch map kernel-obs priv --json`).
- Shirudo's TLS client offers only hybrid ML-KEM groups. Collector to
  heals is ordinary TLS 1.3, and heals also accepts P-384.
- Whether the snapshot interval (60 s) is soon enough for you.

## What heals does

Once it runs, heals opens the incident. No runbook matches the signal, so
heals proposes nothing.

The response design 23 describes is to treat this as security: approval,
evidence, then containment by isolating or stopping the patient's service.
That needs the security class, evidence capture and a host-side executor,
which heals doesn't have yet. Shirudo takes no policy at runtime (changes
ship as signed upatches), so heals uses it as a detector only and would
respond with its own remedies, through a probe on the VM.

## Files

- [otelcol.yaml](otelcol.yaml): the collector between Shirudo and heals.
- [install-vm.sh](install-vm.sh): on the VM, checks the package's key
  fingerprint and installs kernel-obs. It then installs the
  checksum-verified collector as a systemd unit and prints the Shirudo
  config line.
- [break.sh](break.sh): on the VM, the watched-destination connection, and
  optionally the setuid transition.
- [check.sh](check.sh): where heals' database is, asserts the patient's
  signal from `shirudo`. `HEALS_PG_CONTAINER` and `HEALS_DB` point it at a
  database other than the playground's.
