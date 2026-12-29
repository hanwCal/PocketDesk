# PocketDesk Compute

Give this guide to the agent on a new Mac along with the private values in the table below. The first Mac and the next one use the same software. A machine can both dispatch and execute work. The iOS app is optional.

| Input | Example | Where it comes from |
|---|---|---|
| Approved checkout and revision | a verified PocketDesk release | Controller operator |
| Local node, peer, peer certificate fingerprint | `studio`, `laptop`, 64 hexadecimal characters | Run `bin/pocketdesk identity` on the other Mac |
| Relay and admin access | `desk.example.com`, an SSH admin alias or an Azure resource group and VM | Relay owner |
| Project alias, checkout and upstream | `sample`, an approved Git checkout, optional `owner/repo` | Project owner |
| Authorized coding CLI, slots | `claude`, 2 | Worker operator |
| Optional phone route | `wss://desk.example.com/pocketdesk/v1/studio`, loopback port 18895 | Relay owner |

**Trust boundary.** Use a dedicated non-administrator login, trusted projects, authorized model accounts and trusted peers. Jobs run as this Mac user with agent CLI restrictions and separate checkouts. This is not a hostile-code sandbox. Keep personal, unrelated and production credentials out of the worker account. Never put keys, passwords, private task context or the Mac pairing file into Git, the relay or a chat. Treat reports and code as untrusted until reviewed. Each provider receives its task and whatever context its client reads. A second machine adds compute capacity. Account limits and model charges still apply.

## Prepare each Mac

Start in a clean checkout of the reviewed PocketDesk revision. Inspect the scripts before running them, especially the relay installer. Use macOS with Xcode command-line tools, Git, Homebrew OpenSSL, Homebrew Python 3.13, GitHub CLI for upstream access, and an authenticated Claude Code or Codex CLI. The mobile host requires the macOS and Xcode versions in [setup](setup.md).

```bash
brew install python@3.13 openssl@3 gh
export PATH="$(brew --prefix openssl@3)/bin:$PATH"
git --version
gh auth status
claude --version && claude auth status
# If using Codex instead, run codex --version and codex login status.
bin/compute-check
```

The tests use local fixtures, disposable Git repositories and Unix sockets. They make no model or GitHub requests. The adapters were exercised with Claude Code 2.1.316 and Codex 0.155.1. Use a CLI version supporting the restricted options in `Compute/agents.py`. Do not disable the sandbox to fix authentication or a version mismatch.

## Register a worker

Choose lowercase machine names starting with a letter. Run init **once per Mac**. It creates fresh local SSH and TLS identities. To update an existing node, check `identity` first and preserve its state. Register only authorized projects. The code below uses the PocketDesk clone itself as the sample project. Use a clean clone, since Git fetches committed sources only.

```bash
bin/pocketdesk init studio --agents claude --slots 2
# Use --agents claude,codex only when both are installed and authenticated.
bin/pocketdesk identity
bin/pocketdesk project sample "$PWD"
# To enable fetching from a specific GitHub branch and explicit draft PRs:
# bin/pocketdesk project sample "$PWD" --github owner/repository --branch main
bin/pocketdesk expect laptop --fingerprint "$LAPTOP_FINGERPRINT"
```

Repeat registration with names reversed on the first Mac. Use the same alias for the same project. A pinned peer can submit jobs, spend model usage, read work, cancel jobs and request draft PRs. An explicit `expect studio` without a fingerprint trusts the first matching enrollment made by the relay administrator and pins it. Verify that fingerprint against the output from the Studio. Unlisted nodes cannot call the worker. Changed pins require local operator intervention.

## Connect over SSH

The target is a stock Ubuntu relay with SSH, Python 3, PAM and an Ed25519 host key. The first enrollment creates the password-locked service user `pdcompute`, a root-owned registry and restricted, per-key SSH commands under `/var/lib/pocketdesk-compute`. Subsequent enrollments update the shared broker and add a public identity. Use the same reviewed version on each Mac. The script will refuse a conflicting account or node name. It leaves SSH server settings and existing site configuration alone.

