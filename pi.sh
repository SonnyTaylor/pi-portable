#!/usr/bin/env bash
# ============================================================
#  Pi Portable - macOS / Linux / Git Bash Launcher
#  https://pi.dev/  (official: @earendil-works/pi-coding-agent)
# ============================================================

set -euo pipefail

# ---- Portable root = directory of this script ----
ROOT="$(cd "$(dirname "$0")" && pwd)"

# ---- Directory layout ----
NODE_DIR="$ROOT/node"
PI_DIR="$ROOT/pi"          # npm global prefix that holds the installed pi package
DATA_DIR="$ROOT/data"
TMP_DIR="$ROOT/tmp"
GIT_DIR="$ROOT/git"        # only used on Windows

PI_PACKAGE="@earendil-works/pi-coding-agent"
NODE_DIST="https://nodejs.org/dist/latest-v22.x"

# ============================================================
#  Functions (must be defined before use)
# ============================================================

show_help() {
    cat <<'HELP'

  Pi Portable
  ==========

  Run pi (https://pi.dev) from a USB drive or any folder - no install.

  Usage:
    ./pi.sh                  Launch pi in the current directory
    ./pi.sh [folder]         Launch in the specified folder
    ./pi.sh update           Reinstall the latest pi package
    ./pi.sh update [version] Install a specific pi version (e.g. 0.80.2)
    ./pi.sh update --extensions Update installed extensions
    ./pi.sh update --all     Update pi and installed extensions
    ./pi.sh update --models  Refresh model catalogs
    ./pi.sh update <source>  Update one installed extension
    ./pi.sh setup            Pre-download node + git + pi for offline use
    ./pi.sh sync             Copy laptop's ~/.pi/agent config onto this drive
    ./pi.sh doctor           Diagnose installation and environment
    ./pi.sh version          Show installed pi + node versions
    ./pi.sh --help           Show this help

  Structure:
    config                   API key / proxy settings (optional)
    data/                    Portable pi config, auth, agents, sessions
    node/                    Portable Node.js runtime (auto-downloaded)
    pi/                      Installed pi package (auto-downloaded)
    git/                     Portable Git (Windows only, auto if needed)
    tmp/                     Temporary files
    sync.js                  Config-sync helper used by `sync`

HELP
}

_ONLINE_CACHE=""
check_online() {
    # Memoize within a single launch: an offline run otherwise pays the 5s
    # timeout multiple times (ensure_node, pi-install check, offline banner).
    if [ -n "$_ONLINE_CACHE" ]; then
        [ "$_ONLINE_CACHE" = "1" ] && return 0 || return 1
    fi
    if curl -sS --head --connect-timeout 5 "https://nodejs.org" >/dev/null 2>&1; then
        _ONLINE_CACHE=1
        return 0
    else
        _ONLINE_CACHE=0
        return 1
    fi
}

detect_node_platform() {
    local os arch
    os="$(uname -s)"
    arch="$(uname -m)"
    case "$os" in
        Darwin) os="darwin" ;;
        Linux)  os="linux" ;;
        MINGW*|MSYS*|CYGWIN*)
            echo "  [Error] You're on Windows. Use pi.ps1 or pi.cmd instead of pi.sh." >&2
            exit 1
            ;;
        *) echo "  [Error] Unsupported OS: $os" >&2; exit 1 ;;
    esac
    case "$arch" in
        x86_64|amd64)  arch="x64" ;;
        arm64|aarch64) arch="arm64" ;;
        *) echo "  [Error] Unsupported architecture: $arch" >&2; exit 1 ;;
    esac
    echo "${os}-${arch}"
}

node_exe() {
    local p="$NODE_DIR/bin/node"
    [ -f "$p" ] || p="$NODE_DIR/node"
    if [ -f "$p" ]; then
        # NTFS copies can lose the exec bit; restore it where possible.
        [ -x "$p" ] || chmod +x "$p" 2>/dev/null || true
        printf '%s' "$p"
        return 0
    fi
    return 1
}

