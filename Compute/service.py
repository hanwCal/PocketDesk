"""A controller can route work. A worker only executes its own local requests."""
import concurrent.futures
import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
import socket
import sqlite3
import subprocess
import threading
import uuid

from transport import ROOT, SOCKET, Relay, encode, recv, send

OPS = {"overview", "detail", "dispatch", "message", "cancel", "patch", "pr"}


def usage():
    out = subprocess.check_output(["/usr/bin/vm_stat"], timeout=3, text=True)
    pages = int(re.search(r"page size of (\d+)", out)[1])
    fields = {k: int(v) for k, v in re.findall(r"(?m)^([^:\n]+):\s+(\d+)", out)}
    total = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"], timeout=3))
    # Exclude file cache, which is reclaimable. Match the main Activity Monitor categories.
    used = sum(fields[k] for k in ["Anonymous pages", "Pages wired down", "Pages occupied by compressor"]) * pages
    cores = os.cpu_count() or 1
    ps = subprocess.check_output(["/bin/ps", "-A", "-o", "%cpu="], timeout=4, text=True,
                                 env={"LC_ALL": "C"})
    cpu = min(100., sum(map(float, ps.split())) / cores)
    return dict(cpu=round(cpu, 1), memory=round(min(100., used * 100 / total), 1),
                cores=cores, gb=round(total / 2**30), disk_gb=round(shutil.disk_usage(ROOT).free / 2**30, 2))


def validate(req, mobile=False):
    op = req.get("op")
    if not all(isinstance(v, str) for v in req.values()):
        raise ValueError("Expected text fields")
    if op not in OPS or (mobile and op in ("pr", "patch")):
        raise ValueError("Unknown or unauthorized operation")
    allowed = {"op"}
    if op == "dispatch":
        allowed.update(("role", "agent", "task", "request_id", "project"))
        if not mobile:
            allowed.add("base")
        if req.get("role") not in ("worker", "lead") or req.get("agent") not in ("claude", "codex"):
            raise ValueError("Choose an agent and a role")
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", req.get("project", "")):
            raise ValueError("Unknown project")
        if "base" in req and not re.fullmatch("[0-9a-f]{40}", req["base"]):
            raise ValueError("Pass the exact 40-character commit SHA")
    elif op != "overview":
        allowed.add("id")
        if not re.fullmatch("[a-zA-Z0-9_-]{1,64}", req.get("id", "")):
            raise ValueError("Invalid job ID")
    if op == "message":
        allowed.update(("message", "request_id"))
    if op in ("dispatch", "message"):
        task = req.get("task" if op == "dispatch" else "message", "")
        if not task.strip() or "\x00" in task or len(task.encode()) > (8000 if op == "message" else 8192 if mobile else 32000):
            raise ValueError("Provide a nonempty UTF-8 instruction within the size limit")
        if op == "message":
            req.setdefault("request_id", str(uuid.uuid4()))
        uuid.UUID(req["request_id"])
    if set(req) - allowed:
        raise ValueError("Unknown request field")


def select(machines, req):
    eligible = [m for m in machines if m["online"] and req["project"] in m["projects"]
                and req["agent"] in m["agents"] and not m.get("paused")]
    if not eligible:
        raise ValueError("No online worker with this project, agent and available resources. Check machines.")
    def score(m):
        return ((m["running"] + m.get("queued", 0)) / m["slots"] +
                m["memory"] / 100 + m["cpu"] / 100 - min(128, m.get("gb", 0)) / 512)
    return min(eligible, key=score)["name"]


