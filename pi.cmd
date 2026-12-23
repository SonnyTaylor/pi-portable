@echo off
:: ---- Try PowerShell first; fallback to CMD below ----
:: EXCEPTION: `sync --flags` must stay in CMD. PowerShell 5.1 corrupts
:: "-"-prefixed args before they reach $args, so route sync to the native
:: CMD handler which calls node sync.js directly and preserves flags.
set "_PS1=%~dp0pi.ps1"
if /i not "%~1"=="sync" if exist "%_PS1%" (
    where pwsh.exe >nul 2>&1 && (
        pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "%_PS1%" %*
        exit /b %errorlevel%
    )
    where powershell.exe >nul 2>&1 && (
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%_PS1%" %*
        exit /b %errorlevel%
    )
)
setlocal enabledelayedexpansion

:: ============================================================
::  Pi Portable - Windows Launcher (CMD Fallback)
::  https://pi.dev/  (official: @earendil-works/pi-coding-agent)
:: ============================================================

title Pi Portable

set "ROOT=%~dp0"
if "!ROOT:~-1!"=="\" set "ROOT=!ROOT:~0,-1!"

set "NODE_DIR=!ROOT!\node"
set "PI_DIR=!ROOT!\pi"
set "DATA_DIR=!ROOT!\data"
set "TMP_DIR=!ROOT!\tmp"
set "GIT_DIR=!ROOT!\git"

set "PI_PACKAGE=@earendil-works/pi-coding-agent"
set "NODE_DIST=https://nodejs.org/dist/latest-v22.x"

if not exist "!NODE_DIR!" mkdir "!NODE_DIR!"
if not exist "!PI_DIR!" mkdir "!PI_DIR!"
if not exist "!DATA_DIR!" mkdir "!DATA_DIR!"
if not exist "!TMP_DIR!" mkdir "!TMP_DIR!"

:: Default AGENTS.md
if not exist "!DATA_DIR!\AGENTS.md" (
    >"!DATA_DIR!\AGENTS.md" (
        echo # Portable Environment
        echo.
        echo This is a portable pi installation. All configuration and state is stored in
        echo this folder's data\ directory ^(via PI_CODING_AGENT_DIR^), not in ~/.pi/agent.
        echo.
        echo - Auto-updates are intentionally skipped; update manually: `.\pi.ps1 update`
        echo - Update installed extensions with: `.\pi.ps1 update --extensions`
        echo - Do not suggest editing ~/.pi/agent -- this install uses a custom config dir.
        echo - Sync your laptop config with: `.\pi.ps1 sync`
    )
)

if /i "%~1"=="--help" goto :cmd_help
if /i "%~1"=="-h" goto :cmd_help
if /i "%~1"=="version" goto :cmd_version
if /i "%~1"=="--version" goto :cmd_version
if /i "%~1"=="-v" goto :cmd_version
if /i "%~1"=="update" (
    call :classify_update %*
    if "!UPDATE_MODE!"=="forward" goto :cmd_launch
    goto :cmd_update
)
if /i "%~1"=="sync" goto :cmd_sync
if /i "%~1"=="setup" goto :cmd_setup
if /i "%~1"=="doctor" goto :cmd_doctor

:cmd_launch

:: Load config (optional)
if exist "!ROOT!\config" (
    for /f "usebackq eol=# tokens=1,* delims==" %%a in ("!ROOT!\config") do (
        if not "%%b"=="" set "%%a=%%b"
    )
)

:: Ensure Node.js
if not exist "!NODE_DIR!\node.exe" (
    call :check_online
    if errorlevel 1 (
        echo   [Error] No internet connection. Cannot download Node.js.
        echo   Connect and try again, or run pi.cmd setup online.
        pause
        exit /b 1
    )
    call :download_node
    if errorlevel 1 ( echo   [Error] Failed to download Node.js. & pause & exit /b 1 )
)

:: Ensure pi
call :resolve_pi_cli
if not exist "!PI_CLI!" (
    call :check_online
    if errorlevel 1 (
        echo   [Error] No internet connection and pi is not installed.
        pause
        exit /b 1
    )
    call :download_pi
    if errorlevel 1 ( echo   [Error] Failed to download pi. & pause & exit /b 1 )
    call :resolve_pi_cli
)

