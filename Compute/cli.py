"""PocketDesk Compute. Machine-readable output except explicit log, diff and patch views."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from transport import ROOT, KEYS, encode, fingerprint, load, local, save
import enrollment


def parser():
    p = argparse.ArgumentParser(prog="pocketdesk")
    subs = p.add_subparsers(required=True, dest="command")
    init = subs.add_parser("init", help="Create this Mac's identity once")
    init.add_argument("name")
    init.add_argument("--slots", type=int, default=2)
    init.add_argument("--agents", default="claude")
    init.add_argument("--timeout", type=int, default=1800)
    project = subs.add_parser("project", help="Register a clean Git source")
    project.add_argument("alias")
    project.add_argument("path")
    project.add_argument("--github", help="owner/repository for verified upstream and optional draft PRs")
    project.add_argument("--branch", default="main")
    e = subs.add_parser("enroll", help="Provision or revoke this Mac on the SSH relay")
    e.add_argument("host")
    by = e.add_mutually_exclusive_group(required=True)
    by.add_argument("--admin", metavar="SSH_ALIAS")
    by.add_argument("--azure", nargs=2, metavar=("RESOURCE_GROUP", "VM"))
    e.add_argument("--mobile-port", type=int, help="Optional dedicated relay port for this host on loopback")
    e.add_argument("--remove", action="store_true")
    a = subs.add_parser("expect", help="Allow peer, optionally pin fingerprint before first contact")
    a.add_argument("peer")
    a.add_argument("--fingerprint", default="")
    subs.add_parser("forget").add_argument("peer")
    subs.add_parser("install").add_argument("--skills", action="store_true")
    for name in ("start", "stop", "serve", "verify", "machines", "jobs", "identity", "mobile"):
        subs.add_parser(name)
    limits = subs.add_parser("limits", help="Set local scheduling and time limits, then restart")
    for setting in ("slots", "memory-limit", "cpu-limit", "timeout", "max-children", "budget-usd"):
        limits.add_argument("--" + setting, type=int)
    d = subs.add_parser("dispatch")
    d.add_argument("--machine", default="auto")
    d.add_argument("--agent", required=True, choices=("claude", "codex"))
    d.add_argument("--project", required=True)
    task = d.add_mutually_exclusive_group(required=True)
    task.add_argument("--task", type=Path, help="UTF-8 task file")
    task.add_argument("--prompt")
    d.add_argument("--role", choices=("worker", "lead"), default="worker")
    d.add_argument("--base", help="Exact source commit (must exist on target or configured upstream)")
    d.add_argument("--request-id")
    for name in ("detail", "logs", "diff", "patch", "pr", "message", "cancel"):
        c = subs.add_parser(name)
        c.add_argument("job", help="machine/id")
        if name == "message":
            c.add_argument("message")
            c.add_argument("--request-id")
    return p


def run(a):
    op = a.command
    if op == "init":
        return enrollment.init(a)
    if op == "mobile":
        req = json.loads(sys.stdin.buffer.read(65537))
        if not isinstance(req, dict) or not isinstance(req.get("op"), str):
            raise ValueError("Invalid mobile request")
        req["_mobile"] = True
        data = dict(local(req), ok=True)
        if len(encode(data)) > 190000 and "jobs" in data:
            while data["jobs"] and len(encode(data)) > 190000:
                data["jobs"].pop()
        if len(encode(data)) > 190000:
            raise ValueError("Result too large. Inspect on the controller.")
        return data
    cfg = load()
    if op == "identity":
        return dict(name=cfg["name"], fingerprint=fingerprint((KEYS / "node.crt").read_text()))
    if op == "limits":
        for key, maximum in dict(slots=16, memory_limit=100, cpu_limit=100, timeout=86400,
                                 max_children=16, budget_usd=1000).items():
            value = getattr(a, key)
            if value is not None:
                if not 1 <= value <= maximum:
                    raise ValueError(f"{key} must be in 1..{maximum}")
                cfg[key] = value
        save(cfg)
        return {"restart_required":True}
    if op == "install":
        return enrollment.install(a.skills)
    if op in ("start", "stop"):
        return enrollment.launch(op)
    if op == "serve":
        from service import serve
        serve(cfg)
        return
    if op == "project":
        return enrollment.register(cfg, a)
    if op == "expect":
        return enrollment.expect(cfg, a.peer, a.fingerprint)
    if op == "forget":
        name = enrollment.check_name(a.peer)
        cfg["peers"].pop(name, None)
        save(cfg)
        (KEYS / (name + ".peer")).unlink(missing_ok=True)
        return {"forgot": name, "restart_required": True}
    if op == "enroll":
        return enrollment.enroll(cfg, a)
    if op == "verify":
        return {"round_trip": local({"op":"verify"})["machine"]["name"]}
    if op in ("machines", "jobs"):
        return {op: local({"op":"overview"})[op]}
    req = {"op":op}
    if op == "dispatch":
        req.update(machine=a.machine, project=a.project, agent=a.agent, role=a.role,
                   task=a.task.read_text(encoding="utf-8") if a.task else a.prompt)
        if a.base:
            req["base"] = a.base
    else:
        req["machine"], req["id"] = a.job.split("/", 1)
        if op == "message":
            req["message"] = a.message
        if op in ("logs", "diff"):
            req["op"] = "detail"
    if op in ("message", "dispatch"):
        req["request_id"] = a.request_id or str(uuid.uuid4())
        print("Request ID", req["request_id"], file=sys.stderr)
    reply = local(req)
    if op in ("logs", "diff", "patch"):
        sys.stdout.write(reply[{"logs":"log"}.get(op, op)])
        return
    return reply


if __name__ == "__main__":
    os.umask(0o077)
    opts = parser().parse_args()
    try:
        result = run(opts)
        if result is not None:
            print(encode(result).decode())
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print(encode({"ok":False, "error":str(exc)[:1024]}).decode())
        sys.exit(1)