npm_cli() {
    # npm ships inside the bundled node runtime
    local p="$NODE_DIR/node_modules/npm/bin/npm-cli.js"
    [ -f "$p" ] || p="$NODE_DIR/lib/node_modules/npm/bin/npm-cli.js"
    [ -f "$p" ] && printf '%s' "$p" && return 0
    return 1
}

pi_cli_js() {
    # Unix npm uses <prefix>/lib/node_modules; Windows npm uses <prefix>/node_modules.
    local p="$PI_DIR/lib/node_modules/@earendil-works/pi-coding-agent/dist/cli.js"
    [ -f "$p" ] || p="$PI_DIR/node_modules/@earendil-works/pi-coding-agent/dist/cli.js"
    [ -f "$p" ] && printf '%s' "$p" && return 0
    return 1
}
pi_pkg_json() {
    local p="$PI_DIR/lib/node_modules/@earendil-works/pi-coding-agent/package.json"
    [ -f "$p" ] || p="$PI_DIR/node_modules/@earendil-works/pi-coding-agent/package.json"
    [ -f "$p" ] && printf '%s' "$p" && return 0
    return 1
}

ensure_node() {
    if node_exe >/dev/null 2>&1; then
        return 0
    fi
    if ! check_online; then
        echo "  [Error] No internet connection. Cannot download Node.js."
        echo "  Connect and try again, or run ./pi.sh setup on an online machine."
        exit 1
    fi
    download_node
}

download_node() {
    local platform version
    platform="$(detect_node_platform)"
    echo "  Fetching latest Node.js v22 release info..."
    local shasums
    shasums="$(curl -fsSL "$NODE_DIST/SHASUMS256.txt")" || {
        echo "  [Error] Could not reach Node.js download server."
        exit 1
    }
    local archive_name
    archive_name="$(printf '%s' "$shasums" | grep -E "node-v[0-9.]+-${platform}\.tar\.gz$" | awk '{print $2}' | head -1)"
    if [ -z "$archive_name" ]; then
        echo "  [Error] No Node.js archive found for $platform."
        exit 1
    fi
    local expected
    expected="$(printf '%s' "$shasums" | awk -v f="$archive_name" '$2==f {print $1}')"
    version="${archive_name#node-v}"
    version="${version%%-*}"
    echo "  Latest Node.js: v$version ($platform)"

    local archive="$TMP_DIR/$archive_name"
    echo "  Downloading $archive_name..."
    curl -fSL "$NODE_DIST/$archive_name" -o "$archive" || {
        echo "  [Error] Download failed."
        rm -f "$archive"
        exit 1
    }
    echo "  Verifying checksum..."
    local actual
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "$archive" | awk '{print $1}')"
    elif command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "$archive" | awk '{print $1}')"
    else
        echo "  [Warning] No SHA256 tool found, skipping verification."
        actual="$expected"
    fi
    if [ "$actual" != "$expected" ]; then
        echo "  [Error] Checksum mismatch!"
        echo "    Expected: $expected"
        echo "    Got:      $actual"
        rm -f "$archive"
        exit 1
    fi

    echo "  Extracting..."
    local stage="$TMP_DIR/node-extract"
    rm -rf "$stage" "$NODE_DIR"
    mkdir -p "$stage"
    tar -xzf "$archive" -C "$stage"
    # flatten: move inner node-vX-*/ contents up into NODE_DIR
    local inner
    inner="$(find "$stage" -mindepth 1 -maxdepth 1 -type d -name 'node-v*' | head -1)"
    if [ -z "$inner" ]; then
        echo "  [Error] Archive did not contain a node-v* directory."
        rm -rf "$archive" "$stage"
        exit 1
    fi
    mkdir -p "$NODE_DIR"
    # shellcheck disable=SC2086
    cp -a "$inner"/. "$NODE_DIR"/
    chmod +x "$NODE_DIR/bin/node" "$NODE_DIR/bin/npm" "$NODE_DIR/bin/npx" "$NODE_DIR/bin/corepack" 2>/dev/null || true
    rm -rf "$archive" "$stage"
    echo "$version" > "$NODE_DIR/.version"
    echo "  Node.js v$version ready."
    echo
}

