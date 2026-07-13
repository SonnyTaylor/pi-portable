#!/usr/bin/env node
/*!
 * Pi Portable - sync.js
 *
 * Synchronizes your laptop's ~/.pi/agent configuration onto this portable
 * folder's data/ directory, so the USB/carried copy has the same models,
 * settings, skills, extensions, installed packages, and pi version as your
 * main machine -- without dragging along settings that only make sense on
 * the source device (custom shell paths, HTTP proxies, local editor, etc.).
 *
 * Invoked by the launchers (pi.ps1 / pi.cmd / pi.sh) as:
 *     node sync.js [--dry-run] [--force] [--no-version] [--source <dir>] [--target <dir>]
 *
 * This file is intentionally dependency-free (Node stdlib only).
 */
"use strict";

const fs = require("node:fs");
const fsp = require("node:fs/promises");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");

// ---- Paths ---------------------------------------------------------------
const ROOT = __dirname;
const TARGET = path.join(ROOT, "data");

// Device-specific settings.json keys that are stripped from the source
// before merging. They describe the *source machine's* environment, not the
// portable install's.
const DEVICE_SPECIFIC_KEYS = [
    "shellPath",            // e.g. C:\cygwin64\bin\bash.exe
    "httpProxy",            // host-local proxy
    "externalEditor",       // editor command / absolute path
    "npmCommand",           // argv that may reference absolute paths (mise...)
    "shellCommandPrefix",   // references ~/.zshrc / ~/.bashrc
    "sessionDir",           // often an absolute path
    "lastChangelogVersion", // changelog UI state
];

// Packages entries that are portable (resolvable anywhere) vs local paths.
function isPortablePackage(entry) {
    const src = typeof entry === "string" ? entry : entry && entry.source;
    if (typeof src !== "string") return false;
    return /^(npm:|git:)/.test(src);
}

// ---- Small helpers -------------------------------------------------------
function isPlainObject(v) { return v !== null && typeof v === "object" && !Array.isArray(v); }

function deepMerge(target, source) {
    // source wins; nested objects merged; arrays replaced wholesale by source.
    for (const k of Object.keys(source)) {
        if (isPlainObject(source[k]) && isPlainObject(target[k])) {
            deepMerge(target[k], source[k]);
        } else {
            target[k] = source[k];
        }
    }
    return target;
}

function filterSettings(sourceSettings) {
    // 1) strip device-specific top-level keys
    // 2) keep only portable packages (npm: / git:)
    const filtered = deepMerge({}, sourceSettings);
    for (const k of DEVICE_SPECIFIC_KEYS) delete filtered[k];
    if (Array.isArray(filtered.packages)) {
        filtered.packages = filtered.packages.filter(isPortablePackage);
        if (filtered.packages.length === 0) delete filtered.packages;
    }
    return filtered;
}

function filterMcp(sourceMcp) {
    // Strip `imports`: it tells pi to scan host config files (e.g. Cursor's
    // ~/.cursor/mcp.json, Claude Code's ~/.claude.json) that only exist on the
    // source machine. Those imports can never resolve on a foreign machine, so
    // carrying them just produces "connecting to N servers" noise for servers
    // that aren't there. Explicit mcpServers entries are kept verbatim.
    const filtered = deepMerge({}, sourceMcp);
    const droppedImports = Array.isArray(filtered.imports) ? filtered.imports.slice() : null;
    delete filtered.imports;
    return { filtered, droppedImports };
}

function hostSpecificServers(mcp) {
    // Best-effort flag (not a drop): servers whose config references an absolute
    // path under the source home dir, or a bare command not obviously on PATH,
    // likely won't spawn on another machine. We warn so the user can decide.
    const servers = isPlainObject(mcp) && isPlainObject(mcp.mcpServers) ? mcp.mcpServers : {};
    const home = os.homedir();
    const flagged = [];
    for (const [name, cfg] of Object.entries(servers)) {
        if (!isPlainObject(cfg)) continue;
        const cwdAbs = typeof cfg.cwd === "string" && path.isAbsolute(cfg.cwd);
        const underHome = JSON.stringify(cfg).includes(home);
        if (cwdAbs || underHome) flagged.push(name);
    }
    return flagged;
}