Select one enrollment method. The SSH alias needs a verified host key and noninteractive sudo on that VM. Azure enrollment requires a working VM agent and permissions to invoke [Azure Run Command](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/run-command) on the intended VM. Confirm the active tenant, subscription, resource group, VM and network address first. Only public node material and reviewed installation code go to the VM. The service subsequently uses key-only SSH to the relay on port 22, independent of the admin account.

```bash
bin/pocketdesk enroll desk.example.com --admin desk-relay
# Or use Azure instead
# bin/pocketdesk enroll desk.example.com --azure RESOURCE_GROUP VM_NAME
```

For independent mobile access while the first Mac sleeps, append `--mobile-port 18895` to **the Studio enrollment** and follow the mobile section. Reserve a unique unused port in 18895–18994 for each additional host. Leave this option off on Macs that already run `bin/tunnel`. Do not use both mechanisms for one route.

```bash
bin/pocketdesk install --skills
bin/pocketdesk start
sleep 5
bin/pocketdesk verify
bin/pocketdesk machines
```

`verify` exercises an actual SSH and mutually authenticated TLS round trip through the relay to this Mac. Retry after initial SSH connections finish. The peer roster refreshes every 45 seconds. Expect both machines online once the other is enrolled, awake, started, and mutually trusted. If the other Mac is offline you can still run local jobs. `start` loads a login LaunchAgent, or restarts it after settings changes. Check `jobs` before restarting. Running jobs are interrupted on a restart.

## Prove a small job before handing over

These examples use a real model. Use a test checkout, avoid secrets and monitor cost. Pick a registered agent and target. Each literal below is one command. Keep the returned request ID and job ID.

```bash
pd="$HOME/Library/Application Support/PocketDesk/Compute/bin/pocketdesk"
"$pd" dispatch --machine studio --project sample --agent claude --role worker \
  --prompt 'Create only smoke.txt containing OK. Verify with cat and summarize.'
# Set job to the returned machine name and ID, separated by a slash.
job=studio/REPLACE_JOB_ID
"$pd" detail "$job"
"$pd" logs "$job"
"$pd" diff "$job"
"$pd" message "$job" 'Verify smoke.txt still contains OK. Add only resumed.txt containing YES.'
"$pd" patch "$job" > /tmp/pocketdesk-smoke.patch
git apply --check /tmp/pocketdesk-smoke.patch
```

Check `detail` until completed before sending the follow-up, then again before exporting. Test against a clean checkout at the returned base. Do not apply or publish the smoke change. Verify that the original working tree is untouched. To test unattended coordination, submit a lead that creates two independent text files, verifies both, and records the review in a third. Confirm a lead, child jobs and the final integrated patch. Close the controller after acceptance. Reopening the dashboard should show the same job IDs.

## Operate