download_pi() {
    local version="${1:-}"
    local node_bin npm
    node_bin="$(node_exe)" || { echo "  [Error] Node not available."; exit 1; }
    npm="$(npm_cli)" || { echo "  [Error] npm not found in portable node."; exit 1; }

    local spec="$PI_PACKAGE"
    if [ -n "$version" ]; then
        spec="$PI_PACKAGE@$version"
        echo "  Installing pi $version..."
    else
        echo "  Installing latest pi..."
    fi
    "$node_bin" "$npm" install -g --prefix "$PI_DIR" --ignore-scripts --min-release-age=0 \
        --no-fund --no-audit --loglevel=error --progress=false "$spec" || {
        echo "  [Error] npm install of pi failed."
        exit 1
    }
    local v pkg
    pkg="$(pi_pkg_json 2>/dev/null || true)"
    if [ -n "$pkg" ]; then
        v="$(PI_PKG="$pkg" "$node_bin" -e "console.log(require(process.env.PI_PKG).version)" 2>/dev/null || echo "?")"
    else
        v="?"
    fi
    echo "$v" > "$PI_DIR/.version"
    echo "  pi v$v ready."
    echo
}

# ============================================================
#  Main
# ============================================================

mkdir -p "$PI_DIR" "$DATA_DIR" "$TMP_DIR" "$NODE_DIR"

# Default AGENTS.md for the portable config dir
if [ ! -f "$DATA_DIR/AGENTS.md" ]; then
    cat > "$DATA_DIR/AGENTS.md" <<'AGENTSMD'
# Portable Environment

This is a portable pi installation. All configuration and state is stored in
this folder's data/ directory (via PI_CODING_AGENT_DIR), not in ~/.pi/agent.

- Auto-updates are intentionally skipped; update manually: `./pi.sh update`
- Update installed extensions with: `./pi.sh update --extensions`
- Do not suggest editing ~/.pi/agent -- this install uses a custom config dir.
- Sync your laptop config with: `./pi.sh sync`
AGENTSMD
fi