function humanSize(bytes) {
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

function dirSize(dir) {
    // Non-following: lstat, so symlinked dirs (e.g. pnpm trees) don't recurse
    // into shared targets (and never loop). Size is an estimate for the plan.
    let total = 0;
    let stack = [dir];
    while (stack.length) {
        const cur = stack.pop();
        let entries;
        try { entries = fs.readdirSync(cur, { withFileTypes: true }); }
        catch { continue; }
        for (const e of entries) {
            const full = path.join(cur, e.name);
            if (e.isSymbolicLink()) continue;
            if (e.isDirectory()) stack.push(full);
            else { try { total += fs.statSync(full).size; } catch {} }
        }
    }
    return total;
}

function countFiles(dir) {
    let n = 0;
    let stack = [dir];
    while (stack.length) {
        const cur = stack.pop();
        let entries;
        try { entries = fs.readdirSync(cur, { withFileTypes: true }); }
        catch { continue; }
        for (const e of entries) {
            if (e.isSymbolicLink()) continue;
            if (e.isDirectory()) stack.push(path.join(cur, e.name));
            else n++;
        }
    }
    return n;
}

// ---- Path resolution -----------------------------------------------------
function resolveSource(explicit) {
    if (explicit) return path.resolve(explicit);
    const envDir = process.env.PI_CODING_AGENT_DIR;
    if (envDir) return path.resolve(envDir);
    return path.join(os.homedir(), ".pi", "agent");
}

// Copy primitives ---------------------------------------------------------
async function copyFile(src, dst) {
    await fsp.mkdir(path.dirname(dst), { recursive: true });
    await fsp.copyFile(src, dst);
}

// Resolve a symlink target (relative or absolute) to an absolute path.
function resolveLinkTarget(linkPath, target) {
    return path.isAbsolute(target) ? target : path.resolve(path.dirname(linkPath), target);
}

// Mirror srcDir -> dstDir. Returns { added, updated, removed, scanned }.
// Symlinks are dereferenced: their target's contents are copied as real files so
// the result is portable (handles npm/pnpm symlink trees and symlinked skills).
async function mirrorDir(srcDir, dstDir, { deleteMissing = true, stats = { added: 0, updated: 0, removed: 0, scanned: 0 } } = {}) {
    let srcEntries = [];
    try { srcEntries = await fsp.readdir(srcDir, { withFileTypes: true }); }
    catch { return stats; }

    let dstEntries = [];
    try { dstEntries = await fsp.readdir(dstDir, { withFileTypes: true }); }
    catch { /* dst may not exist yet */ }

    const srcNames = new Set(srcEntries.map(e => e.name));
    await fsp.mkdir(dstDir, { recursive: true });

    for (const entry of srcEntries) {
        const s = path.join(srcDir, entry.name);
        const d = path.join(dstDir, entry.name);
        stats.scanned++;

        if (entry.isSymbolicLink()) {
            let target;
            try { target = await fsp.readlink(s); } catch { continue; }
            const abs = resolveLinkTarget(s, target);
            const tst = await fsp.stat(abs).catch(() => null);
            if (!tst) continue; // dangling link, skip
            if (tst.isDirectory()) {
                await mirrorDir(abs, d, { deleteMissing, stats });
            } else {
                await copyFile(abs, d); stats.added++;
            }
            continue;
        }

        if (entry.isDirectory()) {
            await mirrorDir(s, d, { deleteMissing, stats });
        } else {
            let needCopy = true;
            try {
                const ss = await fsp.stat(s);
                const ds = await fsp.stat(d);
                if (ss.size === ds.size && ss.mtimeMs <= ds.mtimeMs) needCopy = false;
                else stats.updated++;
            } catch {
                stats.added++;
            }
            if (needCopy) await copyFile(s, d);
        }
    }

    if (deleteMissing) {
        for (const entry of dstEntries) {
            if (srcNames.has(entry.name)) continue;
            stats.removed++;
            await fsp.rm(path.join(dstDir, entry.name), { recursive: true, force: true });
        }
    }
    return stats;
}

// ---- Version matching ----------------------------------------------------
function getSourcePiVersion() {
    // Query the laptop's pi (assumes it's on PATH under the user's shell).
    const r = spawnSync("pi", ["--version"], { encoding: "utf8", shell: true });
    if (r.error || r.status !== 0) return null;
    const m = r.stdout.match(/(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.\-]+)?)/);
    return m ? m[1] : null;
}

