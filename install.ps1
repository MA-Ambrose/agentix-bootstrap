# installer/install.ps1 — Single-clone bootstrap for Agentix-Library (Windows).
#
# PowerShell 7+ only — no PS 5.1 backcompat. The "Mac+Win-only-modern" stance
# from Track rules out the CRLF dance and the .cmd shim path on legacy hosts.
#
# Bootstrap shape mirrors install.sh:
#   1. Clone the registry repo to a single cache dir.
#   2. Copy the ax.exe binary from that cache onto PATH.
#   3. Run `ax sync` against the already-populated cache.
#
# Default-source deploy-key flow (private repo):
#   1st run  -> generate ~/.ssh/agentix_library_ed25519, print public key +
#               GH deploy-key URL, exit 0. User uploads (read-only is fine).
#   2nd run  -> write ~/.ssh/config Host alias 'agentix-library.github.com'
#               (idempotent, marker-fenced), clone via SSH, install ax, sync.
#   Local-path or custom -Source skips the deploy-key dance entirely.
#
# Sources:
#   -Source <url-or-path>     Override the default SSH URL or use a local path.
#   $env:AX_SOURCE            Same effect.
#   default                   git@agentix-library.github.com:FocusriteGroup/Agentix-Library.git
#
# Usage:
#   irm https://raw.githubusercontent.com/MA-Ambrose/agentix-bootstrap/main/install.ps1 | iex
#   pwsh install.ps1 [-Source <url-or-path>] [-Prefix <bin-dir>] [-NoSync]

[CmdletBinding()]
param(
    [string]$Source = $(if ($env:AX_SOURCE) { $env:AX_SOURCE } else { 'git@agentix-library.github.com:FocusriteGroup/Agentix-Library.git' }),
    [string]$Prefix = (Join-Path $HOME '.local\bin'),
    [switch]$NoSync
)

$ErrorActionPreference = 'Stop'

# Canonical default (kept in lockstep with install.sh DEFAULT_SOURCE).
$defaultSource = 'git@agentix-library.github.com:FocusriteGroup/Agentix-Library.git'

# Whether the caller (or AX_SOURCE) named a non-default source — drives whether
# ~/.agentix/config.yaml is persisted after install. Matches install.sh logic.
$sourceExplicit = ($PSBoundParameters.ContainsKey('Source')) -or (-not [string]::IsNullOrEmpty($env:AX_SOURCE))

# Deploy-key wiring (engaged only when Source == default SSH URL).
$sshKey       = Join-Path $HOME '.ssh\agentix_library_ed25519'
$sshConfig    = Join-Path $HOME '.ssh\config'
$sshAliasHost = 'agentix-library.github.com'
$markerBegin  = '# >>> agentix-library deploy key (managed by install.ps1) >>>'
$markerEnd    = '# <<< agentix-library deploy key <<<'
$repoKeysUrl  = 'https://github.com/FocusriteGroup/Agentix-Library/settings/keys/new'

# ---------- deploy-key setup (default-source path only) ----------
# Engages only when Source matches the canonical default SSH URL. Local paths
# and explicit overrides bypass — caller is asserting their own credentials.
# Not a PATH/shell-profile edit; touches only ~/.ssh/{config,key}.
if ($Source -eq $defaultSource) {
    $sshDir = Join-Path $HOME '.ssh'
    if (-not (Test-Path $sshDir)) {
        New-Item -ItemType Directory -Path $sshDir -Force | Out-Null
    }

    if (-not (Test-Path $sshKey)) {
        $hostShort = $env:COMPUTERNAME
        Write-Host "install: no deploy key found at $sshKey"
        Write-Host 'install: generating per-machine ed25519 keypair…'
        # -N "" for empty passphrase. PowerShell needs the quoted-empty form.
        & ssh-keygen -t ed25519 -f $sshKey -N '""' -C "agentix-library@$hostShort" -q
        Write-Host ''
        Write-Host 'install: deploy key generated. Upload the PUBLIC key below to GitHub:'
        Write-Host ''
        Write-Host "    $repoKeysUrl"
        Write-Host ''
        Write-Host "    Title:               any identifier (suggest: $hostShort)"
        Write-Host '    Allow write access:  LEAVE UNCHECKED (read-only is sufficient)'
        Write-Host ''
        Write-Host '------ public key (paste into the GH form) ------'
        Get-Content "$sshKey.pub"
        Write-Host '--------------------------------------------------'
        Write-Host ''
        Write-Host 'install: after uploading, re-run this installer.'
        exit 0
    }

    # Key exists — ensure ssh config host alias is wired (idempotent via marker).
    $needWrite = $true
    if (Test-Path $sshConfig) {
        if (Select-String -Path $sshConfig -Pattern ([regex]::Escape($markerBegin)) -SimpleMatch -Quiet) {
            $needWrite = $false
        }
    }
    if ($needWrite) {
        Write-Host "install: adding host alias '$sshAliasHost' to $sshConfig"
        if (-not (Test-Path $sshConfig)) {
            New-Item -ItemType File -Path $sshConfig -Force | Out-Null
        }
        $block = @"

$markerBegin
Host $sshAliasHost
  HostName github.com
  User git
  IdentityFile $sshKey
  IdentitiesOnly yes
$markerEnd
"@
        Add-Content -Path $sshConfig -Value $block
    }
}

