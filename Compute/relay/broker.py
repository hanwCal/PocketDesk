"""Forced OpenSSH command. Private Compute sockets and opt-in mobile loopback."""
import contextlib
import errno
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import select
import socket
import sys
import time

ROOT = Path(__file__).resolve().parent
INBOX = ROOT / "channels"
NAME = r"[a-z][a-z0-9_-]{0,31}"


def registry(node, generation):
    entries = json.loads((ROOT / "registry.json").read_bytes())
    if entries.get(node, {}).get("generation") != generation:
        raise SystemExit(1)  # revoked, even if the SSH connection was multiplexed
    return entries


@contextlib.contextmanager
def lock():
    # Serialize advertisement and claim without holding a lock while relaying.
    directory = os.open(INBOX, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX)
        yield
    finally:
        os.close(directory)


def wait_for_peer(listener, node, generation):
    while True:
        readable, _, _ = select.select([listener, 0], [], [], 2)
        registry(node, generation)
        if 0 in readable:  # EOF or bytes before the ready signal
            raise SystemExit(1)
        if listener in readable:
            return listener.accept()[0]


def display(node, generation, port):
    # The port comes from the administrator-owned registry, never from SSH.
    if type(port) is not int or not 18895 <= port <= 18994:
        raise SystemExit(1)
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        listener.bind(("127.0.0.1", port))
        listener.listen(1)
        return wait_for_peer(listener, node, generation)


def accept(node, generation):
    path = INBOX / f"{node}.{os.getpid()}.{secrets.token_hex(6)}"
    with socket.socket(socket.AF_UNIX) as listener:
        with lock():
            for stale in INBOX.glob(node + ".*"):
                pid = stale.name.split(".")[1]
                if pid.isdigit() and len(pid) <= 8:
                    try:
                        os.kill(int(pid), 0)
                    except ProcessLookupError:
                        stale.unlink(missing_ok=True)
                    except PermissionError:
                        pass
            listener.bind(str(path))
            listener.listen(1)
        try:
            return wait_for_peer(listener, node, generation)
        finally:
            path.unlink(missing_ok=True)


def connect(name):
    with lock():
        for path in INBOX.glob(name + ".*"):
            peer = socket.socket(socket.AF_UNIX)
            try:
                peer.connect(str(path))
            except OSError as exc:
                peer.close()
                if exc.errno not in (errno.ENOENT, errno.ECONNREFUSED):
                    raise
                path.unlink(missing_ok=True)
                continue
            path.unlink(missing_ok=True)
            return peer
    raise SystemExit(1)  # offline or all streams busy


def relay(peer, node, generation):
    # The readiness byte goes only to the SSH client, never to the TCP peer.
    # Forward opaque Compute TLS or PocketDesk WebSocket data with bounded queues.
    fd = peer.fileno()
    for stream in (0, 1, fd):
        os.set_blocking(stream, False)
    targets = {0: fd, fd: 1}
    pending = {fd: bytearray(), 1: bytearray(b"+")}
    closing = False
    progress = checked = time.monotonic()
    while True:
        reads = [src for src, dest in targets.items()
                 if not closing and len(pending[dest]) < 131072]
        writes = [dest for dest, data in pending.items() if data]
        if not reads and not writes:
            return
        ready, writable, _ = select.select(reads, writes, [], 2)
        now = time.monotonic()
        if now - progress > 60:
            return
        if now - checked >= 2:
            registry(node, generation)
            checked = now
        for dest in writable:
            try:
                sent = os.write(dest, pending[dest])
                del pending[dest][:sent]
                progress = now
            except BlockingIOError:
                pass
        for src in ready:
            try:
                chunk = os.read(src, 65536)
                if not chunk:
                    closing = True
                else:
                    pending[targets[src]].extend(chunk)
                    progress = now
            except BlockingIOError:
                pass


def main():
    os.umask(0o077)
    if len(sys.argv) != 3 or not re.fullmatch(NAME, sys.argv[1]):
        return 1
    node, generation = sys.argv[1:]
    entries = registry(node, generation)
    command = os.getenv("SSH_ORIGINAL_COMMAND", "")
    if command == "roster":
        print(json.dumps({name: meta["cert"] for name, meta in entries.items()}))
        return 0
    if command == "accept":
        peer = accept(node, generation)
    elif command == "display":
        peer = display(node, generation, entries[node].get("mobile_port"))
    elif re.fullmatch("connect " + NAME, command) and command[8:] in entries:
        peer = connect(command[8:])
    else:
        return 1
    with peer:
        relay(peer, node, generation)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError):
        sys.exit(1)