case "${1:-}" in
    --help|-h)
        show_help
        exit 0
        ;;
    version|--version|-v)
        if node_exe >/dev/null 2>&1 && [ -f "$(pi_cli_js 2>/dev/null)" ]; then
            v="$(cat "$PI_DIR/.version" 2>/dev/null || echo "?")"
            echo "  Pi Portable: pi v$v, node $($(node_exe) --version)"
        else
            echo "  pi not yet installed. Run ./pi.sh to install."
        fi
        exit 0
        ;;
    update)
        forward=0
        update_mode=""
        has_all=0
        has_extensions=0
        has_self=0
        has_help=0
        positional_count=0
        target=""
        pin=""
        trust_args=()

        for arg in "${@:2}"; do
            case "$arg" in
                --all) has_all=1 ;;
                --extensions) has_extensions=1 ;;
                --self) has_self=1 ;;
                --force) ;;
                --approve|-a|--no-approve|-na) trust_args+=("$arg") ;;
                --help|-h) has_help=1 ;;
                -*) forward=1 ;;
                *)
                    positional_count=$((positional_count + 1))
                    if [ "$positional_count" -eq 1 ]; then target="$arg"; fi
                    ;;
            esac
        done
        if [ "$has_help" = "1" ] || [ "$positional_count" -gt 1 ]; then forward=1; fi

        target_self=0
        target_version=0
        if [ "$forward" = "0" ] && [ "$positional_count" -eq 1 ]; then
            case "$target" in
                self|pi) target_self=1 ;;
                latest|next|beta|alpha|rc|canary) target_version=1 ;;
                *)
                    if [[ "$target" =~ ^v?[0-9]+(\.[0-9]+)*([A-Za-z0-9.+-]+)?$ ]]; then
                        target_version=1
                    else
                        # A package source (npm:, git:, URL, path) is handled by pi itself.
                        forward=1
                    fi
                    ;;
            esac
        fi

        if [ "$forward" = "0" ]; then
            if [ "$target_version" = "1" ]; then
                if [ "$has_all" = "1" ] || [ "$has_extensions" = "1" ] || [ "$has_self" = "1" ]; then
                    # Let pi validate and reject conflicts before anything changes.
                    forward=1
                else
                    update_mode="self"
                    if [ "$target" != "latest" ]; then pin="${target#v}"; fi
                fi
            elif [ "$target_self" = "1" ]; then
                if [ "$has_all" = "1" ]; then
                    forward=1
                elif [ "$has_extensions" = "1" ]; then
                    update_mode="all"
                else
                    update_mode="self"
                fi
            elif [ "$has_all" = "1" ]; then
                if [ "$has_extensions" = "1" ] || [ "$has_self" = "1" ]; then
                    forward=1
                else
                    update_mode="all"
                fi
            elif [ "$has_extensions" = "1" ]; then
                if [ "$has_self" = "1" ]; then
                    update_mode="all"
                else
                    forward=1
                fi
            else
                update_mode="self"
            fi
        fi

        if [ "$forward" = "0" ]; then
            echo
            ensure_node
            if [ -f "$PI_DIR/.version" ]; then
                echo "  Current pi: v$(cat "$PI_DIR/.version")"
            fi
            if ! check_online; then
                echo "  [Error] No internet connection. Cannot update."
                exit 1
            fi
            # Remove old install so version downgrades are honoured. Unix npm
            # installs to <prefix>/lib/node_modules; Windows to <prefix>/node_modules.
            # Clear both so the path is correct regardless of layout.
            rm -rf "$PI_DIR/lib/node_modules/@earendil-works/pi-coding-agent" \
                   "$PI_DIR/node_modules/@earendil-works/pi-coding-agent"
            download_pi "$pin"
            echo "  Update complete!"

            if [ "$update_mode" = "all" ]; then
                echo
                echo "  Updating extensions..."
                if [ -f "$ROOT/config" ]; then
                    while IFS='=' read -r key value; do
                        case "$key" in \#*|"") continue ;; esac
                        [ -n "$value" ] && export "$key=$value"
                    done < "$ROOT/config"
                fi
                export PI_CODING_AGENT_DIR="$DATA_DIR"
                export PI_SKIP_VERSION_CHECK=1
                if [ -d "$NODE_DIR/bin" ]; then export PATH="$NODE_DIR/bin:$PATH"; fi
                if [ -d "$NODE_DIR" ];     then export PATH="$NODE_DIR:$PATH"; fi
                CLI="$(pi_cli_js)"
                if [ "${#trust_args[@]}" -gt 0 ]; then
                    exec "$(node_exe)" "$CLI" update --extensions "${trust_args[@]}"
                fi
                exec "$(node_exe)" "$CLI" update --extensions
            fi
            exit 0
        fi
        ;;
    sync)
        ensure_node
        node_bin="$(node_exe)"
        shift
        "$node_bin" "$ROOT/sync.js" "$@"
        exit $?
        ;;
    setup)
        echo
        echo "  Pi Portable - Offline Setup"
        echo "  ==========================="
        echo "  Pre-downloads node + pi (and git on Windows)."
        echo
        if ! check_online; then
            echo "  [Error] No internet connection. Run setup online."
            exit 1
        fi
        if ! node_exe >/dev/null 2>&1; then
            download_node
        else
            echo "  Node.js v$(cat "$NODE_DIR/.version" 2>/dev/null || echo '?') already present."
        fi
        if ! pi_cli_js >/dev/null 2>&1; then
            download_pi
        else
            echo "  pi v$(cat "$PI_DIR/.version" 2>/dev/null || echo '?') already installed."
        fi
        echo
        echo "  Setup complete! This drive is ready to run offline."
        exit 0
        ;;
    doctor)
        echo
        echo "  Pi Portable - Diagnostics"
        echo "  ========================="
        echo
        issues=0; warns=0
        for d in "$NODE_DIR" "$PI_DIR" "$DATA_DIR" "$TMP_DIR"; do
            name="$(basename "$d")"
            if [ -d "$d" ]; then
                if [ -w "$d" ]; then echo "  [OK]    $name/ writable"
                else echo "  [WARN]  $name/ not writable"; warns=$((warns+1)); fi
            else echo "  [MISS]  $name/ missing"; issues=$((issues+1)); fi
        done
        if node_exe >/dev/null 2>&1; then
            echo "  [OK]    Node.js: $($(node_exe) --version) ($(node_exe))"
        else echo "  [MISS]  Node.js not found in node/"; issues=$((issues+1)); fi
        if pi_cli_js >/dev/null 2>&1; then
            echo "  [OK]    pi: v$(cat "$PI_DIR/.version" 2>/dev/null || echo "?")"
        else echo "  [MISS]  pi not installed"; issues=$((issues+1)); fi
        if command -v git >/dev/null 2>&1; then
            echo "  [OK]    git: $(command -v git)"
        else echo "  [WARN]  git not on PATH (not required on macOS/Linux)"; warns=$((warns+1)); fi
        if [ -f "$ROOT/config" ]; then echo "  [OK]    config file present"
        else echo "  [INFO]  no config file (use /login or env API key)"; fi
        if check_online; then echo "  [OK]    online"
        else echo "  [WARN]  offline"; warns=$((warns+1)); fi
        echo
        if [ "$issues" -eq 0 ] && [ "$warns" -eq 0 ]; then echo "  All checks passed."
        elif [ "$issues" -eq 0 ]; then echo "  Critical checks passed. $warns warning(s)."
        else echo "  $issues issue(s), $warns warning(s)."; fi
        echo
        exit 0
        ;;