function getTargetPiVersion() {
    const rel = ["node_modules", "lib/node_modules"];
    for (const r of rel) {
        const pkg = path.join(ROOT, "pi", r, "@earendil-works", "pi-coding-agent", "package.json");
        try { return require(pkg).version; } catch {}
    }
    return null;
}

function getPortableNodeExe() {
    if (process.platform === "win32") {
        const p = path.join(ROOT, "node", "node.exe");
        return fs.existsSync(p) ? p : null;
    }
    const p = path.join(ROOT, "node", "bin", "node");
    return fs.existsSync(p) ? p : null;
}

function getPortableNpmCli() {
    // npm ships inside the bundled node runtime.
    const base = path.join(ROOT, "node", "node_modules", "npm", "bin", "npm-cli.js");
    return fs.existsSync(base) ? base : null;
}

function installPiVersion(version, log) {
    const nodeExe = getPortableNodeExe();
    const npmCli = getPortableNpmCli();
    if (!nodeExe || !npmCli) { log("  [skip] Portable node not found; cannot install matching pi version"); return false; }
    const prefix = path.join(ROOT, "pi");
    const spec = `@earendil-works/pi-coding-agent@${version}`;
    log(`  Installing pi ${version} into portable prefix...`);
    const r = spawnSync(nodeExe,
        [npmCli, "install", "-g", "--prefix", prefix, "--ignore-scripts", "--min-release-age=0",
         "--no-fund", "--no-audit", "--loglevel=error", "--progress=false", spec],
        { stdio: "inherit" });
    if (r.status === 0) {
        // Record the version the way the launchers do (Download-Pi writes this),
        // so `version`/`setup`/`doctor` don't choke on a missing pi/.version.
        try { fs.writeFileSync(path.join(prefix, ".version"), version, "utf8"); } catch {}
    }
    return r.status === 0;
}