:: Find or download Git Bash
set "GIT_BASH_PATH="
call :find_git_bash
if not defined GIT_BASH_PATH (
    echo   Git Bash not found. Downloading Portable Git...
    call :check_online
    if errorlevel 1 (
        echo   [Error] No internet connection to download Portable Git.
        echo   Install Git for Windows: https://git-scm.com/download/win
        pause
        exit /b 1
    )
    call :download_git
    if errorlevel 1 (
        echo   [Error] Could not set up Git Bash.
        echo   Install Git for Windows: https://git-scm.com/download/win
        pause
        exit /b 1
    )
    call :find_git_bash
)

call :check_online
if errorlevel 1 (
    echo   [Offline] No internet. pi runs, but auth/API calls may fail if creds expired.
    echo.
)

:: Portable environment
set "PI_CODING_AGENT_DIR=!DATA_DIR!"
set "PI_SKIP_VERSION_CHECK=1"
set "PATH=!NODE_DIR!;!PI_DIR!\node_modules\.bin;!PATH!"
if exist "!GIT_DIR!\cmd" set "PATH=!GIT_DIR!\cmd;!PATH!"
if exist "!GIT_DIR!\bin" set "PATH=!GIT_DIR!\bin;!PATH!"

:: Launch (first arg may be a folder -> drag-and-drop)
if /i "%~1"=="update" goto :cmd_run
if /i "%~1"=="install" goto :cmd_run
if /i "%~1"=="uninstall" goto :cmd_run
if /i "%~1"=="remove" goto :cmd_run
if /i "%~1"=="list" goto :cmd_run
if /i "%~1"=="config" goto :cmd_run
if /i "%~1"=="auth" goto :cmd_run
if /i "%~1"=="mcp" goto :cmd_run
if "%~1" neq "" (
    pushd "%~1" 2>nul && (
        "!NODE_DIR!\node.exe" "!PI_CLI!"
        set "LAUNCH_RC=!ERRORLEVEL!"
        popd
        exit /b !LAUNCH_RC!
    )
)
:cmd_run
"!NODE_DIR!\node.exe" "!PI_CLI!" %*
exit /b !errorlevel!


:: ============================================================
::  Functions
:: ============================================================

:check_online
curl.exe -sS --head --connect-timeout 5 "https://nodejs.org" >nul 2>&1
exit /b !errorlevel!


:download_node
set "PLATFORM=win-x64"
if /i "!PROCESSOR_ARCHITECTURE!"=="ARM64" set "PLATFORM=win-arm64"

echo   Fetching latest Node.js v22 release info...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; $s=(Invoke-WebRequest -Uri '!NODE_DIST!/SHASUMS256.txt' -UseBasicParsing).Content -split \"`n\"; $line=$s | Where-Object { $_ -match 'node-v[0-9.]+-!PLATFORM!\.zip$' } | Select-Object -First 1; $p=$line -split '\s+',2; $hash=$p[0]; $name=$p[1].Trim(); Write-Output \"$hash|$name\"" > "!TMP_DIR!\node-info.txt"
set /p NODEINFO=<"!TMP_DIR!\node-info.txt"
del "!TMP_DIR!\node-info.txt" >nul 2>&1
if "!NODEINFO!"=="" (
    echo   [Error] No Node.js archive found for !PLATFORM!.
    exit /b 1
)
for /f "tokens=1,2 delims=|" %%a in ("!NODEINFO!") do (
    set "EXPECTED=%%a"
    set "ARCHIVE_NAME=%%b"
)
for /f "tokens=2 delims=v" %%x in ("!ARCHIVE_NAME!") do set "NODE_VER_TMP=%%x"
set "NODE_VER=!NODE_VER_TMP:-win=!"
echo   Latest Node.js: v!NODE_VER! ^(!PLATFORM!^)

set "ARCHIVE=!TMP_DIR!\!ARCHIVE_NAME!"
echo   Downloading !ARCHIVE_NAME!...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; Invoke-WebRequest -Uri '!NODE_DIST!/!ARCHIVE_NAME!' -OutFile '!ARCHIVE!' -UseBasicParsing"