class Service:
    def __init__(self, config, worker):
        self.cfg, self.worker, self.name = config, worker, config["name"]
        self.relay = Relay(config) if "host" in config else None
        self.metrics = usage()
        self.worker.can_start = lambda: not self.paused()
        self.stop = threading.Event()
        self.routes = ROOT / "routes.sqlite"
        with sqlite3.connect(self.routes) as db:
            db.execute("CREATE TABLE IF NOT EXISTS routes(id TEXT PRIMARY KEY,target TEXT,digest TEXT)")

    def paused(self):
        return (self.metrics["memory"] >= self.cfg["memory_limit"] or
                self.metrics["cpu"] >= self.cfg["cpu_limit"] or self.metrics["disk_gb"] < 2)

    def sample(self):
        while not self.stop.wait(7):
            try:
                self.metrics = usage()
            except Exception as e:
                print("Unable to update metrics", type(e).__name__, flush=True)

    def execute(self, req):
        validate(req)
        result = self.worker.handle(req)
        if "error" in result:
            raise ValueError(result["error"])
        if req["op"] == "overview":
            result["machine"] = dict(self.metrics, name=self.name, online=True,
                                     running=result["running"], slots=self.cfg["slots"],
                                     paused=self.paused(), agents=list(self.cfg["agents"]),
                                     projects=list(self.cfg["projects"]),
                                     queued=sum(j["status"] == "queued" for j in result["jobs"]))
        return result

    def target(self, name, req):
        if name == self.name:
            result = self.execute(req)
        elif self.relay and name in self.cfg["peers"]:
            result = self.relay.call(name, req)
        else:
            raise ValueError("Unknown machine")
        for job in result.get("jobs", []) + ([result["job"]] if "job" in result else []):
            job["machine"] = name
        return result

    def overview(self):
        def get(name):
            try:
                data = self.target(name, {"op": "overview"})
                return dict(data["machine"], name=name), data["jobs"]
            except Exception as e:
                return {"name": name, "online": False, "error": str(e)[:200]}, []
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(get, [self.name] + list(self.cfg["peers"])))
        jobs = sorted((j for _, batch in results for j in batch), key=lambda j: -j["updated"])
        return {"machines": [m for m, _ in results], "jobs": jobs}

    def dispatch(self, target, req):
        # Persist the routing decision BEFORE sending. A lost response must never
        # cause an automatic retry to run a second copy on another machine.
        digest = hashlib.sha256(json.dumps([target, req], sort_keys=True).encode()).hexdigest()
        with sqlite3.connect(self.routes) as db:
            row = db.execute("SELECT target,digest FROM routes WHERE id=?", (req["request_id"],)).fetchone()
            if not row:
                if target == "auto":
                    target = select(self.overview()["machines"], req)
                if target != self.name and target not in self.cfg["peers"]:
                    raise ValueError("Unknown machine")
                db.execute("INSERT OR IGNORE INTO routes VALUES(?,?,?)", (req["request_id"], target, digest))
                row = db.execute("SELECT target,digest FROM routes WHERE id=?", (req["request_id"],)).fetchone()
            if row[1] != digest:
                raise ValueError("Request ID already assigned to another job")
        return self.target(row[0], req)

    def route(self, req):
        mobile = req.pop("_mobile", False)
        if req.get("op") == "verify" and self.relay and not mobile:
            self.relay.refresh()
            return self.relay.call(self.name, {"op": "overview"})
        target = req.pop("machine", self.name)
        validate(req, mobile)
        if req["op"] == "overview":
            return self.overview()
        if req["op"] == "dispatch":
            return self.dispatch(target, req)
        return self.target(target, req)

    def respond(self, conn, peer=None):
        try:
            req = recv(conn, 256 * 1024)
            result = self.execute(req) if peer else self.route(req)
        except Exception as e:
            result = {"error": (str(e) or type(e).__name__)[:512]}
        send(conn, result)

    def run(self):
        def finish(*_):
            self.stop.set()
        signal.signal(signal.SIGTERM, finish)
        signal.signal(signal.SIGINT, finish)
        threading.Thread(target=self.sample, daemon=True).start()
        with socket.socket(socket.AF_UNIX) as server:
            SOCKET.unlink(missing_ok=True)
            server.bind(str(SOCKET))
            os.chmod(SOCKET, 0o600)
            server.listen(12)
            server.settimeout(.5)
            self.worker.start()
            if self.relay:
                self.relay.start(self.respond)
            def handle(conn):
                with conn:
                    conn.settimeout(8)
                    try:
                        self.respond(conn)
                    except OSError:
                        pass
            try:
                with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
                    while not self.stop.is_set():
                        try:
                            conn, _ = server.accept()
                            pool.submit(handle, conn)
                        except socket.timeout:
                            pass
            finally:
                self.stop.set()
                if self.relay:
                    self.relay.stop()
                self.worker.stop()
                SOCKET.unlink(missing_ok=True)


def serve(config):
    from worker import Worker
    with (ROOT / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        Service(config, Worker(ROOT, config)).run()
