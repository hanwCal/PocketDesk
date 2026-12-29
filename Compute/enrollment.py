"""Local administration. Only public node keys are included in VM setup."""
import time
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

from transport import ROOT, KEYS, NAME, fingerprint, save, write_file

SOURCE = Path(__file__).resolve().parents[1]
LABEL = "org.pocketdesk.compute"
PLIST = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
DOMAIN = "gui/" + str(os.getuid())


def check_name(name):
    if not NAME.fullmatch(name) or name == "auto":
        raise ValueError("Use 1–32 lowercase letters, digits, hyphens or underscores. Start with a letter.")
    return name


def init(opts):
    name = check_name(opts.name)
    if ROOT.is_symlink() or (ROOT / "config.json").exists() or KEYS.exists():
        raise ValueError("Compute already initialized. Do not overwrite this identity.")
    if not 1 <= opts.slots <= 16 or not 1 <= opts.timeout <= 86400:
        raise ValueError("Use 1–16 slots and a timeout of 1–86400 seconds.")
    agents = {}
    for agent in opts.agents.split(","):
        if agent not in ("claude", "codex") or not shutil.which(agent):
            raise ValueError("Install the selected agent CLI first: " + agent)
        agents[agent] = os.path.abspath(shutil.which(agent))
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    ROOT.chmod(0o700)
    ossl = shutil.which("openssl")
    if not ossl or b"OpenSSL" not in subprocess.check_output([ossl, "version"]):
        raise ValueError("Install Homebrew OpenSSL and put it on PATH.")
    with tempfile.TemporaryDirectory(dir=ROOT) as d:
        folder = Path(d)
        subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-C", "pocketdesk-" + name,
                        "-N", "", "-f", str(folder / "relay")], check=True)
        subprocess.run([ossl, "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                        "-nodes", "-days", "730", "-subj", "/CN=" + name + ".pocketdesk.invalid",
                        "-addext", "subjectAltName=DNS:" + name + ".pocketdesk.invalid",
                        "-addext", "basicConstraints=critical,CA:FALSE",
                        "-addext", "keyUsage=critical,digitalSignature",
                        "-addext", "extendedKeyUsage=clientAuth,serverAuth",
                        "-keyout", str(folder / "node.key"), "-out", str(folder / "node.crt")],
                       check=True, stderr=subprocess.PIPE)
        folder.rename(KEYS)
    save(dict(name=name, slots=opts.slots, agents=agents, peers={}, projects={}, timeout=opts.timeout,
              cpu_limit=94, memory_limit=92, max_children=4, budget_usd=5))
    return {"name": name, "fingerprint": fingerprint((KEYS / "node.crt").read_text())}


def register(cfg, opts):
    path = Path(opts.path).expanduser().resolve(strict=True)
    if not (path / ".git").exists() or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", opts.alias):
        raise ValueError("Use a project alias and the root directory of a Git checkout")
    record = {"path": str(path)}
    if opts.github:
        from checkout import _github
        record.update(github=opts.github, base=opts.branch)
        _github(record)
        remote = subprocess.check_output(["git", "-C", str(path), "remote", "get-url", "origin"], text=True).strip()
        if not re.fullmatch(r"(?:https://github\.com/|git@github\.com:)" + re.escape(opts.github)
                            + r"(?:\.git)?", remote, re.I):
            raise ValueError("Registered GitHub repository must match origin")
    cfg["projects"][opts.alias] = record
    save(cfg)
    return {"project": opts.alias, "restart_required": True}


def expect(cfg, name, pin):
    if check_name(name) == cfg["name"] or (pin and not re.fullmatch("[0-9a-f]{64}", pin)):
        raise ValueError("Use a different machine name and a valid certificate SHA-256 fingerprint.")
    if name not in cfg["peers"] and len(cfg["peers"]) >= 12:
        raise ValueError("This installation supports up to 12 peers.")
    cfg["peers"][name] = pin
    save(cfg)
    return {"peer": name, "restart_required": True}