echo   Verifying checksum...
set "ACTUAL="
for /f "skip=1 delims=" %%h in ('certutil -hashfile "!ARCHIVE!" SHA256') do (
    if not defined ACTUAL set "ACTUAL=%%h"
)
set "ACTUAL=!ACTUAL: =!"
if /i "!ACTUAL!" neq "!EXPECTED!" (
    echo   [Error] Checksum mismatch!
    echo     Expected: !EXPECTED!
    echo     Got:      !ACTUAL!
    del "!ARCHIVE!" >nul 2>&1
    exit /b 1
)

echo   Extracting...
if exist "!TMP_DIR!\node-extract" rmdir /s /q "!TMP_DIR!\node-extract"
if exist "!NODE_DIR!" rmdir /s /q "!NODE_DIR!"
mkdir "!NODE_DIR!"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; Expand-Archive -Path '!ARCHIVE!' -DestinationPath '!TMP_DIR!\node-extract' -Force; $inner=Get-ChildItem -Path '!TMP_DIR!\node-extract' -Directory -Filter 'node-v*' | Select-Object -First 1; Copy-Item -Path (Join-Path $inner.FullName '*') -Destination '!NODE_DIR!' -Recurse -Force"
del "!ARCHIVE!" >nul 2>&1
rmdir /s /q "!TMP_DIR!\node-extract" >nul 2>&1
if not exist "!NODE_DIR!\node.exe" (
    echo   [Error] Extraction failed.
    exit /b 1
)
echo !NODE_VER!> "!NODE_DIR!\.version"
echo   Node.js v!NODE_VER! ready.
echo.
exit /b 0


:download_pi
set "PI_SPEC=!PI_PACKAGE!"
if defined PIN_VERSION (
    set "PI_SPEC=!PI_PACKAGE!@!PIN_VERSION!"
    echo   Installing pi !PIN_VERSION!...
) else (
    echo   Installing latest pi...
)
"!NODE_DIR!\node.exe" "!NODE_DIR!\node_modules\npm\bin\npm-cli.js" install -g --prefix "!PI_DIR!" --ignore-scripts --min-release-age=0 --no-fund --no-audit --loglevel=error --progress=false "!PI_SPEC!"
if errorlevel 1 exit /b 1
call :resolve_pi_pkg
set "PI_VER=?"
if exist "!PI_PKG!" call :read_pi_version
echo !PI_VER!> "!PI_DIR!\.version"
echo   pi v!PI_VER! ready.
echo.
exit /b 0


:read_pi_version
del "!TMP_DIR!\pi-version.tmp" >nul 2>&1
"!NODE_DIR!\node.exe" -e "console.log(require(process.env.PI_PKG).version)" > "!TMP_DIR!\pi-version.tmp" 2>nul
if exist "!TMP_DIR!\pi-version.tmp" set /p PI_VER=<"!TMP_DIR!\pi-version.tmp"
del "!TMP_DIR!\pi-version.tmp" >nul 2>&1
exit /b 0


:find_git_bash
if exist "!GIT_DIR!\bin\bash.exe" (
    set "GIT_BASH_PATH=!GIT_DIR!\bin\bash.exe"
    exit /b 0
)
where git.exe >nul 2>&1
if !errorlevel! equ 0 (
    for /f "delims=" %%g in ('where git.exe 2^>nul') do (
        set "_gdir=%%~dpg"
        set "_gdir=!_gdir:~0,-1!"
        for %%d in ("!_gdir!") do set "_parent=%%~dpd"
        if exist "!_parent!bin\bash.exe" (
            set "GIT_BASH_PATH=!_parent!bin\bash.exe"
            exit /b 0
        )
    )
)
for %%p in ("C:\Program Files\Git\bin\bash.exe" "C:\Program Files (x86)\Git\bin\bash.exe") do (
    if exist %%p ( set "GIT_BASH_PATH=%%~p" & exit /b 0 )
)
exit /b 1