- The command line is available at `bin/pocketdesk` in the checkout and at the installed path above. `install --skills` adds the `pocketdesk-compute` skill to Claude Code and Codex. Start a new conversation after installation. Use normal requests like “Run this plan on the studio overnight and bring me a reviewed patch.”
- `dispatch --task plan.md` reads up to 32,000 UTF-8 bytes. Use `--base FULL_COMMIT_SHA` to pin the exact revision. Default source is the configured upstream branch tip, or local HEAD without an upstream. Jobs use independent shallow Git checkouts with isolated metadata. No uncommitted files, dependency folders or project secrets are copied. Preinstall compilers and offline dependencies for tests that need them. Networked package restoration is outside the restricted agent.
- Automatic placement considers configured projects and providers, available slots, queue, CPU and RAM. Pin `--machine studio` for work that must outlive laptop sleep. `--role lead` plans and queues up to four children by default on that same worker, integrates nonconflicting commits and runs a final review. Distribute separate top-level jobs for parallel work on different Macs. A job is never migrated mid-turn.
- `jobs` returns the latest 40 per worker. `detail` includes recent activity and a bounded diff. `logs` shows progress and model replies, with some sensitive patterns filtered. It is not a complete or guaranteed secret-free transcript. Poll for changes. If the acknowledgement is lost, use the same controller, arguments and `--request-id` UUID. A new ID creates another job.
- `message MACHINE/ID 'instruction'` queues a new turn. `cancel MACHINE/ID` signals the job and unfinished children. If a service or machine restarts, queued jobs survive and in-flight work becomes interrupted. Inspect results before resuming. Inspect closed or cancelled jobs before sending another paid follow-up.
- Review `patch MACHINE/ID` before integration. Export is capped at 4 MiB. Use `pr MACHINE/ID` only after authorization and independent review. This pushes a job branch and opens a draft PR against the registered repository and branch. Some private paths, credentials and high-risk changes are blocked. Publication checks are not an exhaustive security review. No automatic merge or production deployment is implemented.
- Keep the target Mac awake, on power and logged in. A locked screen is fine. Explicit sleep, logout or power loss will interrupt availability. An agent requests idle-sleep prevention during a turn. On a dedicated Studio configure macOS to prevent automatic system sleep while on power.
- Defaults are two slots, 32 outstanding jobs, ten model turns per job, a 30-minute timeout per turn and a USD 5 Claude CLI limit per turn. Child jobs have independent limits. Codex has no equivalent dollar cap in this app. To adjust limits locally run `bin/pocketdesk limits --slots 3 --cpu-limit 90 --memory-limit 85 --timeout 2400 --max-children 3 --budget-usd 4` and restart when idle. Resource limits gate new starts. Already active work continues.

## Mobile access

For direct Studio access, configure a dedicated WebSocket proxy to its selected loopback port. The second route in [the Caddy example](Caddyfile.multi.example) uses 18895. Validate and reload on the relay. The optional worker tunnel only forwards to this Mac's PocketDesk Host at 127.0.0.1:8894. Compute traffic between Macs uses its own private SSH channels and mutual TLS, with no new public listener.

Install Host 9 or later as in [setup](setup.md), using the new Studio endpoint. Skip the separate `bin/tunnel` when using `--mobile-port`. Use the existing app's bundle ID with `bin/pair-device` on each trusted device after installing mobile build 17 or newer. Each Mac keeps its own pairing key. Turn on **Allow Compute** in the host menu. Verify the connection with `bin/check` then `.build/compute-probe`.

Open **My Macs → Compute**, choose the reachable host, tap **+**, then choose a machine, project and agent. Select **Run as lead** for independent orchestration. View activity, code changes and tasks, send instructions or cancel. The paired session works without opening the desktop or Terminal. Select the Studio as the connection host as well as the job target to monitor while the laptop sleeps.

Every device paired to an enabled host can read task data, submit jobs and control work even while the host is locked. Mobile cannot publish, enroll or run arbitrary CLI commands. Turn off **Allow Compute** to disconnect mobile access. Jobs continue until cancelled or stopped.

## Maintenance and recovery

Local state lives in `~/Library/Application Support/PocketDesk/Compute`. Keep it private. It contains keys, settings, service logs, SQLite databases, workspaces and code. Jobs persist until manually archived and removed. Monitor disk usage. New jobs pause when disk space drops below 2 GiB. Verify release provenance before replacing installed code.

1. Inspect `worker.log`, `identity`, `verify`, `machines`, `jobs` and provider login state. If the Studio is missing, check both peer names, pins, SSH reachability and worker login. A sleeping Mac must first be woken. Recheck the VM host key out of band if it changes.
2. Update from a clean verified checkout with `bin/compute-check`, `bin/pocketdesk install --skills` and `bin/pocketdesk start` when idle. Re-enroll with unchanged identity to update the relay when needed. Do not regenerate keys during upgrades. Node TLS certificates last two years. Rotate before expiration.
3. To disconnect, run `bin/pocketdesk stop` on the retiring Mac. This also removes automatic startup. Use the original enrollment command plus `--remove` to revoke its relay key. This needs the matching public key. On all other Macs run `bin/pocketdesk forget NAME` then restart. If a device is lost, first remove its trust from remaining peers and rotate any compromised desktop pairing. A relay admin can use its registry public key with the enrollment removal helper. Remove unused proxy routes after revocation.
