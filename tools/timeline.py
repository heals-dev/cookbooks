#!/usr/bin/env python3
"""timeline.py OUT.json COMMAND: records what happens in the playground
while COMMAND (a recipe) runs, as a timeline a web page can play back:

  pods       every shop pod's state (phase, ready, restarts, reason)
  endpoints  which pods each shop Service sends traffic to
  netpol     the NetworkPolicies in the shop's namespaces
  event      Kubernetes events in the shop's namespaces
  log        the watched app's own log lines (and DEMO_LOGS sources)
  incident   heals' incidents, as they open and close
  heals      heals' intent log entries (proposed, approved, applied, kept...)
  rate       the shop's end-to-end success rate (the load generator)
  term       the recipe's own output, line by line

Every entry is real: read from the cluster and the healer's database during
the run, stamped with milliseconds since the start. Nothing is simulated.

  tools/timeline.py recipes/bad-deploy/timeline.json recipes/bad-deploy/run.sh
  DEMO_NS=shop-payments DEMO_APP=payments \\
    DEMO_LOGS=falco:falco:app.kubernetes.io/name=falco tools/timeline.py ...

DEMO_LOGS: extra log sources, comma-separated name:namespace:selector.
DEMO_TEE: read the recipe's output from this file instead (when COMMAND is
tools/record-panes.sh with the same DEMO_TEE: one run, both recordings).
The same refusals as tools/record.sh apply: no user name, home path, token
or key may end up in the file. Run it with python3 -I.
"""
import json
import os
import re
import subprocess
import sys
import threading
import time

TOP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NS_PREFIX = "shop-"
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: timeline.py OUT.json COMMAND")
    out, command = sys.argv[1], sys.argv[2]
    rec = Recorder(
        ns=os.environ.get("DEMO_NS", "shop-checkout"),
        app=os.environ.get("DEMO_APP", "checkout"),
        extra_logs=[s.split(":", 2) for s in os.environ.get("DEMO_LOGS", "").split(",") if s.count(":") == 2],
    )
    rec.start()
    code = rec.run(command)
    time.sleep(float(os.environ.get("DEMO_TAIL_S", "5")))
    rec.stop()
    doc = rec.document(command, code)
    text = scrub(json.dumps(doc, separators=(",", ":")))
    with open(out, "w") as f:
        f.write(text)
    print(f"{out}: {len(doc['events'])} entries over {doc['duration_ms'] / 1000:.1f} s; recipe exit {code}")
    sys.exit(code)


