# stayclean

**Check your dev machine and your repos for JavaScript supply-chain backdoors, before they run.**

stayclean is a set of small, read-only scanners for **macOS**, **Windows** and **git repos**.
They look for the tricks used by real npm backdoors: a tampered npm CLI, poisoned editor
extensions, hidden staging folders, and malicious code hidden in build configs behind hundreds
of spaces. They never run `node`, `npm` or anything from what they scan, so they're safe to use
on a machine you don't trust yet.

> Built after a real backdoor lived for weeks on a developer's Mac, hid inside the global npm and
> VS Code, and **survived a full wipe** because the machine was restored from infected sources.
> These are the checks that finally found it, turned into tools anyone can use.

## There is also a Mac app

**[StayClean for Mac](https://github.com/SoroushOsivand/stayclean-app)** is an app and a
command-line tool built on the same idea, with more checks: known compromised package releases
in lock files, obfuscated and invisible code, Python startup files, SSH, network redirection
and CI workflows. It can also prove that every check works, with a built-in detection test.
A Windows app is planned.

These scripts stay their own project. Use them when you want nothing to build or install, on
Windows today, in CI, or on a machine you do not trust yet.

## What it checks

| | macOS | Windows | Repo |
|---|:-:|:-:|:-:|
| npm CLI tampering (`npm/lib/cli.js` size) for Homebrew, nvm, volta, fnm, asdf, nodenv, nvm-windows | ✅ | ✅ | |
| Known backdoor markers in global packages, the npx cache, VS Code / Cursor / Windsurf extensions | ✅ | ✅ | |
| The **padding trick**: code pushed off-screen by 300+ spaces on one line | ✅ | ✅ | ✅ |
| Electron apps (`app.asar`) carrying markers | ✅ | ✅ | |
| Hidden staging folders like `~/.node_module` and `~/.node_modules` | ✅ | ✅ | |
| Running payload processes, and `node` processes with huge inline code | ✅ | ✅ | |
| Startup items that launch node, npx, base64 or `curl \| sh` (LaunchAgents, Run keys, scheduled tasks, shell profiles) | ✅ | ✅ | |
| Protection settings: FileVault/BitLocker, firewall, SIP, Gatekeeper, Defender, outbound firewall, `npm ignore-scripts` | ✅ | ✅ | |
| The tip of every **branch, remote branch, tag and the stash**, plus the working tree and `node_modules` | | | ✅ |
| **Full history**: every file version reachable from any ref, reflog entry or the stash, including the known C2 IPs and `--skipwarn` (old hits are reported as *dormant*, they don't block) | | | ✅ |
| Things that run code on install or open: lifecycle scripts, `.husky`, `.githooks`, `.vscode` tasks, `.npmrc`, `yarnPath`, non-registry dependencies, suspiciously large build configs | | | ✅ |
| AI-agent settings (`.claude/`, `.cursor/`, `CLAUDE.md`, `AGENTS.md`, `.mcp.json`) that run hooks or **pre-approve shell commands** | | | ✅ |

Results are one of **`clean`**, **`warnings`** (worth a look, often settings) or **`INFECTED`**.
In a terminal the result is shown as a big colored banner (green, yellow or red). Reports, logs and
piped output stay plain. Use `NO_COLOR=1` to turn colors off, or `FORCE_COLOR=1` (macOS) / `-Color` (Windows) to force them.

## Quick start

**macOS**
```bash
git clone https://github.com/SoroushOsivand/stayclean.git ~/stayclean
bash ~/stayclean/mac/stayclean-mac.sh
```

**Windows** (PowerShell)
```powershell
git clone https://github.com/SoroushOsivand/stayclean.git $HOME\stayclean
powershell -ExecutionPolicy Bypass -File $HOME\stayclean\windows\stayclean-win.ps1
```

**Scan a repo before `npm install`, a build, or opening it in an editor** (macOS, Linux, or Git Bash on Windows)
```bash
bash ~/stayclean/repo/scan-repo.sh path/to/repo
```
A `PAYLOAD` line means stop: don't install, build or open that repo. `REVIEW` lines are things
that *can* run code. Read them before you install.

A `HISTORY` line means a payload file is still in **old commits** but no longer at any branch,
tag or stash tip, nor in the working tree:
```
HISTORY  dormant in history: postcss.config.mjs (blob 95fe6db4…; marker global.o, 300+ space padding): added in 1a2b3c4d5e (2026-07-26), removed in 9f8e7d6c5b (2026-09-08); in the history of 12 ref(s): main, …
```
It doesn't block (exit code 0), because it can only run if someone checks out, bisects or
builds one of those commits. Deleting branches won't remove it when the commits are part of
`main`; only a history rewrite does. Until then, add the checkout guard (below). Options:
`--fail-on-history` (exit 2 on dormant hits), `--history-only`, `--no-history`, `--no-cache`.
Clean file versions are remembered in `~/.cache/stayclean`, so later scans of a big repo only
read what is new.

**Checkout guard (optional).** For repos with `HISTORY` lines:
```bash
bash ~/stayclean/repo/install-checkout-guard.sh path/to/repo
```
It adds a `post-checkout` hook. When a checkout, `git switch`, `git worktree add` or bisect
step lands on a commit (or puts a file in the index) that holds a known payload blob, it prints
a loud warning and adds an `.npmrc` to that worktree whose `script-shell` refuses to run, so
`npm run`, `npm test`, `npm start`, `npm exec` and install scripts fail instead of loading the
payload. Checking out a clean commit removes the block again. It never deletes anything and
never edits tracked files. It does not stop you running `node` or `next` directly, so still
read the warning. `--status` shows armed worktrees, `--uninstall` removes it.

A safe install order for a repo you just cloned:
1. `scan-repo.sh` → no `PAYLOAD`, and you've read the `REVIEW` lines
2. `npm ci --ignore-scripts`
3. `scan-repo.sh` again (now it covers `node_modules` too)
4. `npm rebuild` only if the project needs its packages' build steps
5. The machine scan again

Tip: run `npm config set ignore-scripts true` once, so nothing runs on install unless you allow it.

## Daily checks and alerts on your other devices

Run a scan every day at 09:00, save a Markdown report, and get a push notification on your
phone or another computer:

```bash
bash ~/stayclean/mac/stayclean-mac.sh --install-schedule          # macOS
```
```powershell
powershell -ExecutionPolicy Bypass -File $HOME\stayclean\windows\stayclean-win.ps1 -InstallSchedule   # Windows
```

Alerts use [ntfy](https://ntfy.sh), a free and open-source push service with apps for iOS,
Android and desktop:
1. Install the ntfy app on your phone and subscribe to a **long random topic name**
   (for example `stayclean-7f3k9x2q8w`). Anyone who knows the name can read it, so make it
   unguessable, or [self-host ntfy](https://docs.ntfy.sh/install/).
2. Put it in `~/.stayclean/env` (Windows: `%USERPROFILE%\.stayclean\env`):
   ```
   STAYCLEAN_NTFY_TOPIC=stayclean-7f3k9x2q8w
   # STAYCLEAN_NTFY_URL=https://ntfy.example.com   (if self-hosted)
   ```

Only a one-line summary is sent, like `stayclean MacBook: clean (0 bad, 0 warnings)`. Never file
paths or report contents. Full reports stay local in `~/.stayclean/reports/`. Remove the schedule
with `--uninstall-schedule` / `-UninstallSchedule`.

## In CI (GitHub Action)

Fail any pull request that adds the padding trick or a known marker at the tip of any branch
or tag. Payloads that are only in old commits are listed as `HISTORY` lines without failing:

```yaml
- uses: actions/checkout@v4
  with:
    fetch-depth: 0
- uses: SoroushOsivand/stayclean@v0.1.1
```

## With Claude Code (or another AI coding agent)

`skills/stayclean/SKILL.md` teaches an agent to scan first, report instead of "fixing", and never
run npm or node in a repo before it passes. Install it for Claude Code:

```bash
mkdir -p ~/.claude/skills && cp -R ~/stayclean/skills/stayclean ~/.claude/skills/
```

Then ask: *"Is this machine clean?"* or *"Scan this repo before we install."* Other agents can
use the same file as a prompt.

## If it says INFECTED

1. **Stop** running npm, node, builds and editors on that machine. Don't type passwords into it.
2. **From another, clean device:** revoke GitHub/npm/cloud tokens, sign out all sessions,
   add a passkey, and rotate every secret that was on the machine (`.env`, keystores, API keys).
3. **Take your code, not the machine.** Move repos as `git bundle` files (history only, no
   hooks or config) and scan each one with `scan-repo.sh` on the clean side. Leave behind
   `node_modules`, apps, dotfolders, `~/Library`, build outputs and editor extensions.
4. **Reinstall from scratch.** Don't use Migration Assistant, Time Machine or a backup of the
   infected machine, because that's how backdoors survive a wipe.
5. Run stayclean on the new machine, then daily.

## Limits

stayclean is a focused tripwire, not an antivirus. It finds a known family of JavaScript
supply-chain tricks and the places they hide. A `clean` result doesn't prove a machine is safe.
Keep your OS protections on, use an outbound firewall
([LuLu](https://objective-see.org/products/lulu.html) on macOS), and never run a "test task"
repo from a stranger on your main machine. Use a throwaway VM.

Found a new marker or hiding place? Please open an issue or see [SECURITY.md](SECURITY.md).

## Author

Made by **Soroush Osivand**. If stayclean helped you, a ⭐ or a shout-out means a lot.

- GitHub: [@SoroushOsivand](https://github.com/SoroushOsivand)
- LinkedIn: [linkedin.com/in/SoroushOsivand](https://www.linkedin.com/in/SoroushOsivand)
- X: [@SoroushOsivand](https://x.com/SoroushOsivand)

Licensed under the [MIT License](LICENSE).