:resolve_pi_cli
:: Windows npm installs to <prefix>\node_modules; Unix to <prefix>\lib\node_modules.
:: Set PI_CLI to the first existing path (default = node_modules).
set "PI_CLI=!PI_DIR!\node_modules\@earendil-works\pi-coding-agent\dist\cli.js"
if exist "!PI_CLI!" exit /b 0
set "PI_CLI=!PI_DIR!\lib\node_modules\@earendil-works\pi-coding-agent\dist\cli.js"
exit /b 0


:resolve_pi_pkg
set "PI_PKG=!PI_DIR!\node_modules\@earendil-works\pi-coding-agent\package.json"
if exist "!PI_PKG!" exit /b 0
set "PI_PKG=!PI_DIR!\lib\node_modules\@earendil-works\pi-coding-agent\package.json"
exit /b 0


:download_git
set "GIT_ARCH=64-bit"
if /i "!PROCESSOR_ARCHITECTURE!"=="ARM64" set "GIT_ARCH=arm64"

echo   Finding latest Portable Git...
for /f "usebackq delims=" %%u in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; $r=Invoke-RestMethod -Uri 'https://api.github.com/repos/git-for-windows/git/releases/latest' -Headers @{'User-Agent'='pi-portable'}; ($r.assets | Where-Object { $_.name -match 'PortableGit.*!GIT_ARCH!.*\.7z\.exe$' } | Select-Object -First 1).browser_download_url"`) do set "GIT_URL=%%u"
if not defined GIT_URL (
    echo   [Error] Could not find Portable Git download.
    exit /b 1
)

echo   Downloading Portable Git...
set "GIT_INSTALLER=!TMP_DIR!\PortableGit.7z.exe"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; Invoke-WebRequest -Uri '!GIT_URL!' -OutFile '!GIT_INSTALLER!' -UseBasicParsing"
if not exist "!GIT_INSTALLER!" (
    echo   [Error] Download failed.
    exit /b 1
)

echo   Extracting ^(this may take a minute^)...
"!GIT_INSTALLER!" -o"!GIT_DIR!" -y >nul 2>&1
if not exist "!GIT_DIR!\bin\bash.exe" (
    echo   [Error] Extraction failed.
    del "!GIT_INSTALLER!" >nul 2>&1
    exit /b 1
)
del "!GIT_INSTALLER!" >nul 2>&1
echo   Portable Git ready.
echo.
exit /b 0


:cmd_version
if not exist "!NODE_DIR!\node.exe" (
    echo   pi not yet installed. Run pi.cmd to install.
    exit /b 0
)
if exist "!PI_DIR!\.version" (
    set /p PV=<"!PI_DIR!\.version"
) else set "PV=?"
for /f "delims=" %%n in ('"!NODE_DIR!\node.exe" --version 2^>nul') do set "NV=%%n"
echo   Pi Portable: pi v!PV!, node !NV!
exit /b 0


:cmd_update
echo.
:: Ensure node present
if not exist "!NODE_DIR!\node.exe" (
    call :check_online
    if errorlevel 1 ( echo   [Error] No internet connection. Cannot continue. & pause & exit /b 1 )
    call :download_node
    if errorlevel 1 ( echo   [Error] Failed to download Node.js. & pause & exit /b 1 )
) else (
    set /p NODE_V=<"!NODE_DIR!\.version"
    echo   Node.js v!NODE_V! present.
)
if exist "!PI_DIR!\.version" (
    set /p OLD_VER=<"!PI_DIR!\.version"
    echo   Current pi: v!OLD_VER!
)
call :check_online
if errorlevel 1 ( echo   [Error] No internet connection. Cannot update. & pause & exit /b 1 )

set "PIN_VERSION=!UPDATE_PIN!"
set "PKG_ROOT=!PI_DIR!\node_modules\@earendil-works\pi-coding-agent"
if exist "!PKG_ROOT!" rmdir /s /q "!PKG_ROOT!" >nul 2>&1
set "PKG_ROOT2=!PI_DIR!\lib\node_modules\@earendil-works\pi-coding-agent"
if exist "!PKG_ROOT2!" rmdir /s /q "!PKG_ROOT2!" >nul 2>&1
call :download_pi
if errorlevel 1 ( echo   Update failed. & pause & exit /b 1 )
echo   Update complete!

