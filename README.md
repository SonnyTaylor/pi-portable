# Pi Portable

Run [pi](https://pi.dev) - the minimal coding agent from Earendil Works - from a USB drive or any folder. No installation required. Works on Windows, macOS, and Linux.

pi is distributed as the npm package [`@earendil-works/pi-coding-agent`](https://www.npmjs.com/package/@earendil-works/pi-coding-agent). This launcher bundles its own Node.js runtime and installs pi into a local folder, so nothing is written outside this directory. It is modelled on [claude-code-portable](https://github.com/anthropics/claude-code) but adapted for pi's npm-based distribution.

## Quick Start

1. **Download** this repo (or grab the [latest release](../../releases)).
2. **Run the launcher:**
   - **Windows (PowerShell):** `powershell -ExecutionPolicy Bypass -File pi.ps1`
   - **Windows (fallback):** double-click `pi.cmd`
   - **macOS/Linux/Git Bash:** `./pi.sh`
3. **First run** downloads portable Node.js, installs pi, and (on Windows) Portable Git automatically.
4. **Authenticate** with `/login` inside pi, or put an API key in the `config` file.

That's it. Everything lives in this folder.

## How It Works

The launchers download a portable Node.js runtime, `npm install` pi into a local prefix, then configure pi to keep all state on the drive:

| What | Where | Purpose |
|------|-------|---------|
| `node/` | Auto-created | Portable Node.js + npm runtime |
| `pi/` | Auto-created | Installed pi package (npm global prefix) |
| `data/` | Auto-created | pi config, credentials, sessions, skills, packages (`PI_CODING_AGENT_DIR`) |
| `tmp/` | Auto-created | Scratch files during downloads |
| `git/` | Auto-created (Windows) | Portable Git if the system has none |
| `config` | You create (optional) | API keys, proxy, env - see `config.example` |
| `pi.ps1` / `pi.cmd` / `pi.sh` | Included | Launchers |
| `sync.js` | Included | Config-sync helper used by `sync` |

**Nothing is written outside this folder.** Plug the drive into another machine and pick up where you left off.

## Authentication

**Option A - Subscription login (easiest):** Run the launcher, then type `/login` inside pi and pick Claude Pro/Max, ChatGPT Plus/Pro (Codex), or GitHub Copilot. Tokens are stored in `data/` on the drive.

**Option B - API key:** Copy `config.example` to `config` and add a key:
```
ANTHROPIC_API_KEY=sk-ant-...
```
pi supports many providers (`OPENAI_API_KEY`, `GEMINI_API_KEY`, `OPENROUTER_API_KEY`, `DEEPSEEK_API_KEY`, `XAI_API_KEY`, and more - see `config.example`).

**Option C - Custom provider / base URL:** Set the relevant provider env vars in `config`. For fully custom APIs, edit `data/models.json` (see the pi [models](https://pi.dev/docs/latest/models) and [custom provider](https://pi.dev/docs/latest/custom-provider) docs).

## Commands

```bash
# Launch pi
.\pi.ps1                    # Windows (PowerShell)
pi.cmd                      # Windows (CMD fallback)
./pi.sh                     # macOS/Linux

# Launch in a specific folder
.\pi.ps1 C:\myproject       # Windows (or drag-and-drop a folder)
./pi.sh ~/myproject         # macOS/Linux

# Update to the latest pi package
.\pi.ps1 update
./pi.sh update

# Pin a specific pi version
.\pi.ps1 update 0.80.2
./pi.sh update 0.80.2

# Update installed extensions/packages
.\pi.ps1 update --extensions
./pi.sh update --extensions

# Update pi and installed extensions
.\pi.ps1 update --all
./pi.sh update --all

# Refresh model catalogs
.\pi.ps1 update --models
./pi.sh update --models

# Sync your laptop's pi config onto this drive
.\pi.ps1 sync               # Windows
./pi.sh sync                 # macOS/Linux
.\pi.ps1 sync --dry-run      # preview only
.\pi.ps1 sync --no-version   # config only, don't match pi version

# Check installed versions
.\pi.ps1 version
./pi.sh version

# Diagnose
.\pi.ps1 doctor
./pi.sh doctor

# Pre-download everything for offline use
.\pi.ps1 setup
./pi.sh setup
```

Auto-update checks are disabled by design (`PI_SKIP_VERSION_CHECK=1`). The pi package stays exactly where you put it until you run `update`.
`update --extensions`, `update --models`, and `update <source>` are delegated to pi's own package commands. `update --all` first updates pi with the portable Node/npm and then updates installed packages.

## The `sync` command

`sync` copies your laptop's `~/.pi/agent/` configuration onto this drive so the USB has the same models, settings, skills, extensions, installed pi packages, and pi version as your main machine - **without** dragging along settings that only make sense on the source device.

**Synced:**
- `settings.json` - with device-specific keys stripped: `shellPath`, `httpProxy`, `externalEditor`, `npmCommand`, `shellCommandPrefix`, `sessionDir`, `lastChangelogVersion`. Local-path `packages` entries are dropped; only `npm:` / `git:` packages are carried over. The drive's existing device-specific settings are preserved.
- `auth.json`, `models.json` - copied verbatim.
- `mcp.json` - explicit `mcpServers` are copied verbatim, but the `imports` array (which tells pi to scan host config files like Cursor's `~/.cursor/mcp.json` or Claude Code's `~/.claude.json`) is stripped, since those paths never exist on another machine. Servers whose config references an absolute path under your home dir are flagged during sync so you can see which ones may not run elsewhere.
- `skills/`, `extensions/`, `npm/` (installed pi packages), `prompts/`, `themes/` - mirrored to match the laptop (adds, updates, and removes).
- The pi binary version - if the laptop's `pi --version` differs from the drive's, the matching version is installed.

**Not synced (device-specific or transient):**
- `sessions/` - conversation history (stays per-device).
- `trust.json` - trusted-folder paths, which are absolute and machine-specific.
- `bin/` - managed binaries (fd, rg) that are CPU-arch-specific; pi re-downloads as needed.
- `mcp-cache.json`, `mcp-onboarding.json`, `run-history.jsonl`, logs, Syncthing markers.

Run `sync --dry-run` first to preview. Use `--force` to skip the confirmation prompt, `--no-version` to skip the binary-version match, `--source <dir>` / `--target <dir>` to override paths (it defaults to `~/.pi/agent` -> `data/`).

## Windows Launchers

On Windows, PowerShell is preferred and CMD is a fallback:

- **`pi.ps1`** - Primary launcher. Full error handling, native JSON, clean progress.
- **`pi.cmd`** - Fallback. Detects `pi.ps1` + PowerShell and forwards to them; if neither is available, runs the full CMD implementation.

Both support the same commands.

## What Gets Downloaded

On first run, the launcher downloads from official sources:

- **Node.js v22.x** (~30-40 MB) from [nodejs.org](https://nodejs.org), SHA256-verified. Bundled on every platform so no system Node is required.
- **pi** (~50 MB with deps) from the npm registry via `npm install -g --prefix`.
- **Portable Git** (~60 MB, Windows only) from [git-for-windows](https://github.com/git-for-windows/git) if Git isn't already installed. pi requires a bash shell on Windows.

On macOS/Linux, Git is typically pre-installed (or available via the system).

## Requirements

- **Windows 10 1809+**, **macOS 13+**, or **Linux** (x64 / arm64).
- Internet connection (for the initial download and API calls).
- ~300 MB free for a full install.
- 4 GB+ RAM.

## FAQ

**Will my sessions travel with the drive?** No - by design. `sync` keeps sessions per-device because they're conversation history, not configuration. If you want a specific session on the drive, copy its file from `~/.pi/agent/sessions/` into `data/sessions/` manually.

**My MCP servers point at localhost paths that won't exist on another machine.** `sync` strips the host-config `imports` and flags servers with home-dir-absolute paths, but it does not rewrite a server's `command`/`cwd`. Edit `data/mcp.json` on the drive if a server is machine-specific.

**The drive says pi can't find bash (Windows).** Run `.\pi.ps1 setup` to download Portable Git, or install [Git for Windows](https://git-scm.com/download/win).

## Legal

This project contains only launcher scripts (MIT licensed). **Node.js is distributed under the [MIT license](https://github.com/nodejs/node/blob/HEAD/LICENSE).** The pi package (`@earendil-works/pi-coding-agent`) is downloaded directly from the npm registry at runtime; its license is [MIT](https://www.npmjs.com/package/@earendil-works/pi-coding-agent). Portable Git is distributed under the [GPL v2 license](https://github.com/git-for-windows/git/blob/main/COPYING). pi itself is © Earendil Works; see [pi.dev](https://pi.dev).
