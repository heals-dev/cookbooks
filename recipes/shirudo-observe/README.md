# Shirudo observes, heals responds (needs: lab VM, security class)

**Detector:** [Shirudo](https://github.com/shirudo-dev/shirudo) `kernel-obs` (eBPF: process execution, network, DNS answers, privilege changes, watched file opens), exporting OTLP straight into heals' OTLP ingest.
**Where:** a dedicated lab VM. Shirudo needs its patched bpf-next kernel, a TPM 2.0 and its own boot path, and says it is not production-ready yet; it doesn't run under kind on a laptop.
**Break it:** an unexpected setuid or a connection to a watched destination from the patient's process.
**heals should:** treat it as security: approval, evidence, then contain (isolate or stop the patient's service).
**Note:** Shirudo takes no policy at runtime (changes ship as signed upatches), so heals uses it as a detector only and responds with its own remedies.
