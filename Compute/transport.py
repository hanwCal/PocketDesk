"""Every relayed request is one mutually authenticated TLS connection over SSH stdio."""
import contextlib
import hashlib
import json
import os
import re
import select
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
from pathlib import Path

ROOT = Path(os.environ.get("POCKETDESK_HOME", "~/Library/Application Support/PocketDesk/Compute")).expanduser().absolute()
NAME = re.compile(r"[a-z][a-z0-9_-]{0,31}")
KEYS = ROOT / "keys"
SOCKET = ROOT / "control.sock"


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()


def write_file(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(data if isinstance(data, bytes) else data.encode())
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)


def load():
    if not (ROOT / "config.json").exists():
        raise ValueError("Run pocketdesk init first.")
    return json.loads((ROOT / "config.json").read_text())


def save(cfg):
    write_file(ROOT / "config.json", json.dumps(cfg, indent=2) + "\n")


def _read(sock, n):
    buffer = bytearray()
    while len(buffer) < n:
        chunk = sock.recv(min(n - len(buffer), 65536))
        if not chunk:
            raise ConnectionError("Connection closed. Check job status before retrying.")
        buffer.extend(chunk)
    return bytes(buffer)


def recv(sock, limit=128 * 1024):
    size, = struct.unpack("!I", _read(sock, 4))
    if not 0 < size <= limit:
        raise ValueError("Unexpected message length")
    obj = json.loads(_read(sock, size))
    if not isinstance(obj, dict):
        raise ValueError("Object expected")
    return obj


def send(sock, obj):
    data = encode(obj)
    sock.sendall(struct.pack("!I", len(data)) + data)


def rpc(sock, req):
    send(sock, req)
    reply = recv(sock, 12 * 1024**2)
    if reply.get("error"):
        raise ValueError(str(reply["error"]))
    return reply


def local(req):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(90 if req["op"] in ("pr", "dispatch") else 18)
        try:
            sock.connect(str(SOCKET))
        except OSError as exc:
            raise ValueError("Worker unavailable. Run pocketdesk start and inspect the service log.") from exc
        return rpc(sock, req)


def fingerprint(pem):
    return hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()


def ssh(cfg, *command):
    return ["/usr/bin/ssh", "-F", "/dev/null", "-T", "-oBatchMode=yes", "-oIdentitiesOnly=yes",
            "-oStrictHostKeyChecking=yes", "-oUserKnownHostsFile=" + json.dumps(str(KEYS / "known_hosts")),
            "-oGlobalKnownHostsFile=/dev/null", "-oConnectionAttempts=1", "-oConnectTimeout=5",
            "-oServerAliveInterval=15", "-oServerAliveCountMax=2", "-oControlPath=none",
            "-oForwardAgent=no", "-i", str(KEYS / "relay"), "pdcompute@" + cfg["host"], *command]


