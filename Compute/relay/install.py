"""Embedded in the root setup script. Target is a stock Ubuntu OpenSSH host."""
import base64
import fcntl
import grp
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import ssl
import stat
import subprocess
import tempfile

ACCOUNT = "pdcompute"
ROOT = Path("/var/lib/pocketdesk-compute")
MARKER = "PocketDesk Compute relay v1"


def require(condition, reason):
    if not condition:
        raise SystemExit("PocketDesk relay: " + reason)


def public_key(value):
    parts = value.split()
    require(len(parts) >= 2 and parts[0] == "ssh-ed25519", "expected an Ed25519 public key")
    raw = base64.b64decode(parts[1], validate=True)
    require(len(raw) == 51 and raw.startswith(b"\x00\x00\x00\x0bssh-ed25519\x00\x00\x00 "),
            "invalid SSH public key")
    return "ssh-ed25519 " + base64.b64encode(raw).decode("ascii")


def checked(path, gid, mode, uid=0):
    meta = path.lstat()
    require(meta.st_uid == uid and meta.st_gid == gid and meta.st_mode == mode,
            f"unexpected ownership or permissions at {path}")


def write(path, gid, data):
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as f:
        try:
            f.write(data)
            f.flush()
            os.fchown(f.fileno(), 0, gid)
            os.fchmod(f.fileno(), 0o640)
            os.fsync(f.fileno())
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def authorized(nodes):
    return "".join(
        f'restrict,command="/usr/bin/python3 -I {ROOT}/broker.py {name} {node["generation"]}" '
        f'{node["key"]} pocketdesk-{name}\n'
        for name, node in sorted(nodes.items())
    )


def check_port(port):
    require(port is None or (type(port) is int and 18895 <= port <= 18994),
            "mobile port must be an integer from 18895 to 18994")


def enroll(nodes, name, key, cert, remove, mobile_port=None):
    check_port(mobile_port)
    current = nodes.get(name)
    if remove:
        require(not current or current["key"] == key, "refusing to revoke a different key")
        nodes.pop(name, None)
        return
    require(not current or (current["key"] == key and current["cert"] == cert),
            "node name already enrolled with a different identity. Revoke the original first.")
    require(all(k == name or (n["key"] != key and n["cert"] != cert)
                for k, n in nodes.items()), "identity already enrolled under another name")
    if mobile_port is not None:
        require(not current or current.get("mobile_port", mobile_port) == mobile_port,
                "revoke this node before changing its mobile port")
        require(all(k == name or n.get("mobile_port") != mobile_port for k, n in nodes.items()),
                "mobile port already assigned to another node")
    if not current:
        nodes[name] = {"key": key, "cert": cert, "generation": secrets.token_hex(16)}
    if mobile_port is not None:
        nodes[name]["mobile_port"] = mobile_port


def install(name, ssh_key, cert, remove, broker, mobile_port=None):
    require(os.geteuid() == 0, "run with sudo bash")
    check_port(mobile_port)
    require(re.fullmatch("[a-z][a-z0-9_-]{0,31}", name), "invalid node name")
    key = public_key(ssh_key)
    if not remove:
        require(isinstance(cert, str) and len(cert) < 8192 and
                re.fullmatch(r"-----BEGIN CERTIFICATE-----[a-zA-Z0-9+/=\r\n]+-----END CERTIFICATE-----\s*", cert),
                "expected one PEM certificate")
        cert = ssl.DER_cert_to_PEM_cert(ssl.PEM_cert_to_DER_cert(cert))
        ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT).load_verify_locations(cadata=cert)
    host = public_key(Path("/etc/ssh/ssh_host_ed25519_key.pub").read_text())
    os.umask(0o077)
    # Administrator-owned files only. The relay UID can write solely to channels here.
    fresh = not os.path.lexists(ROOT)
    if fresh:
        require(not remove, "no relay installed")
        for lookup in (pwd.getpwnam, grp.getgrnam):
            try:
                lookup(ACCOUNT)
            except KeyError:
                continue
            raise SystemExit("Refusing to reuse an existing account or group.")
        ROOT.mkdir()
        subprocess.run(["/usr/sbin/useradd", "--system", "--user-group", "--no-create-home",
                        "--home-dir", str(ROOT), "--comment", MARKER, "--shell", "/bin/sh",
                        "--password", "!", ACCOUNT], check=True, stdout=subprocess.DEVNULL)
    user = pwd.getpwnam(ACCOUNT)
    gid = user.pw_gid
    require(user.pw_uid > 0 and gid > 0 and user.pw_dir == str(ROOT) and
            user.pw_gecos == MARKER and user.pw_shell == "/bin/sh" and
            grp.getgrnam(ACCOUNT).gr_gid == gid and set(os.getgrouplist(ACCOUNT, gid)) == {gid},
            "unexpected service account")
    status = subprocess.check_output(["/usr/bin/passwd", "-S", ACCOUNT], env={"LC_ALL":"C"})
    require(status.split()[1] == b"L", "service password must stay locked")

    ssh = ROOT / ".ssh"
    channels = ROOT / "channels"
    keys, registry, program = ssh / "authorized_keys", ROOT / "registry.json", ROOT / "broker.py"
    if fresh:
        ssh.mkdir()
        channels.mkdir()
        os.chown(channels, user.pw_uid, gid)
        for path in [ROOT, ssh]:
            os.chown(path, 0, gid)
            path.chmod(0o750)
    for path in [ROOT, ssh]:
        checked(path, gid, stat.S_IFDIR | 0o750)
    checked(channels, gid, stat.S_IFDIR | 0o700, user.pw_uid)
    fd = os.open(ROOT, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        nodes = {}
        if not fresh:
            for path in (registry, keys, program):
                checked(path, gid, stat.S_IFREG | 0o640)
            nodes = json.loads(registry.read_bytes())
            require(authorized(nodes) == keys.read_text(), "unmanaged authorized_keys. Refusing to overwrite.")
        enroll(nodes, name, key, cert, remove, mobile_port)
        write(program, gid, broker)
        write(registry, gid, json.dumps(nodes, sort_keys=True) + "\n")
        write(keys, gid, authorized(nodes))
    finally:
        os.close(fd)
    print("PDHOST " + host)