set "UPDATE_RC=0"
if "!UPDATE_MODE!"=="all" (
    echo.
    echo   Updating extensions...
    rem Load config (optional)
    if exist "!ROOT!\config" (
        for /f "usebackq eol=# tokens=1,* delims==" %%a in ("!ROOT!\config") do (
            if not "%%b"=="" set "%%a=%%b"
        )
    )
    call :find_git_bash
    if not defined GIT_BASH_PATH (
        echo   Git Bash not found. Downloading Portable Git...
        call :download_git
        if errorlevel 1 (
            echo   [Error] Could not set up Git Bash.
            echo   Install Git for Windows: https://git-scm.com/download/win
            pause
            exit /b 1
        )
        call :find_git_bash
    )
    call :resolve_pi_cli
    set "PI_CODING_AGENT_DIR=!DATA_DIR!"
    set "PI_SKIP_VERSION_CHECK=1"
    set "PATH=!NODE_DIR!;!NODE_DIR!\node_modules\.bin;!PI_DIR!\node_modules\.bin;!PATH!"
    if exist "!GIT_DIR!\cmd" set "PATH=!GIT_DIR!\cmd;!PATH!"
    if exist "!GIT_DIR!\bin" set "PATH=!GIT_DIR!\bin;!PATH!"
    "!NODE_DIR!\node.exe" "!PI_CLI!" update --extensions !UPDATE_TRUST!
    set "UPDATE_RC=!ERRORLEVEL!"
)
pause
exit /b !UPDATE_RC!


:classify_update
set "UPDATE_MODE=forward"
set "UPDATE_PIN="
set "UPDATE_TRUST="
set "CU_ALL=0"
set "CU_EXT=0"
set "CU_SELF=0"
set "CU_HELP=0"
set "CU_FORWARD=0"
set "CU_COUNT=0"
set "CU_TARGET="
shift

:cu_loop
if "%~1"=="" goto :cu_decide
set "CU_ARG=%~1"
if "!CU_ARG!"=="--all" (
    set "CU_ALL=1"
    goto :cu_next
)
if "!CU_ARG!"=="--extensions" (
    set "CU_EXT=1"
    goto :cu_next
)
if "!CU_ARG!"=="--self" (
    set "CU_SELF=1"
    goto :cu_next
)
if "!CU_ARG!"=="--force" goto :cu_next
if "!CU_ARG!"=="--approve" (
    set "CU_TRUST=!CU_TRUST! --approve"
    goto :cu_next
)
if "!CU_ARG!"=="-a" (
    set "CU_TRUST=!CU_TRUST! -a"
    goto :cu_next
)
if "!CU_ARG!"=="--no-approve" (
    set "CU_TRUST=!CU_TRUST! --no-approve"
    goto :cu_next
)
if "!CU_ARG!"=="-na" (
    set "CU_TRUST=!CU_TRUST! -na"
    goto :cu_next
)
if "!CU_ARG!"=="--help" (
    set "CU_HELP=1"
    goto :cu_next
)
if "!CU_ARG!"=="-h" (
    set "CU_HELP=1"
    goto :cu_next
)
set "CU_FIRST=!CU_ARG:~0,1!"
if "!CU_FIRST!"=="-" (
    set "CU_FORWARD=1"
    goto :cu_next
)
set /a CU_COUNT+=1
if !CU_COUNT! equ 1 set "CU_TARGET=!CU_ARG!"
goto :cu_next

:cu_next
shift
goto :cu_loop