# ---------- platform detect (windows-amd64 only for now) ----------
$arch = $env:PROCESSOR_ARCHITECTURE
switch -Wildcard ($arch) {
    'AMD64' { $goarch = 'amd64' }
    'ARM64' {
        Write-Error 'install: windows-arm64 not currently published. Open an issue if you need this.'
        exit 1
    }
    default {
        Write-Error "install: unsupported arch: $arch"
        exit 1
    }
}
$plat = "windows-$goarch"

# ---------- cache (same path ax sync uses) ----------
$cacheRoot = Join-Path $HOME '.cache\ax'
$cacheDir  = Join-Path $cacheRoot 'Agentix-Library'

New-Item -ItemType Directory -Path $cacheRoot -Force | Out-Null

if (Test-Path $Source -PathType Container) {
    Write-Host "install: using local source: $Source"
    $cacheDir = $Source
}
else {
    if (Test-Path (Join-Path $cacheDir '.git')) {
        Write-Host "install: updating cache: $cacheDir"
        & git -C $cacheDir fetch --depth 1 origin | Out-Null
        & git -C $cacheDir reset --hard origin/HEAD | Out-Null
    }
    else {
        Write-Host "install: cloning $Source -> $cacheDir"
        if (Test-Path $cacheDir) { Remove-Item -Recurse -Force $cacheDir }
        & git clone --depth 1 $Source $cacheDir | Out-Null
    }
}

# ---------- install binary ----------
$srcBin = Join-Path $cacheDir "installer\ax-binaries\$plat\ax.exe"
if (-not (Test-Path $srcBin)) {
    Write-Error "install: binary not found for $plat at $srcBin"
    exit 1
}

New-Item -ItemType Directory -Path $Prefix -Force | Out-Null
$dstBin = Join-Path $Prefix 'ax.exe'
Copy-Item -Path $srcBin -Destination $dstBin -Force
Write-Host "install: ax.exe -> $dstBin"

# ---------- persist source for future ax invocations ----------
# Only when the caller specified a non-default source; otherwise the in-binary
# defaultSourceURL matches and no config write is needed.
if ($sourceExplicit) {
    $cfgDir = Join-Path $HOME '.agentix'
    New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
    $cfgPath = Join-Path $cfgDir 'config.yaml'
    "source: $Source" | Out-File -FilePath $cfgPath -Encoding utf8 -NoNewline:$false
    Write-Host "install: persisted source -> $cfgPath"
}

# PATH check — non-mutating per Track hard rule 8.
$onPath = ($env:PATH -split ';') -contains $Prefix
if (-not $onPath) {
    Write-Host ''
    Write-Host "install: $Prefix is not on your PATH."
    Write-Host 'install: add it via the user environment editor, or in PowerShell run:'
    Write-Host ''
    Write-Host "    [Environment]::SetEnvironmentVariable('PATH', `"$Prefix;`" + [Environment]::GetEnvironmentVariable('PATH','User'), 'User')"
    Write-Host ''
}

# ---------- first sync ----------
if (-not $NoSync) {
    Write-Host 'install: running first sync'
    & $dstBin sync
    if ($LASTEXITCODE -ne 0) {
        Write-Error "install: ax sync failed; run 'ax sync' manually once configured"
        exit 1
    }
}

Write-Host 'install: done'