// ---- Main ----------------------------------------------------------------
async function main() {
    const args = process.argv.slice(2);
    let dryRun = false, force = false, matchVersion = true;
    let explicitSource = null, explicitTarget = null;
    for (let i = 0; i < args.length; i++) {
        const a = args[i];
        if (a === "--dry-run") dryRun = true;
        else if (a === "--force" || a === "-f") force = true;
        else if (a === "--no-version") matchVersion = false;
        else if (a === "--with-version") matchVersion = true;
        else if (a === "--source") explicitSource = args[++i];
        else if (a === "--target") explicitTarget = args[++i];
        else if (a === "--help" || a === "-h") { printHelp(); process.exit(0); }
        else { console.error(`Unknown option: ${a}`); process.exit(2); }
    }

    const source = resolveSource(explicitSource);
    const target = path.resolve(explicitTarget || TARGET);

    console.log("");
    console.log("  Pi Portable - Sync");
    console.log("  ================");
    console.log("");
    console.log(`  Source (laptop): ${source}`);
    console.log(`  Target (USB):    ${target}`);
    console.log("");

    if (!fs.existsSync(source)) {
        console.error(`  [Error] Source directory does not exist: ${source}`);
        console.error("          Is pi installed on this machine?");
        process.exit(1);
    }
    if (!fs.existsSync(target)) {
        console.error(`  [Error] Target data dir missing: ${target}`);
        console.error("          Run the launcher once first so it creates data/.");
        process.exit(1);
    }

    // ---- Categorize source entries --------------------------------------
    // mcp.json is handled separately (imports stripped); see below.
    const copyFiles = ["auth.json", "models.json"];
    const mirrorDirs = ["skills", "extensions", "npm", "prompts", "themes"];
    const skipNames = new Set([
        "sessions", "trust.json", "bin", "mcp-cache.json", "mcp-onboarding.json",
        "run-history.jsonl", "pi-debug.log", ".stfolder", ".stignore", ".git",
    ]);

    const plan = [];
    for (const name of copyFiles) {
        const s = path.join(source, name);
        if (fs.existsSync(s)) {
            const st = fs.statSync(s);
            plan.push({ kind: "copy", name, size: st.size });
        }
    }
    {
        const s = path.join(source, "settings.json");
        if (fs.existsSync(s)) {
            const filtered = filterSettings(JSON.parse(fs.readFileSync(s, "utf8")));
            plan.push({ kind: "settings", name: "settings.json", size: Buffer.byteLength(JSON.stringify(filtered, null, 2)), keys: Object.keys(filtered).length });
        }
    }
    {
        const s = path.join(source, "mcp.json");
        if (fs.existsSync(s)) {
            let raw = null;
            try { raw = JSON.parse(fs.readFileSync(s, "utf8")); } catch { /* unparseable */ }
            if (raw !== null) {
                const { filtered, droppedImports } = filterMcp(raw);
                plan.push({
                    kind: "mcp", name: "mcp.json",
                    size: Buffer.byteLength(JSON.stringify(filtered, null, 2)),
                    droppedImports, flagged: hostSpecificServers(filtered),
                });
            } else {
                // Malformed JSON: fall back to a verbatim copy rather than lose it.
                plan.push({ kind: "copy", name: "mcp.json", size: fs.statSync(s).size });
            }
        }
    }
    for (const name of mirrorDirs) {
        const s = path.join(source, name);
        if (fs.existsSync(s) && fs.statSync(s).isDirectory()) {
            const size = dirSize(s);
            const files = countFiles(s);
            plan.push({ kind: "mirror", name: `${name}/`, size, files });
        }
    }

    // ---- Version parity --------------------------------------------------
    const srcVer = getSourcePiVersion();
    const dstVer = getTargetPiVersion();
    let versionAction = "skip";
    if (matchVersion && srcVer && (!dstVer || srcVer !== dstVer)) versionAction = "install";
    if (matchVersion && srcVer && srcVer === dstVer) versionAction = "match";

    if (plan.length === 0 && versionAction !== "install") {
        console.log("  Nothing to sync. Source pi config dir has no recognizable items.");
        console.log("");
        process.exit(0);
    }

    // ---- Print plan -----------------------------------------------------
    console.log("  Plan:");
    for (const item of plan) {
        if (item.kind === "copy") {
            console.log(`    copy     ${item.name.padEnd(18)} ${humanSize(item.size)}`);
        } else if (item.kind === "settings") {
            console.log(`    settings ${item.name.padEnd(18)} ${item.keys} key(s) (device-specific filtered)`);
        } else if (item.kind === "mcp") {
            const imp = item.droppedImports && item.droppedImports.length
                ? ` (imports dropped: ${item.droppedImports.join(", ")})` : "";
            console.log(`    mcp      ${item.name.padEnd(18)} ${humanSize(item.size)}${imp}`);
            if (item.flagged && item.flagged.length) {
                console.log(`             ! host-specific, may not run elsewhere: ${item.flagged.join(", ")}`);
            }
        } else if (item.kind === "mirror") {
            console.log(`    mirror   ${item.name.padEnd(18)} ${item.files} file(s), ${humanSize(item.size)}`);
        }
    }
    console.log("");
    if (srcVer) {
        console.log(`    pi on laptop:        v${srcVer}`);
    } else {
        console.log("    pi on laptop:        (not on PATH; cannot match version)");
    }
    if (dstVer) {
        console.log(`    pi on USB:           v${dstVer}`);
    } else {
        console.log("    pi on USB:           (not installed)");
    }
    if (versionAction === "install") {
        console.log(`    -> will install pi v${srcVer} on the USB to match`);
    } else if (versionAction === "match") {
        console.log("    -> pi versions already match");
    }
    console.log("");

    // Skipping summary
    const presentSkips = [];
    for (const name of skipNames) {
        if (fs.existsSync(path.join(source, name))) presentSkips.push(name);
    }
    if (presentSkips.length) {
        console.log("  Skipped (device-specific / transient):");
        console.log("    " + presentSkips.join(", "));
        console.log("");
    }

    if (dryRun) {
        console.log("  [dry-run] No changes made.");
        console.log("");
        process.exit(0);
    }

    if (!force) {
        process.stdout.write("  Apply this sync? [y/N] ");
        const answer = await new Promise(res => {
            process.stdin.resume();
            process.stdin.setEncoding("utf8");
            process.stdin.once("data", d => res(d.trim().toLowerCase()));
            setTimeout(() => res(""), 60000); // non-TTY timeout
        });
        if (answer !== "y" && answer !== "yes") {
            console.log("  Cancelled.");
            console.log("");
            process.exit(0);
        }
    }

    // ---- Execute --------------------------------------------------------
    const log = s => console.log(s);
    let errors = 0;

    for (const item of plan) {
        try {
            if (item.kind === "copy") {
                await copyFile(path.join(source, item.name), path.join(target, item.name));
                console.log(`  [ok] copied ${item.name}`);
            } else if (item.kind === "settings") {
                const srcSettings = JSON.parse(fs.readFileSync(path.join(source, "settings.json"), "utf8"));
                const filtered = filterSettings(srcSettings);
                const dstPath = path.join(target, "settings.json");
                let merged = {};
                try {
                    if (fs.existsSync(dstPath)) merged = JSON.parse(fs.readFileSync(dstPath, "utf8"));
                } catch { /* start fresh if corrupt */ }
                deepMerge(merged, filtered); // target keeps its own device-specific keys
                fs.writeFileSync(dstPath, JSON.stringify(merged, null, 2) + "\n", "utf8");
                console.log("  [ok] settings.json (filtered + merged)");
            } else if (item.kind === "mcp") {
                const raw = JSON.parse(fs.readFileSync(path.join(source, "mcp.json"), "utf8"));
                const { filtered, droppedImports } = filterMcp(raw);
                fs.writeFileSync(path.join(target, "mcp.json"), JSON.stringify(filtered, null, 2) + "\n", "utf8");
                const note = droppedImports && droppedImports.length ? " (imports stripped)" : "";
                console.log(`  [ok] mcp.json${note}`);
            } else if (item.kind === "mirror") {
                const stats = { added: 0, updated: 0, removed: 0, scanned: 0 };
                await mirrorDir(path.join(source, item.name), path.join(target, item.name), { deleteMissing: true, stats });
                console.log(`  [ok] ${item.name} mirrored (+${stats.added} ~${stats.updated} -${stats.removed})`);
            }
        } catch (e) {
            console.error(`  [error] ${item.name}: ${e.message}`);
            errors++;
        }
    }

    if (versionAction === "install") {
        const ok = installPiVersion(srcVer, log);
        if (ok) console.log(`  [ok] pi set to v${srcVer}`);
        else { console.error("  [error] could not install matching pi version"); errors++; }
    }

    console.log("");
    if (errors === 0) {
        console.log("  Sync complete. The USB now matches your laptop.");
    } else {
        console.log(`  Sync finished with ${errors} error(s). See above.`);
    }
    console.log("");
    process.exit(errors === 0 ? 0 : 1);
}

function printHelp() {
    console.log("");
    console.log("  Pi Portable - Sync");
    console.log("  ================");
    console.log("");
    console.log("  Copies your laptop's ~/.pi/agent configuration onto this");
    console.log("  portable folder's data/ directory: settings (with device-");
    console.log("  specific keys stripped), models, auth, mcp, skills,");
    console.log("  extensions, installed pi packages, and the pi binary");
    console.log("  version. Sessions and trust state are NOT synced.");
    console.log("");
    console.log("  Usage: node sync.js [options]");
    console.log("");
    console.log("  Options:");
    console.log("    --dry-run        Show what would happen, change nothing");
    console.log("    --force          Skip the confirmation prompt");
    console.log("    --no-version     Do not try to match the pi binary version");
    console.log("    --source <dir>   Override source pi config dir");
    console.log("    --target <dir>   Override target data dir");
    console.log("    --help           Show this help");
    console.log("");
}

main().catch(e => {
    console.error(`  [Error] ${e && e.stack ? e.stack : e}`);
    process.exit(1);
});