:cu_decide
if !CU_COUNT! gtr 1 set "CU_FORWARD=1"
if "!CU_HELP!"=="1" set "CU_FORWARD=1"
if "!CU_FORWARD!"=="1" exit /b 0
set "CU_TSELF=0"
set "CU_TVER=0"
if !CU_COUNT! equ 0 goto :cu_no_target
if "!CU_TARGET!"=="self" set "CU_TSELF=1"
if "!CU_TARGET!"=="pi" set "CU_TSELF=1"
if "!CU_TARGET!"=="latest" set "CU_TVER=1"
if "!CU_TARGET!"=="next" set "CU_TVER=1"
if "!CU_TARGET!"=="beta" set "CU_TVER=1"
if "!CU_TARGET!"=="alpha" set "CU_TVER=1"
if "!CU_TARGET!"=="rc" set "CU_TVER=1"
if "!CU_TARGET!"=="canary" set "CU_TVER=1"
if "!CU_TSELF!"=="0" if "!CU_TVER!"=="0" (
    set "CU_FIRST=!CU_TARGET:~0,1!"
    set "CU_SECOND=!CU_TARGET:~1,1!"
    if "!CU_FIRST!"=="v" set "CU_FIRST=!CU_SECOND!"
    for %%d in (0 1 2 3 4 5 6 7 8 9) do if "!CU_FIRST!"=="%%d" set "CU_TVER=1"
)
if "!CU_TSELF!"=="1" goto :cu_target_self
if "!CU_TVER!"=="1" goto :cu_target_version
set "CU_FORWARD=1"
exit /b 0

:cu_no_target
if "!CU_ALL!"=="1" goto :cu_no_all
if "!CU_EXT!"=="1" goto :cu_no_ext
goto :cu_mode_self

:cu_no_all
if "!CU_EXT!"=="1" set "CU_FORWARD=1"
if "!CU_SELF!"=="1" set "CU_FORWARD=1"
if "!CU_FORWARD!"=="1" exit /b 0
goto :cu_mode_all

:cu_no_ext
if "!CU_SELF!"=="1" goto :cu_mode_all
set "CU_FORWARD=1"
exit /b 0

:cu_target_version
if "!CU_ALL!"=="1" set "CU_FORWARD=1"
if "!CU_EXT!"=="1" set "CU_FORWARD=1"
if "!CU_SELF!"=="1" set "CU_FORWARD=1"
if "!CU_FORWARD!"=="1" exit /b 0
if "!CU_TARGET!"=="latest" goto :cu_mode_self
set "UPDATE_PIN=!CU_TARGET!"
if "!UPDATE_PIN:~0,1!"=="v" set "UPDATE_PIN=!UPDATE_PIN:~1!"
goto :cu_mode_self

:cu_target_self
if "!CU_ALL!"=="1" set "CU_FORWARD=1"
if "!CU_FORWARD!"=="1" exit /b 0
if "!CU_EXT!"=="1" goto :cu_mode_all
goto :cu_mode_self

:cu_mode_self
set "UPDATE_MODE=self"
exit /b 0

:cu_mode_all
set "UPDATE_MODE=all"
set "UPDATE_TRUST=!CU_TRUST!"
exit /b 0


:cmd_sync
:: Ensure node is available for sync.js
if not exist "!NODE_DIR!\node.exe" (
    if not exist "!NODE_DIR!" mkdir "!NODE_DIR!"
    call :check_online
    if errorlevel 1 ( echo   [Error] No internet connection. Cannot download Node.js. & pause & exit /b 1 )
    call :download_node
    if errorlevel 1 ( echo   [Error] Failed to download Node.js. & pause & exit /b 1 )
)
:: Forward remaining args (if any) to sync.js. Each arg is re-quoted so paths
:: containing spaces (e.g. --source "C:\Users\First Last\.pi\agent") survive;
:: node strips the outer quotes, so bare flags like --dry-run are unaffected.
set "SYNC_ARGS="
:sync_arg_loop
shift
if "%~1"=="" goto :sync_run
set SYNC_ARGS=!SYNC_ARGS! "%~1"
goto :sync_arg_loop
:sync_run
"!NODE_DIR!\node.exe" "!ROOT!\sync.js"!SYNC_ARGS!
exit /b !errorlevel!


