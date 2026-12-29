"""Temporary files and loopback only. No VM, login, root, or SSH required."""
import concurrent.futures
import json
import os
from pathlib import Path
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest

from . import provision
from .install import authorized, enroll


class BrokerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.channels = self.root / "channels"
        self.channels.mkdir()
        shutil.copy(Path(__file__).with_name("broker.py"), self.root)
        self.nodes = {}
        for who in ("alpha", "beta"):
            enroll(self.nodes, who, "ssh-" + who, "cert-" + who, False)
        self.save()

    def save(self):
        path = self.root / "registry.json"
        path.with_suffix(".tmp").write_text(json.dumps(self.nodes))
        path.with_suffix(".tmp").replace(path)

    def pipe(self, who, operation):
        local, remote = socket.socketpair()
        local.settimeout(5)
        with remote:
            proc = subprocess.Popen([sys.executable, "-I", str(self.root / "broker.py"),
                                     who, self.nodes[who]["generation"]],
                                    env=dict(os.environ, SSH_ORIGINAL_COMMAND=operation),
                                    stdin=remote, stdout=remote)
        def stop():
            local.close()
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=5)
        self.addCleanup(stop)
        return local, proc

    def wait_count(self, count):
        for _ in range(150):
            if len(list(self.channels.iterdir())) == count:
                return
            time.sleep(.02)
        self.fail("Unexpected number of sockets")

    def test_enrollment(self):
        keys = authorized(self.nodes)
        self.assertIn("restrict,command=", keys)
        enroll(self.nodes, "alpha", "ssh-alpha", "cert-alpha", False)
        self.assertEqual(authorized(self.nodes), keys)
        for args in (("alpha", "new", "cert-alpha", False),
                     ("alpha", "new", "", True),
                     ("new", "ssh-alpha", "new", False),
                     ("new", "new", "cert-alpha", False)):
            with self.assertRaises(SystemExit):
                enroll(self.nodes, *args)
        script = provision("alpha", "ssh-alpha", "dummy\nPD_RELAY_INSTALL\n\n")
        self.assertEqual(1, script.count("\nPD_RELAY_INSTALL\n"))
        subprocess.run(["bash", "-n"], input=script.encode(), check=True)

    def test_roster_and_validation(self):
        client, proc = self.pipe("beta", "roster")
        self.assertEqual(json.loads(client.recv(4096)), {"alpha":"cert-alpha", "beta":"cert-beta"})
        self.assertEqual(proc.wait(timeout=3), 0)
        for op in ("", "sh", "connect unknown", "connect ../alpha", "connect alpha", "roster\n",
                   "display", "display 18895"):
            _, process = self.pipe("alpha", op)
            self.assertNotEqual(process.wait(timeout=3), 0)

    def test_mobile_enrollment(self):
        original = authorized(self.nodes)
        for port in (18894, 18995, "18895", 18895.0, True):
            with self.assertRaises(SystemExit):
                enroll(self.nodes, "alpha", "ssh-alpha", "cert-alpha", False, port)
        enroll(self.nodes, "alpha", "ssh-alpha", "cert-alpha", False, 18895)
        enroll(self.nodes, "alpha", "ssh-alpha", "cert-alpha", False)
        self.assertEqual(self.nodes["alpha"]["mobile_port"], 18895)
        self.assertEqual(authorized(self.nodes), original)
        with self.assertRaises(SystemExit):
            enroll(self.nodes, "beta", "ssh-beta", "cert-beta", False, 18895)
        with self.assertRaises(SystemExit):
            enroll(self.nodes, "alpha", "ssh-alpha", "cert-alpha", False, 18994)
        enroll(self.nodes, "beta", "ssh-beta", "cert-beta", False, 18994)
        script = provision("alpha", "ssh-alpha", "dummy", mobile_port=18895)
        subprocess.run(["bash", "-n"], input=script.encode(), check=True)

    def test_mobile_loopback(self):
        for port in range(18994, 18894, -1):
            with socket.socket() as probe:
                try:
                    probe.bind(("127.0.0.1", port))
                    break
                except OSError:
                    continue
        else:
            self.fail("No free test mobile port")
        enroll(self.nodes, "alpha", "ssh-alpha", "cert-alpha", False, port)
        self.save()
        listeners = [self.pipe("alpha", "display") for _ in range(3)]
        waiting = [stream for stream, _ in listeners]
        for i in range(2):
            for _ in range(150):
                try:
                    client = socket.create_connection(("127.0.0.1", port), timeout=3)
                    self.addCleanup(client.close)
                    break
                except ConnectionRefusedError:
                    time.sleep(.02)
            else:
                self.fail("No listener for mobile request")
            client.sendall(b"GET / HTTP/1.1\r\n\r\n")
            ready, _, _ = select.select(waiting, [], [], 3)
            self.assertEqual(len(ready), 1)
            host = ready[0]
            waiting.remove(host)
            self.assertEqual(host.recv(1), b"+")
            self.assertEqual(host.recv(18, socket.MSG_WAITALL), b"GET / HTTP/1.1\r\n\r\n")
            host.sendall(b"HTTP/1.1 101\r\n\r\n")
            self.assertEqual(client.recv(16, socket.MSG_WAITALL), b"HTTP/1.1 101\r\n\r\n")
        enroll(self.nodes, "alpha", "ssh-alpha", "", True)
        self.save()
        for stream, proc in listeners:
            self.assertNotEqual(proc.wait(timeout=5), 0)
            self.assertEqual(stream.recv(1), b"")
        with self.assertRaises(ConnectionRefusedError):
            socket.create_connection(("127.0.0.1", port), timeout=2)

    def test_duplex_backpressure(self):
        alpha, server = self.pipe("alpha", "accept")
        self.wait_count(1)
        beta, client = self.pipe("beta", "connect alpha")
        self.assertEqual(alpha.recv(1), b"+")
        self.assertEqual(beta.recv(1), b"+")
        def read_all(peer, size):
            data = bytearray()
            while len(data) < size:
                chunk = peer.recv(32768)
                if not chunk:
                    break
                data.extend(chunk)
            return data
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            a, b = os.urandom(1400000), os.urandom(1800000)
            sends = [pool.submit(alpha.sendall, a), pool.submit(beta.sendall, b)]
            reads = [pool.submit(read_all, alpha, len(b)), pool.submit(read_all, beta, len(a))]
            self.assertEqual(b, reads[0].result())
            self.assertEqual(a, reads[1].result())
            for result in sends:
                result.result()
        alpha.close()
        self.assertEqual(beta.recv(1), b"")
        for proc in (client, server):
            self.assertEqual(proc.wait(timeout=5), 0)

    def test_concurrent_claims_and_revocation(self):
        servers = [self.pipe("alpha", "accept") for _ in range(2)]
        self.wait_count(2)
        clients = [self.pipe("beta", "connect alpha") for _ in range(3)]
        replies = [stream.recv(1) for stream, _ in clients]
        self.assertEqual(sorted(replies), [b"", b"+", b"+"])
        self.wait_count(0)
        for stream, _ in servers:
            self.assertEqual(stream.recv(1), b"+")
        enroll(self.nodes, "alpha", "ssh-alpha", "", True)
        self.save()
        for stream, proc in servers:
            self.assertNotEqual(proc.wait(timeout=5), 0)
            self.assertEqual(stream.recv(1), b"")

    def test_stale_and_disconnected(self):
        _, server = self.pipe("alpha", "accept")
        self.wait_count(1)
        server.kill()
        server.wait(timeout=3)
        local, proc = self.pipe("alpha", "accept")
        self.assertEqual(local.send(b"early data"), 10)
        self.assertNotEqual(proc.wait(timeout=3), 0)
        self.wait_count(0)
