# handoff.md

Current state of pi-portable as of 13 July 2026.

## Changelog (13 July 2026)

- **Fixed:** `pi.ps1 update` only cleared the Unix package path (`lib\node_modules`) before reinstall; on Windows the package lives at `node_modules`, so downgrades weren't cleanly honoured. Now clears both layouts (matching `pi.cmd`).
- **Fixed:** `pi.sh update` removed nothing before reinstall — same downgrade problem on Unix. Now clears both package layouts first.
- **Fixed:** `pi.cmd doctor` summary line had a malformed `warning(s.` (missing paren).
- **Improved:** online check is now memoized within a single launch in `pi.ps1` and `pi.sh` — an offline run previously paid the 5s probe timeout up to 3×.
- **Improved (resolves known issue #2 below):** `sync` now strips the `imports` array from `mcp.json` (host-only Cursor/Claude-Code config scans) and flags servers with home-dir-absolute paths. Explicit `mcpServers` are still copied verbatim.

## What exists

A portable launcher for [pi](https://pi.dev) (`@earendil-works/pi-coding-agent`) that runs from a USB drive with no installation. Modelled on [claude-code-portable](https://github.com/anthropics/claude-code) but adapted for pi's npm-based distribution.

### Files

| File | Status | Purpose |
|------|--------|---------|
| `pi.ps1` | ✅ tested | Primary Windows launcher (PowerShell 5.1+) |
| `pi.cmd` | ✅ tested | Windows CMD fallback; forwards to pi.ps1 except for `sync` (native CMD handler, avoids PS arg-mangling) |
| `pi.sh` | ⚠️ untested on real Unix | macOS/Linux launcher; written and logic-verified but only tested on Windows (linux ELF node binary can't run in Git Bash) |
| `sync.js` | ✅ tested | Shared config-sync helper (Node stdlib only); called by all 3 launchers |
| `config.example` | ✅ | API key / proxy template |
| `AGENTS.md` | ✅ | Dev guide for the repo (loaded by pi as project instructions when working in the repo) |
| `README.md` | ✅ | User-facing docs |
| `.gitignore` | ✅ | Excludes `node/`, `pi/`, `git/`, `tmp/`, `data/`, `config` |
| `.gitattributes` | ✅ | Enforces CRLF for .cmd/.ps1, LF for .sh/.js/.md/.example |
| `LICENSE` | ✅ MIT | |

### Deployed to

`D:\pi-portable\` on the USB — full working install (Node v22.23.1, pi v0.80.3, synced laptop config). Confirmed launching and usable.

## How it works

1. Launchers create `node/`, `pi/`, `data/`, `tmp/` dirs; write starter `data/AGENTS.md` if missing.
2. Handle subcommands: `update`, `version`, `setup`, `sync`, `doctor`, `--help`.
3. Load `config` (KEY=VALUE) into env if present.
4. Download portable Node.js v22.x from nodejs.org (`latest-v22.x/SHASUMS256.txt`, SHA256-verified) into `node/` if missing.
5. `npm install -g --prefix pi/ --ignore-scripts @earendil-works/pi-coding-agent` if missing.
6. On Windows: find or download Portable Git into `git/` (pi requires bash).
7. Set `PI_CODING_AGENT_DIR=data/`, `PI_SKIP_VERSION_CHECK=1`, prepend `node/` and `git/` to `PATH`.
8. Launch pi via `node pi/node_modules/@earendil-works/pi-coding-agent/dist/cli.js`.

Key pi env vars: `PI_CODING_AGENT_DIR` (redirects `~/.pi/agent/` → `data/`), `PI_SKIP_VERSION_CHECK=1` (disable version check, we manage updates).

### Platform layout difference (important)

npm with `--prefix` installs to:
- **Unix**: `<prefix>/lib/node_modules/` + `<prefix>/bin/`
- **Windows**: `<prefix>/node_modules/` + `<prefix>/` (bin shims at root)

All launchers check both paths (`lib/node_modules` then `node_modules`).

## The `sync` command

Invoked as `pi.sh sync`, `pi.ps1 sync`, `pi.cmd sync`. Runs `node sync.js [flags]`.

Flags: `--dry-run`, `--force`, `--no-version`, `--source <dir>`, `--target <dir>`.

What sync does:

| Action | Items |
|--------|-------|
| **Copy** (verbatim) | `auth.json`, `models.json`, `mcp.json` |
| **Filter + merge** | `settings.json` — strips device-specific keys (`shellPath`, `httpProxy`, `externalEditor`, `npmCommand`, `shellCommandPrefix`, `sessionDir`, `lastChangelogVersion`); filters `packages` to only `npm:` / `git:` prefixed entries (drops local paths like `..\..\Code\pi-tps`); deep-merges over existing target settings so the target's own device keys survive |
| **Mirror** (add/update/remove to match source, symlinks dereferenced) | `skills/`, `extensions/`, `npm/` (installed pi packages), `prompts/`, `themes/` |
| **Skip** | `sessions/`, `trust.json`, `bin/` (arch-specific managed binaries), `mcp-cache.json`, `mcp-onboarding.json`, `run-history.jsonl`, logs, `.stfolder`, `.stignore`, `.git` |
| **Version match** | Detects laptop's `pi --version`, installs matching version on USB if different |

### How the PS1 sync-handler works (powerShell 5.1 workaround)

PowerShell 5.1 corrupts `--`-prefixed args in `$args` before they reach script code — turning `--dry-run` into `-`. This is a known, hard PS limitation with no clean workaround.

The fix: `pi.ps1`'s sync handler reconstructs the raw flags from `[System.Environment]::CommandLine` (which preserves the original un-mangled command line), then passes them to `sync.js` via `cmd /c` (whose tokenizer handles `--flags` correctly). When launched interactively (where CommandLine is the outer powershell process, not containing `sync`), it falls back to flagless sync (just `pi.ps1 sync`) and prints a hint.

For `pi.cmd sync --flags`, the CMD launcher skips the PS1 forward entirely and calls node directly (CMD arg-parsing never mangles `--`).

## Known issues

### 1. Skill conflict warnings (cosmetic, source machine only)

When running the portable pi **on the source machine** (the laptop that was synced), startup prints ~25 lines like:

```
"context7-cli" collision:
  ✓ auto (user) D:\pi-portable\data\skills\context7-cli\SKILL.md
  ✗ ~\.agents\skills\context7-cli\SKILL.md (skipped)
```

**Root cause**: pi hardcodes scanning `~/.agents/skills/` (the `npx skills` global install directory) in addition to the portable `data/skills/` (which comes from `PI_CODING_AGENT_DIR`). Both are read unconditionally — there is no env var to redirect the `.agents` path; it's `join(getHomeDir(), ".agents", "skills")`.

**On this laptop**: `~/.agents/skills/` exists with the same skill names (pi's `~/.pi/agent/skills/` are symlinks INTO `~/.agents/skills/`), so pi sees duplicates. It resolves correctly: the portable copy wins (`✓`), the laptop global is skipped (`✗`).

**On a foreign machine**: `~/.agents/skills/` won't exist, so no collision at all. The portable `data/skills/` loads cleanly.

**Possible fixes**:
- **Do nothing (recommended)**: The warning is harmless and only on the source machine. Portability is already correct.
- **HOME sandboxing**: Override `HOME` or `USERPROFILE` to the portable data dir when launching, so `getHomeDir()` returns the USB. This suppresses the `.agents` scan and also prevents importing the laptop's `~/.cursor/mcp.json` and `~/.claude.json`. BUT it breaks npm global prefix resolution, git config discovery, credential resolution for any non-pi tool, and anything else that reads `homedir()`. Too invasive for a launcher.
- **Patch pi**: File a feature request / PR to add an env var override for the `.agents` skill dir (e.g. `PI_AGENTS_SKILLS_DIR`). This is the cleanest long-term fix.

### 2. MCP servers referencing host-specific paths — PARTIALLY RESOLVED (13 Jul)

**Update:** `sync` now strips `imports` from `mcp.json` (the cursor/claude-code host scans that can never resolve on a foreign machine) and prints a warning for any explicit server whose config references a home-dir-absolute path. Explicit servers are still copied as-is — `sync` does not rewrite a server's `command`/`cwd`, so the notes below about `blender-mcp`/`anki-mcp` failing to spawn on a foreign machine still apply (they now just fail without the extra import noise). The original analysis follows.


The synced `data/mcp.json` contains:

```json
{
  "mcpServers": {
    "blender-mcp": {
      "command": "uv",
      "args": ["run", "blender-mcp"],
      "cwd": "C:\\Users\\Sonny Taylor\\.local\\share\\blender-mcp",
      "lifecycle": "lazy"
    },
    "anki-mcp": {
      "command": "anki-mcp-server",
      "args": ["--stdio"],
      "env": { "ANKI_CONNECT_URL": "http://localhost:8765" }
    }
  },
  "imports": ["cursor", "claude-code"]
}
```

**What happens on the source machine**: pi loads the 2 explicit servers AND resolves imports. `cursor` import reads `~/.cursor/mcp.json` (pulling in techbay-api, context7, coolify). `claude-code` import reads `~/.claude.json`. Total: 7 servers. The startup status shows "MCP: connecting to 7 servers..." — this resolves fine, pi works.

**What happens on a foreign machine**: imports resolve to files that don't exist (gracefully skipped). Explicit servers: `blender-mcp` needs `uv` + the laptop's cwd (probably won't exist); `anki-mcp` needs `anki-mcp-server` on PATH. These fail to spawn, but pi still starts (MCP connection failures are non-blocking). So: pi works, but with no MCP servers or with some that fail.

**Possible fixes** (needs user input):
- **Strip `imports` when syncing**: Removes the implicit cursor/claude-code server scan (host-specific). Keeps explicit servers. Most correct for portability — the imports will never work on another machine. Downside: the user loses cursor/claude-code MCP servers in the portable config (they'd need to re-add what they want).
- **Leave verbatim (current)**: Works on source machine, gracefully degrades on foreign machines. Simplest.
- **Add `--no-mcp` to launcher**: Rewrite `data/mcp.json` to `{}` for one run. Needs either an env var (doesn't exist in pi-mcp-adapter) or a temp file mutation (fragile). Not a clean mechanism exists.
- **Make `sync` smarter about MCP**: Detect servers with absolute `cwd` under `homedir()` or non-PATH commands and warn/drop them. Complex and lossy.
- **`pi mcp` subcommand**: A launcher subcommand that manages portable MCP server binaries (installs them into `mcp/` on the USB, rewrites `data/mcp.json` command/cwd). More work, more moving parts.

## Verified working on the USB

```
D:\pi-portable\pi.cmd                    → boots, shows pi v0.80.3
D:\pi-portable\pi.cmd version            → "Pi Portable: pi v0.80.3, node v22.23.1"
D:\pi-portable\pi.cmd sync --dry-run     → shows full sync plan, no changes
D:\pi-portable\pi.cmd sync --help        → shows flags
D:\pi-portable\pi.cmd doctor             → all critical checks pass (git warns because no portable git installed)
```

The `fd` and `rg` binaries were auto-downloaded by pi into `D:\pi-portable\data\bin\` on first launch (pi's own managed binaries, expected behaviour).

## Things not yet tested

- **`pi.sh` on real macOS/Linux**: Logic written, but the Node download/extract/launch path was only verified structurally (linux ELF node binary can't run in Git Bash on Windows). The `.tar.gz` extraction, `chmod +x`, and Node/npm invocation need a real Unix test.
- **`pi.cmd` full flow end-to-end**: The CMD fallback runs the full CMD implementation (not just forwarding to PS1). The `update`, `setup`, `doctor`, `sync` commands were tested individually but not the full launch→pi-boot→interactive-session path via CMD specifically (pi.ps1 was used for the full boot test on the USB).
- **MacOS/Linux `sync`**: `sync.js` was tested via node directly; `pi.sh sync` was not tested (needs real Unix).
- **Version pinning**: `pi.sh update 0.80.2` (downgrade) path not tested.
- **Cross-machine portability**: The USB has only been tested on the source laptop. Testing on a foreign machine would confirm: skills load without collisions, MCP gracefully degrades, pi binary starts without issues.
- **Git portable download on Windows**: Not tested (the source machine has system git, so the portable git download path was never triggered).
- **`data/settings.json` device-key preservation on second sync**: If you edit `data/settings.json` on the USB (adding a device-specific key like `httpProxy`), does a subsequent sync preserve it? The deep-merge logic is written for this but not tested end-to-end.