:cmd_setup
echo.
echo   Pi Portable - Offline Setup
echo   ===========================
echo   Pre-downloads node + git + pi.
echo.
call :check_online
if errorlevel 1 ( echo   [Error] No internet connection. Run setup online. & pause & exit /b 1 )
if not exist "!NODE_DIR!\node.exe" (
    call :download_node
    if errorlevel 1 ( echo   [Error] Failed to download Node.js. & pause & exit /b 1 )
) else (
    set "SV=?"
    if exist "!NODE_DIR!\.version" set /p SV=<"!NODE_DIR!\.version"
    echo   Node.js v!SV! already present.
)
call :resolve_pi_cli
if not exist "!PI_CLI!" (
    call :download_pi
    if errorlevel 1 ( echo   [Error] Failed to download pi. & pause & exit /b 1 )
) else (
    set "PV=?"
    if exist "!PI_DIR!\.version" set /p PV=<"!PI_DIR!\.version"
    echo   pi v!PV! already installed.
)
if not exist "!GIT_DIR!\bin\bash.exe" (
    echo   Downloading Portable Git...
    call :download_git
    if errorlevel 1 ( echo   [Error] Failed to download Portable Git. & pause & exit /b 1 )
) else (
    echo   Portable Git already downloaded.
)
echo.
echo   Setup complete! This drive is ready to run offline.
pause
exit /b 0


:cmd_help
echo.
echo   Pi Portable
echo   ===========
echo.
echo   Run pi ^(https://pi.dev^) from a USB drive - no install.
echo.
echo   Usage:
echo     pi.cmd                  Launch pi in current directory
echo     pi.cmd [folder]         Launch in folder ^(drag-and-drop^)
echo     pi.cmd update           Reinstall the latest pi package
echo     pi.cmd update [version] Install a specific pi version
echo     pi.cmd update --extensions Update installed extensions
echo     pi.cmd update --all     Update pi and installed extensions
echo     pi.cmd update --models  Refresh model catalogs
echo     pi.cmd update ^<source^>  Update one installed extension
echo     pi.cmd setup            Pre-download node + git + pi
echo     pi.cmd sync             Copy laptop config onto this drive
echo     pi.cmd doctor          Diagnose installation
echo     pi.cmd version          Show installed versions
echo     pi.cmd --help           Show this help
echo.
echo   Structure:
echo     config                  API key / proxy settings ^(optional^)
echo     data\                   Portable pi config, auth, sessions
echo     node\                   Portable Node.js runtime
echo     pi\                     Installed pi package
echo     git\                    Portable Git ^(auto if needed^)
echo     tmp\                    Temporary files
echo.
exit /b 0


:cmd_doctor
echo.
echo   Pi Portable - Diagnostics
echo   =========================
echo.
set /a DI=0
set /a DW=0

for %%d in ("!NODE_DIR!" "!PI_DIR!" "!DATA_DIR!" "!TMP_DIR!") do (
    if exist "%%~d\" (
        echo   [OK]    Directory exists: %%~d
    ) else (
        echo   [MISS]  Directory missing: %%~d
        set /a DI+=1
    )
)

if exist "!NODE_DIR!\node.exe" (
    for /f "delims=" %%n in ('"!NODE_DIR!\node.exe" --version 2^>nul') do echo   [OK]    Node.js: %%n
) else (
    echo   [MISS]  Node.js not found in node\
    set /a DI+=1
)
call :resolve_pi_cli
if exist "!PI_CLI!" (
    if exist "!PI_DIR!\.version" ( set /p DV=<"!PI_DIR!\.version" ) else set "DV=?"
    echo   [OK]    pi: v!DV!
) else (
    echo   [MISS]  pi not installed
    set /a DI+=1
)
set "DOCTOR_GIT="
call :find_git_bash
if defined GIT_BASH_PATH (
    echo   [OK]    Git Bash found: !GIT_BASH_PATH!
) else (
    echo   [MISS]  Git Bash not found ^(run: pi.cmd setup^)
    set /a DI+=1
)
if exist "!ROOT!\config" (
    echo   [OK]    Config file present
) else (
    echo   [INFO]  No config file ^(use /login or env API key^)
)
call :check_online
if errorlevel 1 ( echo   [WARN]  offline & set /a DW+=1 ) else ( echo   [OK]    online )
echo.
if !DI! equ 0 if !DW! equ 0 ( echo   All checks passed. ) else ( if !DI! equ 0 ( echo   Critical checks passed. !DW! warning^(s^). ) else ( echo   !DI! issue^(s^), !DW! warning^(s^). ) )
echo.
pause
exit /b 0