class Relay:
    def __init__(self, cfg):
        self.cfg = cfg
        self.name = cfg["name"]
        self.trusted = {self.name: (KEYS / "node.crt").read_text()}
        self.lock = threading.Lock()
        self.shutdown = threading.Event()
        self.pending = set()
        for alias in cfg["peers"]:
            pin = KEYS / (alias + ".peer")
            if pin.is_file():
                self.trusted[alias] = pin.read_text()

    def refresh(self):
        # Only an authorized relay administrator can enroll a new identity.
        # Pin once. A changed key requires local operator intervention.
        raw = subprocess.check_output(ssh(self.cfg, "roster"), timeout=10)
        roster = json.loads(raw)
        selfpem = self.trusted[self.name]
        if roster.get(self.name, "").strip() != selfpem.strip():
            raise ValueError("This worker identity is missing from the relay.")
        current = {self.name: selfpem}
        for alias, expected in self.cfg["peers"].items():
            if alias not in roster:
                continue
            pem = roster[alias]
            pin = KEYS / (alias + ".peer")
            if expected and fingerprint(pem) != expected:
                print("Unexpected fingerprint for", alias, flush=True)
                continue
            if not pin.exists():
                write_file(pin, pem)
            if pin.read_text().strip() == pem.strip():
                current[alias] = pem
            else:
                print("Pinned peer changed:", alias, flush=True)
        with self.lock:
            self.trusted = current

    def context(self, server, target=None):
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER if server else ssl.PROTOCOL_TLS_CLIENT)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        ctx.load_cert_chain(KEYS / "node.crt", KEYS / "node.key")
        ctx.verify_mode = ssl.CERT_REQUIRED
        with self.lock:
            certs = self.trusted.copy()
        if not server:
            if target not in certs:
                raise ValueError("Waiting for authorized peer enrollment")
            certs = {target: certs[target]}
        ctx.load_verify_locations(cadata="\n".join(certs.values()))
        return ctx, {fingerprint(cert): alias for alias, cert in certs.items()}

    @contextlib.contextmanager
    def pipe(self, *command):
        front, back = socket.socketpair()
        with front:
            with back:
                child = subprocess.Popen(ssh(self.cfg, *command), stdin=back, stdout=back)
            try:
                with self.lock:
                    self.pending.add(child)
                front.settimeout(None if command[0] in ("accept", "display") else 7)
                if self.shutdown.is_set() or front.recv(1) != b"+":
                    raise ConnectionError("Worker offline or relay unavailable")
                front.settimeout(8)
                yield front
            finally:
                with self.lock:
                    self.pending.discard(child)
                # Allow SSH to flush replies before reaping it.
                try:
                    child.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    child.terminate()
                    child.wait(timeout=3)

    def call(self, name, req):
        ctx, pins = self.context(False, name)
        with self.pipe("connect", name) as conn:
            with ctx.wrap_socket(conn, server_hostname=name + ".pocketdesk.invalid") as stream:
                if pins.get(hashlib.sha256(stream.getpeercert(True)).hexdigest()) != name:
                    raise ValueError("Untrusted worker")
                stream.settimeout(55 if req["op"] == "pr" else 11)
                return rpc(stream, req)

    def accept(self, respond):
        while not self.shutdown.is_set():
            try:
                with self.pipe("accept") as conn:
                    ctx, pins = self.context(True)
                    with ctx.wrap_socket(conn, server_side=True) as stream:
                        peer = pins.get(hashlib.sha256(stream.getpeercert(True)).hexdigest())
                        if peer is None:
                            raise ValueError("Untrusted controller")
                        respond(stream, peer)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                if not self.shutdown.is_set():
                    print("Relay:", str(exc)[:200], flush=True)
                    self.shutdown.wait(3)

    def display(self):
        # Optional alternate to bin/tunnel. Only ever bridge the local Wire listener.
        while not self.shutdown.is_set():
            try:
                with self.pipe("display") as tunnel:
                    with socket.create_connection(("127.0.0.1", 8894), timeout=4) as host:
                        for sock in (host, tunnel):
                            sock.settimeout(20)
                        streams = {host: tunnel, tunnel: host}
                        while not self.shutdown.is_set():
                            ready, _, _ = select.select(list(streams), [], [], 3)
                            for src in ready:
                                data = src.recv(65536)
                                if not data:
                                    raise EOFError
                                streams[src].sendall(data)
            except EOFError:
                continue
            except (OSError, ValueError, subprocess.SubprocessError):
                self.shutdown.wait(3)

    def start(self, respond):
        def roster():
            while not self.shutdown.is_set():
                try:
                    self.refresh()
                except (OSError, ValueError, subprocess.SubprocessError) as exc:
                    print("Roster:", str(exc)[:200], flush=True)
                self.shutdown.wait(45)
        if self.cfg.get("mobile_port"):
            for _ in range(4):
                threading.Thread(target=self.display, daemon=True).start()
        threading.Thread(target=roster, daemon=True).start()
        for _ in range(3):
            threading.Thread(target=self.accept, args=(respond,), daemon=True).start()

    def stop(self):
        self.shutdown.set()
        with self.lock:
            for child in self.pending:
                child.terminate()
