# AGENTS.md

This file gives guidance to any agent (pi or otherwise) working in this repository.

## What This Is

A portable launcher for [pi](https://pi.dev) (the `@earendil-works/pi-coding-agent` npm
package) that runs from a USB drive or any folder with no installation. Three launcher
scripts (`pi.ps1` as the primary Windows launcher, `pi.cmd` as the Windows fallback, and
`pi.sh` for macOS/Linux/Git Bash) download and bootstrap a portable Node.js runtime,
install the pi npm package into a local prefix, optionally download Portable Git on
Windows, and set environment variables so all pi state stays within this folder.

Unlike the Claude Code portable it's modelled on, pi is distributed as an npm package,
not a precompiled binary. So the "download the binary" step becomes "download Node.js,
then `npm install -g --prefix` the pi package". There is also a `sync` command that
mirrors a laptop's `~/.pi/agent` configuration onto the drive.

## Layout

- `pi.ps1` - Primary Windows launcher (PowerShell).
- `pi.cmd` - Windows batch fallback; auto-forwards to `pi.ps1` when PowerShell exists,
  otherwise runs a full CMD implementation.
- `pi.sh` - macOS/Linux/Git Bash launcher.
- `sync.js` - Shared config-sync helper invoked by all three launchers via the bundled
  Node.js (`node sync.js ...`). Dependency-free (Node stdlib only).
- `config.example` - Template for optional API key / proxy / env configuration.
- `data/AGENTS.md` - Starter instructions placed into the portable config dir on first run.

All three launchers share identical logic:
1. Create `node/`, `pi/`, `data/`, `tmp/` directories.
2. Write a default `data/AGENTS.md` if missing.
3. Handle subcommands: `update`, `version`, `setup`, `sync`, `doctor`, `--help`.
4. Load `config` (KEY=VALUE) into the environment if present.
5. Download portable Node.js (from nodejs.org `latest-v22.x`, SHA256-verified) if missing.
6. `npm install -g --prefix pi/` the pi package if missing.
7. On Windows: find or download Portable Git (pi requires bash).
8. Set `PI_CODING_AGENT_DIR=data/` (so config lives on the drive, not `~/.pi/agent`),
   `PI_SKIP_VERSION_CHECK=1`, prepend `node/` and `git/` to PATH.
9. Launch pi via `<node-exe> <pi>/lib/node_modules/@earendil-works/pi-coding-agent/dist/cli.js`.

## Key mappings

| Portable dir  | Holds                                              |
|---------------|----------------------------------------------------|
| `node/`       | Portable Node.js runtime (node + npm, bundled)     |
| `pi/`         | npm global prefix with the installed pi package    |
| `data/`       | pi agent dir (`PI_CODING_AGENT_DIR`)               |
| `git/`        | Portable Git (Windows only, if system Git absent)  |
| `tmp/`        | Scratch / archives during downloads                |

pi's home-dir override is the env var `PI_CODING_AGENT_DIR` (defined in pi's
`dist/config.js` as `${APP_NAME.toUpperCase()}_CODING_AGENT_DIR`). That is what makes
this portable: every setting, credential, session, and installed pi package is written
under `data/` on the drive.

## The `sync` command

`sync` copies a laptop's `~/.pi/agent/` onto this drive's `data/` so the carried copy has
the same models, settings, skills, extensions, installed pi packages, and pi version. It
is implemented in `sync.js` (so the JSON filtering is shared across all launchers) and:

- **Copies:** `auth.json`, `models.json`, `mcp.json`.
- **Filters then merges:** `settings.json` - strips device-specific keys
  (`shellPath`, `httpProxy`, `externalEditor`, `npmCommand`, `shellCommandPrefix`,
  `sessionDir`, `lastChangelogVersion`) and keeps only portable `packages` entries
  (those prefixed `npm:` or `git:`). The target's own device-specific keys survive the
  deep-merge.
- **Mirrors (add/update/remove to match source):** `skills/`, `extensions/`, `npm/`,
  `prompts/`, `themes/`.
- **Skips (device-specific or transient):** `sessions/`, `trust.json`, `bin/`,
  `mcp-cache.json`, `mcp-onboarding.json`, `run-history.jsonl`, logs, `.stfolder`,
  `.stignore`, `.git`.
- **Version match:** detects the laptop's `pi --version` and, if the drive's pi differs,
  reinstalls that exact version with the bundled node/npm.

Flags: `--dry-run`, `--force` (skip confirm), `--no-version`, `--source <dir>`,
`--target <dir>`.

## Constraints

- Everything must stay self-contained - never reference `~/.pi/agent/` or system paths.
- Node.js is bundled on every platform (Windows zip, macOS/Linux tar.gz) so no system
  Node is required. Minimum supported is pi's requirement: Node >= 22.19.
- Auto-version-check is disabled (`PI_SKIP_VERSION_CHECK=1`); users update via `update`.
- Keep parity between `pi.ps1`, `pi.cmd`, and `pi.sh` - same subcommands and behaviour.
- `.gitattributes` enforces: `.cmd`/`.ps1` = CRLF, `.sh`/`.md`/`.example` = LF.
- `node/`, `pi/`, `git/`, `tmp/`, `data/`, and `config` are gitignored (runtime + state).
- Use hyphens, not em dashes, in user-facing output.
- The `pi.ps1` launcher must run on Windows PowerShell 5.1 (do not use `??`, `?.`,
  ternary, or other PS7-only syntax that the CMD fallback doesn't also cover).