def enroll(cfg, opts):
    from relay import provision
    host = opts.host
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}", host) or cfg.get("host", host) != host:
        raise ValueError("Specify this relay's DNS name or IPv4 address")
    script = provision(cfg["name"], (KEYS / "relay.pub").read_text(),
                       (KEYS / "node.crt").read_text(), remove=opts.remove, mobile_port=opts.mobile_port)
    if opts.admin:
        if not re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9._@-]{0,180}", opts.admin):
            raise ValueError("Pass a verified SSH admin alias")
        data = subprocess.check_output(["/usr/bin/ssh", "-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
                                        opts.admin, "sudo", "-n", "bash"], input=script, text=True, timeout=75)
    else:
        group, vm = opts.azure
        with tempfile.NamedTemporaryFile("w", suffix=".sh") as file:
            file.write(script)
            file.flush()
            data = subprocess.check_output(["az", "vm", "run-command", "invoke", "--resource-group", group,
                                            "--name", vm, "--command-id", "RunShellScript", "--scripts",
                                            "@" + file.name, "--query", "value[].message", "-o", "tsv"],
                                           text=True, timeout=400)
    hostkey = re.search(r"(?m)^PDHOST (ssh-ed25519 [A-Za-z0-9+/=]+)\s*$", data)
    if not hostkey:
        raise ValueError("No verified host identity returned by the relay. " + data[-400:])
    line = host + " " + hostkey[1] + "\n"
    pin = KEYS / "known_hosts"
    if pin.exists() and pin.read_text() != line:
        raise ValueError("Relay host key changed. Verify it with the VM administrator.")
    if opts.remove:
        cfg.pop("host", None)
        cfg.pop("mobile_port", None)
    else:
        write_file(pin, line)
        cfg["host"] = host
        if opts.mobile_port:
            cfg["mobile_port"] = opts.mobile_port
    save(cfg)
    return {"enrolled": not opts.remove, "name": cfg["name"], "restart_required": True}


def install(skills):
    if ROOT != SOURCE:
        for sub in ("Compute", "bin", "skills/pocketdesk-compute"):
            src = SOURCE / sub
            if sub == "bin":
                (ROOT / "bin").mkdir(exist_ok=True)
                shutil.copy2(src / "pocketdesk", ROOT / "bin/pocketdesk")
            else:
                shutil.copytree(src, ROOT / sub, dirs_exist_ok=True, ignore=shutil.ignore_patterns("__pycache__"))
    if skills:
        for directory in (Path.home() / ".claude/skills", Path.home() / ".codex/skills"):
            dest = directory / "pocketdesk-compute"
            if dest.is_symlink() or (dest.exists() and not (dest / ".pocketdesk-installed").exists()):
                raise ValueError("Existing local skill not managed by installer: " + str(dest))
            shutil.copytree(ROOT / "skills/pocketdesk-compute", dest, dirs_exist_ok=True)
            (dest / ".pocketdesk-installed").touch()
    return {"installed": True, "skills": skills}


def launch(action):
    if ROOT != Path.home() / "Library/Application Support/PocketDesk/Compute":
        raise ValueError("Use serve directly with a custom POCKETDESK_HOME.")
    executable = ROOT / "bin/pocketdesk"
    if not executable.exists():
        raise ValueError("Run pocketdesk install first.")
    if PLIST.exists() and plistlib.loads(PLIST.read_bytes()).get("ProgramArguments") != [str(executable), "serve"]:
        raise ValueError("Refusing to replace an unrelated LaunchAgent")
    service = DOMAIN + "/" + LABEL
    running = subprocess.run(["launchctl", "print", service], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    if running:
        subprocess.run(["launchctl", "bootout", service], check=True)
    if action == "stop":
        if PLIST.exists():
            PLIST.unlink()
        return {"stopped": True}
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    path = str(Path.home() / ".local/bin") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    write_file(PLIST, plistlib.dumps(dict(Label=LABEL, ProgramArguments=[str(executable), "serve"],
            RunAtLoad=True, KeepAlive=True, ThrottleInterval=12, WorkingDirectory=str(ROOT), Umask=0o077,
            EnvironmentVariables={"PATH": path, "LANG": "en_US.UTF-8"},
            StandardOutPath=str(ROOT / "worker.log"), StandardErrorPath=str(ROOT / "worker.log"))))
    # launchd may keep the label occupied briefly after a successful bootout.
    for attempt in range(12):
        started = subprocess.run(["launchctl", "bootstrap", DOMAIN, str(PLIST)], stderr=subprocess.PIPE)
        if not started.returncode:
            break
        if not running or attempt == 11:
            raise ValueError(started.stderr.decode(errors="replace"))
        time.sleep(.5)
    return {"started": True}
