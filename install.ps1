<#
.SYNOPSIS
    Installs Git and OpenCode on Windows.

.DESCRIPTION
    Companion to install.sh (Linux/macOS). Detects architecture, prefers winget
    (built-in on Windows 10 1809+ and Windows 11), and falls back to direct
    downloads from official sources when winget is missing.

    The script is idempotent: anything already installed is skipped.

.NOTES
    Run from an unprivileged PowerShell prompt:
        powershell -ExecutionPolicy Bypass -File .\install.ps1

    -ExecutionPolicy Bypass is scoped to this single invocation; nothing
    persistent is changed about your machine's policy.
#>

[CmdletBinding()]
param(
    [switch] $AllowAdmin,
    # Pin a SHA-256 for the OpenCode CLI archive. If the GitHub API exposes a
    # 'digest' field on the asset, that is used automatically; this parameter
    # overrides it. Also overridable via $env:OPENCODE_SHA256.
    [string] $OpencodeSha256,
    # Pin a SHA-256 for the Git for Windows installer when winget is unavailable.
    # Defers to the GitHub API 'digest' if absent.
    [string] $GitSha256
)

#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ----- TLS hardening: pin to TLS 1.2+ for any download we make -----
[Net.ServicePointManager]::SecurityProtocol = `
    [Net.ServicePointManager]::SecurityProtocol -bor `
    [Net.SecurityProtocolType]::Tls12

# ----- pretty output -----
function Write-Info { param([string]$Msg) Write-Host "[install] $Msg" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Msg) Write-Host "[ ok ]    $Msg" -ForegroundColor Green }
function Write-Warn { param([string]$Msg) Write-Host "[warn]    $Msg" -ForegroundColor Yellow }
function Write-Err  { param([string]$Msg) Write-Host "[err ]    $Msg" -ForegroundColor Red }

function Invoke-Logged {
    # Run a command, echoing it first so the user can audit.
    param([Parameter(Mandatory)] [scriptblock] $Block, [string] $Label)
    if ($Label) { Write-Host "    $ $Label" -ForegroundColor DarkGray }
    & $Block
}

# ----- helpers -----
function Test-Cmd {
    param([Parameter(Mandatory)][string] $Name)
    return [bool] (Get-Command $Name -ErrorAction SilentlyContinue)
}