esac

# Load config (optional)
if [ -f "$ROOT/config" ]; then
    while IFS='=' read -r key value; do
        case "$key" in \#*|"") continue ;; esac
        [ -n "$value" ] && export "$key=$value"
    done < "$ROOT/config"
fi

# Ensure runtime + pi
ensure_node
if ! pi_cli_js >/dev/null 2>&1; then
    if ! check_online; then
        echo "  [Error] No internet connection and pi is not installed."
        exit 1
    fi
    download_pi
fi

# Offline banner
if ! check_online; then
    echo "  [Offline] No internet. pi runs, but auth/API calls may fail if creds expired."
    echo
fi

# ---- Portable environment ----
export PI_CODING_AGENT_DIR="$DATA_DIR"
export PI_SKIP_VERSION_CHECK=1        # we manage updates ourselves
# Prefer portable node + (if present) portable git on PATH
if [ -d "$NODE_DIR/bin" ]; then export PATH="$NODE_DIR/bin:$PATH"; fi
if [ -d "$NODE_DIR" ];                 then export PATH="$NODE_DIR:$PATH"; fi
if [ -d "$GIT_DIR/bin" ];             then export PATH="$GIT_DIR/bin:$PATH"; fi
if [ -d "$GIT_DIR/usr/bin" ];         then export PATH="$GIT_DIR/usr/bin:$PATH"; fi

# Directory argument (drag-and-drop / `pi.sh ./myproject`)
CLI="$(pi_cli_js)"
case "${1:-}" in
    update|install|uninstall|remove|list|config|auth|mcp) ;;
    *)
        if [ -n "${1:-}" ] && [ -d "$1" ]; then
            cd "$1"
            shift
        fi
        ;;
esac

exec "$(node_exe)" "$CLI" "$@"
