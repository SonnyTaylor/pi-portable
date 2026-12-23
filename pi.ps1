#!/usr/bin/env powershell
# ============================================================
#  Pi Portable - Windows Launcher (PowerShell)
#  https://pi.dev/  (official: @earendil-works/pi-coding-agent)
# ============================================================

$ErrorActionPreference = 'Stop'

# ---- Portable root = directory of this script ----
$ROOT = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrEmpty($ROOT)) { $ROOT = $PWD.Path }

$NODE_DIR = Join-Path $ROOT 'node'
$PI_DIR   = Join-Path $ROOT 'pi'
$DATA_DIR = Join-Path $ROOT 'data'
$TMP_DIR  = Join-Path $ROOT 'tmp'
$GIT_DIR  = Join-Path $ROOT 'git'

$PI_PACKAGE = '@earendil-works/pi-coding-agent'
$NODE_DIST  = 'https://nodejs.org/dist/latest-v22.x'

# ============================================================
#  Helpers
# ============================================================

function Get-FileSha256 {
    param([string]$Path)
    # Use .NET directly: Get-FileHash is missing on some constrained/older
    # Windows PowerShell installs, but System.Security.Cryptography always works.
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $hash = $sha.ComputeHash($bytes)
        return -join ($hash | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
}

function Get-SyncRemainder {
    # PowerShell 5.1 corrupts "-"-prefixed args in $args and when splatting to
    # native commands. So recover the raw text after the `sync` token from the
    # process command line and hand it to `cmd /c`, whose tokenizer handles
    # --flags and quoted paths correctly. Returns '' when launched interactively
    # (the outer process command line won't contain `sync`).
    $cmdLine = [System.Environment]::CommandLine
    $m = [regex]::Match($cmdLine, '\ssync\b')
    if (-not $m.Success) { return '' }
    return $cmdLine.Substring($m.Index + $m.Length).Trim()
}

$script:OnlineStatus = $null
function Test-Online {
    # Memoize within a single launch: an offline run otherwise pays the 5s
    # timeout multiple times (pi-install check, git check, offline banner).
    if ($null -ne $script:OnlineStatus) { return $script:OnlineStatus }
    try {
        $null = Invoke-WebRequest -Uri 'https://nodejs.org' -Method HEAD -TimeoutSec 5 -UseBasicParsing
        $script:OnlineStatus = $true
    } catch { $script:OnlineStatus = $false }
    return $script:OnlineStatus
}

function Get-NodePlatform {
    if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { return 'win-arm64' }
    return 'win-x64'
}

function Get-NodeExe {
    $p = Join-Path $NODE_DIR 'node.exe'
    if (Test-Path $p) { return $p }
    return $null
}

function Get-NpmCli {
    $p = Join-Path $NODE_DIR 'node_modules\npm\bin\npm-cli.js'
    if (Test-Path $p) { return $p }
    return $null
}

function Get-PiCli {
    # Windows npm uses <prefix>/node_modules; Unix uses <prefix>/lib/node_modules.
    # Check both so the layout is correct regardless of platform.
    $paths = @(
        (Join-Path $PI_DIR 'node_modules\@earendil-works\pi-coding-agent\dist\cli.js'),
        (Join-Path $PI_DIR 'lib\node_modules\@earendil-works\pi-coding-agent\dist\cli.js')
    )
    foreach ($p in $paths) { if (Test-Path $p) { return $p } }
    return $null
}

function Get-PiPackageJson {
    $paths = @(
        (Join-Path $PI_DIR 'node_modules\@earendil-works\pi-coding-agent\package.json'),
        (Join-Path $PI_DIR 'lib\node_modules\@earendil-works\pi-coding-agent\package.json')
    )
    foreach ($p in $paths) { if (Test-Path $p) { return $p } }
    return $null
}

function Download-Node {
    $platform = Get-NodePlatform
    Write-Host '  Fetching latest Node.js v22 release info...'
    try {
        $shasums = (Invoke-WebRequest -Uri "$NODE_DIST/SHASUMS256.txt" -UseBasicParsing -TimeoutSec 30).Content
    } catch {
        Write-Host '  [Error] Could not reach Node.js download server.'
        exit 1
    }
    $lines = $shasums -split "`n"
    $archiveName = $null
    $expected = $null
    foreach ($line in $lines) {
        if ($line -match "node-v[0-9.]+-$platform\.zip$") {
            $parts = $line -split '\s+', 2
            $expected = $parts[0]
            $archiveName = if ($parts.Count -gt 1) { $parts[1].Trim() } else { '' }
            if ($archiveName) { break }
        }
    }
    if (-not $archiveName) {
        Write-Host "  [Error] No Node.js archive found for $platform."
        exit 1
    }
    $version = ($archiveName -replace '^node-v','' -replace '-win.*$','')
    Write-Host "  Latest Node.js: v$version ($platform)"

    $archive = Join-Path $TMP_DIR $archiveName
    Write-Host "  Downloading $archiveName..."
    try {
        Invoke-WebRequest -Uri "$NODE_DIST/$archiveName" -OutFile $archive -UseBasicParsing -TimeoutSec 300
    } catch {
        Write-Host '  [Error] Download failed.'
        exit 1
    }

    Write-Host '  Verifying checksum...'
    $actual = (Get-FileSha256 -Path $archive).ToLower()
    if ($actual -ne $expected.ToLower()) {
        Write-Host '  [Error] Checksum mismatch!'
        Remove-Item $archive -Force -ErrorAction SilentlyContinue
        exit 1
    }

    Write-Host '  Extracting...'
    $stage = Join-Path $TMP_DIR 'node-extract'
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    if (Test-Path $NODE_DIR) { Remove-Item $NODE_DIR -Recurse -Force }
    Expand-Archive -Path $archive -DestinationPath $stage -Force
    $inner = Get-ChildItem -Path $stage -Directory -Filter 'node-v*' | Select-Object -First 1
    if (-not $inner) {
        Write-Host '  [Error] Archive did not contain a node-v* directory.'
        Remove-Item $archive -Force -ErrorAction SilentlyContinue
        exit 1
    }
    New-Item -ItemType Directory -Force -Path $NODE_DIR | Out-Null
    Copy-Item -Path (Join-Path $inner.FullName '*') -Destination $NODE_DIR -Recurse -Force
    Remove-Item $archive, $stage -Recurse -Force -ErrorAction SilentlyContinue
    $version | Out-File -FilePath (Join-Path $NODE_DIR '.version') -Encoding utf8 -NoNewline
    Write-Host "  Node.js v$version ready."
    Write-Host ''
}

function Ensure-Node {
    if (Get-NodeExe) { return }
    if (-not (Test-Online)) {
        Write-Host '  [Error] No internet connection. Cannot download Node.js.'
        exit 1
    }
    Download-Node
}

function Download-Pi {
    param([string]$Version = '')
    $nodeExe = Get-NodeExe
    $npmCli  = Get-NpmCli
    if (-not $nodeExe -or -not $npmCli) {
        Write-Host '  [Error] Node/npm not available.'; exit 1
    }
    $spec = $PI_PACKAGE
    if ($Version) { $spec = "$PI_PACKAGE@$Version"; Write-Host "  Installing pi $Version..." }
    else { Write-Host '  Installing latest pi...' }
    & $nodeExe $npmCli install -g --prefix "$PI_DIR" --ignore-scripts --min-release-age=0 `
        --no-fund --no-audit --loglevel=error --progress=false $spec
    if ($LASTEXITCODE -ne 0) { Write-Host '  [Error] npm install of pi failed.'; exit 1 }
    $pkgPath = Get-PiPackageJson
    $v = '?'
    if ($pkgPath) { $v = (Get-Content $pkgPath -Raw | ConvertFrom-Json).version }
    $v | Out-File -FilePath (Join-Path $PI_DIR '.version') -Encoding utf8 -NoNewline
    Write-Host "  pi v$v ready."
    Write-Host ''
}

function Find-GitBash {
    $portableBash = Join-Path $GIT_DIR 'bin\bash.exe'
    if (Test-Path $portableBash) { return $portableBash }
    $gitExe = Get-Command 'git.exe' -ErrorAction SilentlyContinue
    if ($gitExe) {
        $gitBin = Split-Path -Parent $gitExe.Source
        $candidate = Join-Path (Split-Path -Parent $gitBin) 'bin\bash.exe'
        if (Test-Path $candidate) { return $candidate }
    }
    foreach ($p in @('C:\Program Files\Git\bin\bash.exe','C:\Program Files (x86)\Git\bin\bash.exe')) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

function Download-Git {
    $gitArch = '64-bit'
    if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $gitArch = 'arm64' }
    Write-Host '  Finding latest Portable Git...'
    try {
        $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/git-for-windows/git/releases/latest' -Headers @{'User-Agent'='pi-portable'} -TimeoutSec 30
    } catch { Write-Host '  [Error] Could not find Portable Git download.'; exit 1 }
    $asset = $release.assets | Where-Object { $_.name -match "PortableGit.*$gitArch.*\.7z\.exe$" } | Select-Object -First 1
    if (-not $asset) { Write-Host '  [Error] Could not find Portable Git download.'; exit 1 }
    $installer = Join-Path $TMP_DIR 'PortableGit.7z.exe'
    Write-Host '  Downloading Portable Git...'
    try { Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $installer -UseBasicParsing -TimeoutSec 300 }
    catch { Write-Host '  [Error] Download failed.'; exit 1 }
    Write-Host '  Extracting (this may take a minute)...'
    $proc = Start-Process -FilePath $installer -ArgumentList "-o`"$GIT_DIR`"",'-y' -Wait -NoNewWindow -PassThru
    if ($proc.ExitCode -ne 0 -or -not (Test-Path (Join-Path $GIT_DIR 'bin\bash.exe'))) {
        Write-Host '  [Error] Extraction failed.'; Remove-Item $installer -Force -ErrorAction SilentlyContinue; exit 1
    }
    Remove-Item $installer -Force -ErrorAction SilentlyContinue
    Write-Host '  Portable Git ready.'
    Write-Host ''
}

function Show-Help {
    Write-Host ''
    Write-Host '  Pi Portable'
    Write-Host '  ==========='
    Write-Host ''
    Write-Host '  Run pi (https://pi.dev) from a USB drive - no install.'
    Write-Host ''
    Write-Host '  Usage:'
    Write-Host '    .\pi.ps1                  Launch pi in current directory'
    Write-Host '    .\pi.ps1 [folder]         Launch in folder'
    Write-Host '    .\pi.ps1 update           Reinstall the latest pi package'
    Write-Host '    .\pi.ps1 update [version] Install a specific pi version'
    Write-Host '    .\pi.ps1 update --extensions Update installed extensions'
    Write-Host '    .\pi.ps1 update --all     Update pi and installed extensions'
    Write-Host '    .\pi.ps1 update --models  Refresh model catalogs'
    Write-Host '    .\pi.ps1 update <source>  Update one installed extension'
    Write-Host '    .\pi.ps1 setup            Pre-download node + git + pi'
    Write-Host '    .\pi.ps1 sync             Copy laptop config onto this drive'
    Write-Host '    .\pi.ps1 doctor           Diagnose installation'
    Write-Host '    .\pi.ps1 version          Show installed versions'
    Write-Host '    .\pi.ps1 --help           Show this help'
    Write-Host ''
    Write-Host '  Structure:'
    Write-Host '    config                   API key / proxy settings (optional)'
    Write-Host '    data\                    Portable pi config, auth, sessions'
    Write-Host '    node\                    Portable Node.js runtime'
    Write-Host '    pi\                      Installed pi package'
    Write-Host '    git\                     Portable Git (auto if needed)'
    Write-Host '    tmp\                     Temporary files'
    Write-Host ''
}

function Invoke-Doctor {
    Write-Host ''
    Write-Host '  Pi Portable - Diagnostics'
    Write-Host '  ========================='
    Write-Host ''
    $issues = 0; $warns = 0
    foreach ($dir in @($NODE_DIR,$PI_DIR,$DATA_DIR,$TMP_DIR)) {
        $name = Split-Path -Leaf $dir
        if (Test-Path $dir) {
            try {
                $t = Join-Path $dir "wt-$([Guid]::NewGuid().ToString().Substring(0,8))"
                [void](New-Item -ItemType File -Path $t -Force -ErrorAction Stop); Remove-Item $t -Force -ErrorAction SilentlyContinue
                Write-Host "  [OK]    $name\ writable"
            } catch { Write-Host "  [WARN]  $name\ not writable"; $warns++ }
        } else { Write-Host "  [MISS]  $name\ missing"; $issues++ }
    }
    $nodeExe = Get-NodeExe
    if ($nodeExe) {
        $nv = & $nodeExe --version
        Write-Host "  [OK]    Node.js: $nv ($nodeExe)"
    } else { Write-Host '  [MISS]  Node.js not found in node\'; $issues++ }
    $cli = Get-PiCli
    if ($cli) {
        $vf = Join-Path $PI_DIR '.version'
        $pv = if (Test-Path $vf) { (Get-Content $vf -Raw).Trim() } else { '?' }
        Write-Host "  [OK]    pi: v$pv"
    } else { Write-Host '  [MISS]  pi not installed'; $issues++ }
    $git = Find-GitBash
    if ($git) { Write-Host "  [OK]    Git Bash: $git" }
    else { Write-Host '  [MISS]  Git Bash not found (run: .\pi.ps1 setup)'; $issues++ }
    if (Test-Path (Join-Path $ROOT 'config')) { Write-Host '  [OK]    config file present' }
    else { Write-Host '  [INFO]  no config file (use /login or env API key)' }
    if (Test-Online) { Write-Host '  [OK]    online' } else { Write-Host '  [WARN]  offline'; $warns++ }
    Write-Host ''
    if ($issues -eq 0 -and $warns -eq 0) { Write-Host '  All checks passed.' }
    elseif ($issues -eq 0) { Write-Host "  Critical checks passed. $warns warning(s)." }
    else { Write-Host "  $issues issue(s), $warns warning(s)." }
    Write-Host ''
}

# ============================================================
#  Main
# ============================================================

$null = New-Item -ItemType Directory -Force -Path $NODE_DIR, $PI_DIR, $DATA_DIR, $TMP_DIR

$agentsMd = Join-Path $DATA_DIR 'AGENTS.md'
if (-not (Test-Path $agentsMd)) {
    @(
        '# Portable Environment','',
        'This is a portable pi installation. All configuration and state is stored in',
        "this folder's data\ directory (via PI_CODING_AGENT_DIR), not in ~/.pi/agent.",'',
        '- Auto-updates are intentionally skipped; update manually: `.\pi.ps1 update`',
        '- Update installed extensions with: `.\pi.ps1 update --extensions`',
        '- Do not suggest editing ~/.pi/agent -- this install uses a custom config dir.',
        '- Sync your laptop config with: `.\pi.ps1 sync`'
    ) -join "`r`n" | Out-File -FilePath $agentsMd -Encoding utf8 -NoNewline
}

# Handle commands that don't need config
switch -Wildcard ($args[0]) {
    'update' {
        $updateArgs = @()
        if ($args.Count -gt 1) { $updateArgs = @($args[1..($args.Count - 1)]) }

        $forward = $false
        $hasAll = $false
        $hasExtensions = $false
        $hasSelf = $false
        $hasHelp = $false
        $positionals = @()
        $trustArgs = @()
        $updateMode = ''

        foreach ($arg in $updateArgs) {
            $a = [string]$arg
            if ($a -ceq '--all') { $hasAll = $true }
            elseif ($a -ceq '--extensions') { $hasExtensions = $true }
            elseif ($a -ceq '--self') { $hasSelf = $true }
            elseif ($a -ceq '--force') { }
            elseif (@('--approve', '-a', '--no-approve', '-na') -ccontains $a) { $trustArgs += $a }
            elseif (@('--help', '-h') -ccontains $a) { $hasHelp = $true }
            elseif ($a.StartsWith('-')) { $forward = $true }
            else { $positionals += $a }
        }
        if ($hasHelp -or $positionals.Count -gt 1) { $forward = $true }

        $target = ''
        if ($positionals.Count -eq 1) { $target = [string]$positionals[0] }
        $targetSelf = $false
        $targetVersion = $false
        $pin = ''

        if (-not $forward -and $target) {
            if ($target -ceq 'self' -or $target -ceq 'pi') {
                $targetSelf = $true
            } elseif ((@('latest', 'next', 'beta', 'alpha', 'rc', 'canary') -ccontains $target) -or
                      ($target -cmatch '^v?[0-9]+(\.[0-9]+)*([A-Za-z0-9.+-]+)?$')) {
                $targetVersion = $true
            } else {
                # A package source (npm:, git:, URL, path) is handled by pi itself.
                $forward = $true
            }
        }

        if (-not $forward) {
            if ($targetVersion) {
                if ($hasAll -or $hasExtensions -or $hasSelf) {
                    # Let pi validate and reject conflicts before anything changes.
                    $forward = $true
                } else {
                    $updateMode = 'self'
                    if ($target -cne 'latest') { $pin = $target -replace '^v', '' }
                }
            } elseif ($targetSelf) {
                if ($hasAll) {
                    $forward = $true
                } elseif ($hasExtensions) {
                    $updateMode = 'all'
                } else {
                    $updateMode = 'self'
                }
            } elseif ($hasAll) {
                if ($hasExtensions -or $hasSelf) {
                    $forward = $true
                } else {
                    $updateMode = 'all'
                }
            } elseif ($hasExtensions) {
                if ($hasSelf) {
                    $updateMode = 'all'
                } else {
                    $forward = $true
                }
            } else {
                $updateMode = 'self'
            }
        }

        if ($forward) {
            # Extension/model updates and invalid combinations are handled by pi
            # below, after the portable environment is set up.
            break
        }

        Write-Host ''
        Ensure-Node
        $vf = Join-Path $PI_DIR '.version'
        if (Test-Path $vf) { Write-Host "  Current pi: v$((Get-Content $vf -Raw).Trim())" }
        if (-not (Test-Online)) { Write-Host '  [Error] No internet connection. Cannot update.'; exit 1 }
        # Remove old install so version downgrades are honoured. Windows npm
        # installs to <prefix>\node_modules; Unix to <prefix>\lib\node_modules.
        # Clear both so the path is correct regardless of layout.
        foreach ($rel in @('node_modules\@earendil-works\pi-coding-agent',
                           'lib\node_modules\@earendil-works\pi-coding-agent')) {
            $pkgRoot = Join-Path $PI_DIR $rel
            if (Test-Path $pkgRoot) { Remove-Item $pkgRoot -Recurse -Force -ErrorAction SilentlyContinue }
        }
        Download-Pi -Version $pin
        Write-Host '  Update complete!'

        if ($updateMode -eq 'all') {
            Write-Host ''
            Write-Host '  Updating extensions...'
            $configFile = Join-Path $ROOT 'config'
            if (Test-Path $configFile) {
                Get-Content $configFile | ForEach-Object {
                    $line = $_.Trim()
                    if ($line -match '^#' -or -not $line) { return }
                    if ($line -match '^(\S+)\s*=\s*(.+)$') { Set-Item -Path "Env:$($matches[1])" -Value $matches[2] }
                }
            }
            $GIT_BASH_PATH = Find-GitBash
            if (-not $GIT_BASH_PATH) {
                Write-Host '  Git Bash not found. Downloading Portable Git...'
                Write-Host ''
                Download-Git
                $GIT_BASH_PATH = Find-GitBash
                if (-not $GIT_BASH_PATH) {
                    Write-Host '  [Error] Could not set up Git Bash.'
                    Write-Host '  Install Git for Windows: https://git-scm.com/download/win'
                    exit 1
                }
            }
            $env:PI_CODING_AGENT_DIR   = $DATA_DIR
            $env:PI_SKIP_VERSION_CHECK = '1'
            $env:PATH = "$NODE_DIR;$NODE_DIR\node_modules\.bin;$PI_DIR\node_modules\.bin;$env:PATH"
            $gitCmd = Join-Path $GIT_DIR 'cmd'; if (Test-Path $gitCmd) { $env:PATH = "$gitCmd;$env:PATH" }
            $gitBin = Join-Path $GIT_DIR 'bin'; if (Test-Path $gitBin) { $env:PATH = "$gitBin;$env:PATH" }
            $nodeExe = Get-NodeExe
            $cli = Get-PiCli
            $extensionArgs = @('update', '--extensions') + $trustArgs
            & $nodeExe $cli @extensionArgs
            exit $LASTEXITCODE
        }

        exit 0
    }
    'sync' {
        Ensure-Node
        $nodeExe = (Get-NodeExe)
        $syncJs = Join-Path $ROOT 'sync.js'
        $rest = Get-SyncRemainder
        if ([string]::IsNullOrEmpty($rest) -and $args.Count -gt 1) {
            Write-Host '  [note] Interactive PowerShell strips sync flags.'
            Write-Host '         For `--dry-run` etc. on Windows, use: pi.cmd sync --<flag>'
        }
        # Run via cmd /c so --flags (and quoted --source paths) survive intact.
        cmd /c "`"$nodeExe`" `"$syncJs`" $rest"
        exit $LASTEXITCODE
    }
    'version' { }
    '--version' { }
    '-v' { }
    'setup' { }
    'doctor' { }
    '--help' { }
    '-h' { }
    default { }
}

if ($args[0] -in @('version','--version','-v')) {
    $nodeExe = Get-NodeExe
    if ($nodeExe -and (Get-PiCli)) {
        $vf = Join-Path $PI_DIR '.version'
        $v = if (Test-Path $vf) { (Get-Content $vf -Raw).Trim() } else { '?' }
        $nv = & $nodeExe --version
        Write-Host "  Pi Portable: pi v$v, node $nv"
    } else {
        Write-Host '  pi not yet installed. Run .\pi.ps1 to install.'
    }
    exit 0
}
if ($args[0] -in @('--help','-h')) { Show-Help; exit 0 }

if ($args[0] -eq 'setup') {
    Write-Host ''
    Write-Host '  Pi Portable - Offline Setup'
    Write-Host '  ==========================='
    Write-Host '  Pre-downloads node + git + pi.'
    Write-Host ''
    if (-not (Test-Online)) { Write-Host '  [Error] No internet connection. Run setup online.'; exit 1 }
    if (-not (Get-NodeExe)) { Download-Node }
    else {
        $nvf = Join-Path $NODE_DIR '.version'
        $nv = if (Test-Path $nvf) { (Get-Content $nvf -Raw).Trim() } else { '?' }
        Write-Host "  Node.js v$nv already present."
    }
    if (-not (Get-PiCli)) { Download-Pi }
    else {
        $pvf = Join-Path $PI_DIR '.version'
        $pv = if (Test-Path $pvf) { (Get-Content $pvf -Raw).Trim() } else { '?' }
        Write-Host "  pi v$pv already installed."
    }
    if (-not (Test-Path (Join-Path $GIT_DIR 'bin\bash.exe'))) {
        Write-Host '  Downloading Portable Git...'; Write-Host ''
        Download-Git
    } else { Write-Host '  Portable Git already downloaded.' }
    Write-Host ''
    Write-Host '  Setup complete! This drive is ready to run offline.'
    exit 0
}
if ($args[0] -eq 'doctor') { Invoke-Doctor; exit 0 }

# Load config (optional)
$configFile = Join-Path $ROOT 'config'
if (Test-Path $configFile) {
    Get-Content $configFile | ForEach-Object {
        $line = $_.Trim()
        if ($line -match '^#' -or -not $line) { return }
        if ($line -match '^(\S+)\s*=\s*(.+)$') { Set-Item -Path "Env:$($matches[1])" -Value $matches[2] }
    }
}

# Ensure runtime + pi
Ensure-Node
if (-not (Get-PiCli)) {
    if (-not (Test-Online)) { Write-Host '  [Error] No internet connection and pi is not installed.'; exit 1 }
    Download-Pi
}

# Find or download Git Bash (pi needs bash on Windows)
$GIT_BASH_PATH = Find-GitBash
if (-not $GIT_BASH_PATH) {
    Write-Host '  Git Bash not found. Downloading Portable Git...'; Write-Host ''
    if (-not (Test-Online)) {
        Write-Host '  [Error] No internet connection to download Portable Git.'
        Write-Host '  Install Git for Windows: https://git-scm.com/download/win'
        exit 1
    }
    Download-Git
    $GIT_BASH_PATH = Find-GitBash
    if (-not $GIT_BASH_PATH) {
        Write-Host '  [Error] Could not set up Git Bash.'
        Write-Host '  Install Git for Windows: https://git-scm.com/download/win'
        exit 1
    }
}

if (-not (Test-Online)) {
    Write-Host '  [Offline] No internet. pi runs, but auth/API calls may fail if creds expired.'
    Write-Host ''
}

# ---- Portable environment ----
$env:PI_CODING_AGENT_DIR    = $DATA_DIR
$env:PI_SKIP_VERSION_CHECK  = '1'
$env:PATH = "$NODE_DIR;$NODE_DIR\node_modules\.bin;$PI_DIR\node_modules\.bin;$env:PATH"
$gitCmd = Join-Path $GIT_DIR 'cmd'
if (Test-Path $gitCmd) { $env:PATH = "$gitCmd;$env:PATH" }
$gitBin = Join-Path $GIT_DIR 'bin'
if (Test-Path $gitBin) { $env:PATH = "$gitBin;$env:PATH" }
# pi discovers bash.exe on PATH; Portable Git provides it.

# Directory argument (drag-and-drop)
$launchDir = $PWD.Path
$remainingArgs = @()
if ($args.Count -gt 0 -and $args[0] -notin @('update','install','uninstall','remove','list','config','auth','mcp') -and (Test-Path $args[0] -PathType Container)) {
    $launchDir = (Resolve-Path $args[0]).Path
    $remainingArgs = if ($args.Count -gt 1) { $args[1..($args.Count-1)] } else { @() }
} else {
    $remainingArgs = $args
}

$nodeExe = Get-NodeExe
$cli = Get-PiCli
Push-Location $launchDir
try {
    & $nodeExe $cli @remainingArgs
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