function Test-Admin {
    $id  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pri = [Security.Principal.WindowsPrincipal]::new($id)
    return $pri.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-Arch {
    # PROCESSOR_ARCHITEW6432 is set on a 32-bit (WOW64) process running on a
    # 64-bit OS, and reflects the *machine* architecture; PROCESSOR_ARCHITECTURE
    # in that scenario reports the process arch (x86) and would mislead us.
    $proc = $env:PROCESSOR_ARCHITEW6432
    if (-not $proc) { $proc = $env:PROCESSOR_ARCHITECTURE }
    if (-not $proc) {
        $proc = (Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop).Architecture
    }
    switch -Regex ($proc) {
        '^(AMD64|9)$'   { return 'x64'   }
        '^(ARM64|12)$'  { return 'arm64' }
        '^(x86|0)$'     { throw "32-bit Windows is not supported by OpenCode."  }
        default         { throw "Unsupported architecture: $proc" }
    }
}

function Update-SessionPath {
    # Re-read PATH from registry so newly-installed tools become visible
    # without requiring the user to open a new shell.
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts   = @($machine, $user) | Where-Object { $_ }
    $env:Path = ($parts -join ';')
}

function Get-AssetDigest {
    # GitHub returns a 'digest' field on release assets in the form 'sha256:hex'
    # for assets uploaded via the new attestation pipeline. Returns the hex
    # portion if present, otherwise $null.
    param([Parameter(Mandatory)] $Asset)
    $d = $Asset.PSObject.Properties['digest']
    if (-not $d -or -not $d.Value) { return $null }
    if ($d.Value -match '^sha256:([0-9a-fA-F]{64})$') { return $Matches[1] }
    return $null
}

function Invoke-SafeDownload {
    param(
        [Parameter(Mandatory)][string] $Uri,
        [Parameter(Mandatory)][string] $OutFile,
        [string] $ExpectedSha256,
        [switch] $RequireChecksum
    )
    if ($Uri -notmatch '^https://') {
        throw "Refusing to download from non-HTTPS URL: $Uri"
    }
    if ($RequireChecksum -and -not $ExpectedSha256) {
        throw "Refusing to download $Uri without a pinned SHA-256."
    }
    Write-Info "Downloading $Uri"
    Write-Info "  -> $OutFile"
    Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing `
        -UserAgent 'opencode-bootstrap/1.0' -ErrorAction Stop

    $actual = (Get-FileHash -Algorithm SHA256 -Path $OutFile).Hash.ToLowerInvariant()
    if ($ExpectedSha256) {
        $want = $ExpectedSha256.ToLowerInvariant()
        if ($actual -ne $want) {
            Remove-Item -Force $OutFile -ErrorAction SilentlyContinue
            throw "Checksum mismatch for $OutFile`n  expected: $want`n  actual:   $actual"
        }
        Write-Info "Checksum OK (sha256 $want)"
    } else {
        Write-Warn "No pinned checksum for $Uri — proceeding with logged hash only."
        Write-Info "sha256: $actual"
    }
}

# ----- Git installer -----

function Install-GitViaWinget {
    Write-Info "Installing Git via winget..."
    Invoke-Logged -Label 'winget install --id Git.Git -e --silent ...' {
        winget install --id Git.Git --exact --source winget `
            --accept-source-agreements --accept-package-agreements --silent
    }
    if ($LASTEXITCODE -ne 0) {
        throw "winget failed with exit code $LASTEXITCODE."
    }
}