class Recorder:
    def __init__(self, ns, app, extra_logs):
        self.ns, self.app, self.extra_logs = ns, app, extra_logs
        self.t0 = time.monotonic()
        self.events = []
        self.lock = threading.Lock()
        self.done = threading.Event()
        self.threads = []
        self.pg, self.db = pg_target()

    def t(self):
        return int((time.monotonic() - self.t0) * 1000)

    def emit(self, src, **data):
        with self.lock:
            self.events.append({"t": self.t(), "src": src, **data})

    # --- collectors ----------------------------------------------------------

    def start(self):
        self.since_us = self.db_now()
        self.last_seq = int(self.sql("select coalesce(max(seq), 0) from intent_log") or "0")
        for fn, every in [
            # Gentle on the API server: a recording runs next to the demo,
            # and through Lima's port forward on a Mac.
            (self.pods, 1.0),
            (self.endpoints, 1.0),
            (self.netpols, 2.0),
            (self.heals, 0.5),
            (self.rate, 2.0),
            (self.logs, 2.0),
        ]:
            th = threading.Thread(target=self.loop, args=(fn, every), daemon=True)
            th.start()
            self.threads.append(th)
        th = threading.Thread(target=self.k8s_events, daemon=True)
        th.start()
        self.threads.append(th)

    def loop(self, fn, every):
        state = {}
        while not self.done.is_set():
            try:
                fn(state)
            except Exception as e:  # a collector keeps going through a hiccup
                state.setdefault("errors", 0)
                state["errors"] += 1
                if state["errors"] <= 3:
                    print(f"timeline: {fn.__name__}: {e}", file=sys.stderr)
            self.done.wait(every)

    def pods(self, state):
        items = kubectl_json("get", "pods", "-A")["items"]
        snap = []
        for p in items:
            ns = p["metadata"]["namespace"]
            if not ns.startswith(NS_PREFIX):
                continue
            cs = (p.get("status") or {}).get("containerStatuses") or []
            reason = ""
            for c in cs:
                st = c.get("state") or {}
                for k in ("waiting", "terminated"):
                    if k in st and st[k].get("reason"):
                        reason = st[k]["reason"]
            labels = p["metadata"].get("labels") or {}
            snap.append({
                "ns": ns,
                "name": p["metadata"]["name"],
                "app": labels.get("app", ""),
                "rev": labels.get("pod-template-hash", ""),
                "phase": (p.get("status") or {}).get("phase", ""),
                "ready": bool(cs) and all(c.get("ready") for c in cs),
                "restarts": sum(c.get("restartCount", 0) for c in cs),
                "reason": reason,
                "deleting": bool(p["metadata"].get("deletionTimestamp")),
                "labels": {k: v for k, v in labels.items() if k.startswith("heals.dev/")},
            })
        snap.sort(key=lambda x: (x["ns"], x["name"]))
        if snap != state.get("last"):
            state["last"] = snap
            self.emit("pods", pods=snap)

    def endpoints(self, state):
        items = kubectl_json("get", "endpointslices", "-A")["items"]
        svc = {}
        for s in items:
            ns = s["metadata"]["namespace"]
            if not ns.startswith(NS_PREFIX):
                continue
            name = (s["metadata"].get("labels") or {}).get("kubernetes.io/service-name", "")
            pods = svc.setdefault(f"{ns}/{name}", [])
            for e in s.get("endpoints") or []:
                ref = e.get("targetRef") or {}
                if ref.get("kind") == "Pod" and (e.get("conditions") or {}).get("ready", True):
                    pods.append(ref.get("name"))
        snap = {k: sorted(v) for k, v in sorted(svc.items())}
        if snap != state.get("last"):
            state["last"] = snap
            self.emit("endpoints", services=snap)

    def netpols(self, state):
        items = kubectl_json("get", "networkpolicies", "-A")["items"]
        snap = sorted(
            f"{p['metadata']['namespace']}/{p['metadata']['name']}"
            for p in items
            if p["metadata"]["namespace"].startswith(NS_PREFIX)
        )
        if snap != state.get("last"):
            state["last"] = snap
            self.emit("netpol", policies=snap)

    def k8s_events(self):
        proc = subprocess.Popen(
            ["kubectl", "get", "events", "-A", "--watch-only", "-o", "json"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        self.procs = [proc]
        dec = json.JSONDecoder()
        buf = ""
        for chunk in iter(lambda: proc.stdout.readline(), ""):
            if self.done.is_set():
                break
            buf += chunk
            while buf.strip():
                try:
                    obj, i = dec.raw_decode(buf.lstrip())
                except ValueError:
                    break
                buf = buf.lstrip()[i:]
                ns = obj.get("metadata", {}).get("namespace", "")
                if ns.startswith(NS_PREFIX):
                    inv = obj.get("involvedObject") or {}
                    self.emit("event", ns=ns, kind=inv.get("kind", ""), name=inv.get("name", ""),
                              type=obj.get("type", ""), reason=obj.get("reason", ""),
                              message=(obj.get("message") or "")[:200])

    def logs(self, state):
        sources = [("app", self.ns, f"app={self.app}")] + [tuple(x) for x in self.extra_logs]
        seen = state.setdefault("seen", set())
        for name, ns, sel in sources:
            r = subprocess.run(
                ["kubectl", "-n", ns, "logs", "-l", sel, "--prefix", "--timestamps", "--since=5s",
                 "--max-log-requests=20", "--all-containers"],
                capture_output=True, text=True, timeout=10,
            )
            for line in r.stdout.splitlines():
                if line in seen:
                    continue
                seen.add(line)
                m = re.match(r"\[pod/([^/\]]+)[^\]]*\] (\S+) (.*)", line)
                if m:
                    self.emit("log", source=name, pod=m.group(1), text=ANSI.sub("", m.group(3))[:200])
        if len(seen) > 20000:
            seen.clear()

    def heals(self, state):
        seen = state.setdefault("incidents", {})
        rows = self.sql(
            "select id, kind, source, coalesce(subject, ''), severity, status, signal_count, coalesce(opener, '') "
            "from incidents where floor(extract(epoch from first_seen_at) * 1000000) > :'since'::bigint "
            "order by first_seen_at",
            since=self.since_us,
        )
        for row in rows.splitlines():
            f = row.split("|")
            if len(f) < 8:
                continue
            key = f[0]
            view = {"id": f[0][:8], "kind": f[1], "source": f[2], "subject": f[3], "severity": f[4],
                    "status": f[5], "signals": int(f[6] or 0), "opener": f[7]}
            if seen.get(key) != view:
                seen[key] = view
                self.emit("incident", **view)
        rows = self.sql(
            "select l.seq, l.event, coalesce(t.patient, l.data->>'patient', ''), coalesce(t.runbook, ''), "
            "coalesce(l.data->>'remedy', ''), coalesce(t.state, ''), "
            "floor(extract(epoch from l.at) * 1000)::bigint "
            "from intent_log l left join treatments t on t.id = l.treatment_id "
            "where l.seq > :'last'::bigint order by l.seq limit 200",
            last=self.last_seq,
        )
        for row in rows.splitlines():
            f = row.split("|")
            if len(f) < 7:
                continue
            self.last_seq = int(f[0])
            self.emit("heals", seq=int(f[0]), event=f[1], patient=f[2], runbook=f[3], remedy=f[4], state=f[5])

    def rate(self, state):
        r = subprocess.run(
            ["kubectl", "get", "--raw", "/api/v1/namespaces/shop-loadgen/services/loadgen:http/proxy/stats"],
            capture_output=True, text=True, timeout=5,
        )
        if r.returncode == 0:
            w = (json.loads(r.stdout).get("window") or {})
            v = w.get("success_rate")
            if v is not None and v != state.get("last"):
                state["last"] = v
                self.emit("rate", success_rate=v)

    # --- the recipe ----------------------------------------------------------

    def tail(self, path):
        """The recipe's output from a file another program writes (DEMO_TEE)."""
        while not os.path.exists(path) and not self.done.is_set():
            time.sleep(0.2)
        with open(path, errors="replace") as f:
            while not self.done.is_set():
                line = f.readline()
                if line:
                    self.emit("term", text=ANSI.sub("", line.rstrip("\n"))[:300])
                else:
                    time.sleep(0.2)

    def run(self, command):
        tee = os.environ.get("DEMO_TEE")
        if tee:
            threading.Thread(target=self.tail, args=(tee,), daemon=True).start()
        proc = subprocess.Popen(["bash", "-c", command], cwd=TOP, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)
        for line in proc.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
            if not tee:
                self.emit("term", text=ANSI.sub("", line.rstrip("\n"))[:300])
        return proc.wait()

    def stop(self):
        self.done.set()
        for p in getattr(self, "procs", []):
            p.terminate()

    def document(self, command, code):
        with self.lock:
            events = sorted(self.events, key=lambda e: e["t"])
        return {
            "format": "heals-timeline-v1",
            "recipe": command,
            "cluster": os.environ.get("CLUSTER", "kind"),
            "recorded": time.strftime("%Y-%m-%d", time.gmtime()),
            "watch": {"ns": self.ns, "app": self.app},
            "exit": code,
            "duration_ms": events[-1]["t"] if events else 0,
            "events": events,
        }

    # --- the healer's database ------------------------------------------------

    def sql(self, query, **params):
        args = ["docker", "exec", "-i", self.pg, "psql", "-U", "heals", "-d", self.db, "-X", "-q", "-At",
                "-F", "|", "-v", "ON_ERROR_STOP=1"]
        for k, v in params.items():
            args += ["-v", f"{k}={v}"]
        r = subprocess.run(args, input=query, capture_output=True, text=True, timeout=10)
        if r.returncode != 0:
            raise RuntimeError(r.stderr.strip()[:200])
        return r.stdout.strip()

    def db_now(self):
        return self.sql("select floor(extract(epoch from now() at time zone 'utc')*1000000)::bigint")


def pg_target():
    """The Postgres container and database the recipes use (lib/common.sh)."""
    state = os.environ.get("HEALS_PLAYGROUND_STATE", os.path.expanduser("~/.cache/heals-playground"))
    try:
        mode = open(os.path.join(state, "mode")).read().strip()
    except OSError:
        mode = ""
    if mode == "source":
        return os.environ.get("HEALS_PG_CONTAINER", "heals-dev-postgres-1"), os.environ.get("HEALS_DB", "heals_playground")
    return os.environ.get("HEALS_PG_CONTAINER", "heals-playground-db-1"), os.environ.get("HEALS_DB", "heals")


def kubectl_json(*args):
    r = subprocess.run(["kubectl", *args, "-o", "json"], capture_output=True, text=True, timeout=10)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip()[:200])
    return json.loads(r.stdout)


def scrub(text):
    """Home path and user name out; refuse if a playground secret is in it."""
    home = os.path.expanduser("~")
    text = text.replace(home, "~")
    user = os.environ.get("USER") or os.path.basename(home)
    state = os.environ.get("HEALS_PLAYGROUND_STATE", os.path.join(home, ".cache/heals-playground"))
    bad = []
    for root, _dirs, files in os.walk(state):
        for f in files:
            if f.endswith(".token") or f == "password" or f.endswith(".key") or f.endswith(".key.json"):
                try:
                    v = open(os.path.join(root, f)).read().strip()
                except OSError:
                    continue
                if v and v in text:
                    bad.append(f)
    if "/Users/" in text:
        bad.append("/Users")
    if user and re.search(rf"\b{re.escape(user)}\b", text, re.IGNORECASE):
        bad.append("user-name")
    if re.search(r"PRIVATE KEY|BEGIN PUBLIC KEY|Bearer [A-Za-z0-9]", text):
        bad.append("key-or-bearer")
    if bad:
        sys.exit(f"timeline: the recording holds: {', '.join(sorted(set(bad)))}; not written")
    return text


if __name__ == "__main__":
    main()