function Install-GitFromInstaller {
    Write-Info "Resolving latest Git for Windows release from GitHub..."
    $api = 'https://api.github.com/repos/git-for-windows/git/releases/latest'
    $rel = Invoke-RestMethod -Uri $api -UseBasicParsing `
        -Headers @{ 'User-Agent' = 'opencode-bootstrap/1.0' } -ErrorAction Stop

    $arch = Get-Arch
    $pattern = if ($arch -eq 'arm64') { '^Git-.*-arm64\.exe$' } else { '^Git-.*-64-bit\.exe$' }
    $asset = $rel.assets | Where-Object { $_.name -match $pattern } | Select-Object -First 1
    if (-not $asset) { throw "No Git asset matching '$pattern' in release $($rel.tag_name)." }

    $tmp = Join-Path $env:TEMP $asset.name
    $expected = if ($GitSha256) { $GitSha256 } else { Get-AssetDigest $asset }
    try {
        Invoke-SafeDownload -Uri $asset.browser_download_url -OutFile $tmp -ExpectedSha256 $expected
        Write-Info "Running silent install (no UI, no reboot)..."
        $installerArgs = @('/VERYSILENT','/NORESTART','/NOCANCEL','/SUPPRESSMSGBOXES','/SP-',
                           '/COMPONENTS=icons,ext\reg\shellhere,assoc,assoc_sh')
        $p = Start-Process -FilePath $tmp -ArgumentList $installerArgs -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "Git installer exited with code $($p.ExitCode)." }
    } finally {
        Remove-Item -Force $tmp -ErrorAction SilentlyContinue
    }
}

function Install-Git {
    if (Test-Cmd 'git') {
        Write-Ok "Git already installed: $(& git --version)"
        return
    }

    if (Test-Cmd 'winget') {
        Install-GitViaWinget
    } else {
        Write-Warn "winget not found. Falling back to direct download from git-for-windows GitHub releases."
        Install-GitFromInstaller
    }

    Update-SessionPath
    if (Test-Cmd 'git') {
        Write-Ok "Installed: $(& git --version)"
    } else {
        Write-Warn "Git was installed but is not on PATH for this session. Open a new terminal."
    }
}

# ----- OpenCode installer -----

function Install-OpenCode {
    if (Test-Cmd 'opencode') {
        $ver = try { & opencode --version 2>$null } catch { 'version unknown' }
        Write-Ok "OpenCode already installed: $ver"
        return
    }

    Write-Info "Resolving latest OpenCode release from GitHub..."
    $api = 'https://api.github.com/repos/anomalyco/opencode/releases/latest'
    $rel = Invoke-RestMethod -Uri $api -UseBasicParsing `
        -Headers @{ 'User-Agent' = 'opencode-bootstrap/1.0' } -ErrorAction Stop

    $arch = Get-Arch
    # Try the canonical CLI asset first, then fall back to the -baseline variant
    # if the canonical one is missing from a future release. Both are CLI builds;
    # the desktop app lives under 'opencode-desktop-*' and is intentionally skipped.
    $candidates = @("opencode-windows-$arch.zip", "opencode-windows-$arch-baseline.zip")
    $asset = $null
    foreach ($name in $candidates) {
        $asset = $rel.assets | Where-Object { $_.name -eq $name } | Select-Object -First 1
        if ($asset) {
            if ($name -ne $candidates[0]) {
                Write-Warn "Canonical '$($candidates[0])' missing from release $($rel.tag_name); using '$name'."
            }
            break
        }
    }
    if (-not $asset) {
        throw "No CLI asset found in OpenCode release $($rel.tag_name). Tried: $($candidates -join ', ')"
    }

    $installRoot = Join-Path $env:USERPROFILE '.opencode'
    $installBin  = Join-Path $installRoot   'bin'
    if (-not (Test-Path $installBin)) {
        New-Item -ItemType Directory -Path $installBin -Force | Out-Null
    }

    $tmpZip = Join-Path $env:TEMP $asset.name
    $expected = if ($OpencodeSha256) { $OpencodeSha256 }
                elseif ($env:OPENCODE_SHA256) { $env:OPENCODE_SHA256 }
                else { Get-AssetDigest $asset }
    try {
        Invoke-SafeDownload -Uri $asset.browser_download_url -OutFile $tmpZip -ExpectedSha256 $expected

        Write-Info "Extracting to $installBin"
        # -Force overwrites any prior install of the same files in this dir.
        Expand-Archive -Path $tmpZip -DestinationPath $installBin -Force
    } finally {
        Remove-Item -Force $tmpZip -ErrorAction SilentlyContinue
    }

    # Persist install dir on the user's PATH (idempotently).
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $entries  = if ($userPath) { $userPath -split ';' } else { @() }
    if ($entries -notcontains $installBin) {
        Write-Info "Adding $installBin to user PATH"
        $newPath = if ($userPath) { "$userPath;$installBin" } else { $installBin }
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    }
    Update-SessionPath

    if (Test-Cmd 'opencode') {
        $ver = try { & opencode --version 2>$null } catch { 'version unknown' }
        Write-Ok "Installed: opencode $($rel.tag_name) ($ver)"
    } else {
        Write-Warn "OpenCode extracted to $installBin but not visible in this shell. Open a new terminal."
    }
}

# ----- main -----

function Main {
    if ((Test-Admin) -and -not $AllowAdmin) {
        Write-Warn "You are running as Administrator. Elevation is not required for these installs."
        Write-Warn "Re-run from a normal PowerShell window, or pass -AllowAdmin to continue."
        exit 1
    }

    $os = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue)
    if ($os) {
        Write-Info "OS:   $($os.Caption) ($($os.Version))"
    } else {
        Write-Info "OS:   Windows"
    }
    Write-Info "Arch: $(Get-Arch)"

    Install-Git
    Install-OpenCode

    Write-Ok "All done. If 'git' or 'opencode' isn't found, open a new terminal."
}

try {
    Main
} catch {
    Write-Err $_.Exception.Message
    exit 1
}
