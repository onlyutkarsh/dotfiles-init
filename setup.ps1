# Minimal bootstrap script for Windows
# Usage: .\setup.ps1 [-Keys github,ado]   (default: prompt; Enter = all)
# One-liner: $env:DOTFILES_KEYS='github,ado'; iwr <url> | iex
param([string[]]$Keys)
$ErrorActionPreference = "Stop"

function Write-Success { param([string]$msg) Write-Host "✓ $msg" -ForegroundColor Green }
function Write-Info { param([string]$msg) Write-Host "→ $msg" -ForegroundColor Cyan }
function Write-Warn { param([string]$msg) Write-Host "⚠ $msg" -ForegroundColor Yellow }

Write-Info "Starting Windows bootstrap..."

# Install Scoop if not present
if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
    Write-Info "Installing Scoop..."
    Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force
    Invoke-RestMethod -Uri https://get.scoop.sh | Invoke-Expression
    Write-Success "Scoop installed"
} else {
    Write-Info "Scoop already installed"
}

$installedBuckets = (scoop bucket list).Name
if ($LASTEXITCODE -ne 0) {
    throw "Failed to list Scoop buckets (exit code $LASTEXITCODE)."
}
if ($installedBuckets -notcontains 'extras') {
    scoop bucket add extras
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to add the Scoop extras bucket (exit code $LASTEXITCODE)."
    }
}

# Install essential packages
Write-Info "Installing git, 1password-cli, chezmoi, and autohotkey..."
$installedApps = @((scoop list 6>$null).Name)
$missingApps = @('git', '1password-cli', 'chezmoi', 'autohotkey') | Where-Object { $installedApps -notcontains $_ }
if ($missingApps) { scoop install @missingApps }
if ($LASTEXITCODE -ne 0) {
    throw "Failed to install essential packages (exit code $LASTEXITCODE)."
}
Write-Success "Essential packages installed"

# Setup SSH directory
$sshDir = "$env:USERPROFILE\.ssh"
if (-not (Test-Path $sshDir)) {
    New-Item -Path $sshDir -ItemType Directory | Out-Null
    Write-Success "Created ~/.ssh directory"
} else {
    Write-Info "~/.ssh directory already exists"
}

$configFile = "$sshDir\config"
$existingConfig = if (Test-Path -LiteralPath $configFile) {
    [System.IO.File]::ReadAllText($configFile)
} else { '' }
$existingConfig = $existingConfig -replace '(?ms)^# BEGIN dotfiles-init 1Password\r?\n.*?^# END dotfiles-init 1Password\r?\n', ''
$blocks = [ordered]@{
    github = @'
Host github.com
    HostName github.com
    User git
    IdentityFile ~/.ssh/github.pub
    IdentitiesOnly yes

'@
    gitlab = @'
Host gitlab.com
    HostName gitlab.com
    IdentityFile ~/.ssh/gitlab.pub

'@
    ado = @'
Host ssh.dev.azure.com vs-ssh.visualstudio.com
    HostName ssh.dev.azure.com
    IdentityFile ~/.ssh/ado.pub

'@
}
if (-not $Keys -and $env:DOTFILES_KEYS) {
    $Keys = $env:DOTFILES_KEYS -split '[,\s]+' | Where-Object { $_ }
}
if (-not $Keys -and [Console]::IsInputRedirected) {
    $Keys = @($blocks.Keys)
}
if (-not $Keys) {
    $answer = Read-Host "SSH keys to configure (github, gitlab, ado; comma-separated, Enter = all)"
    $Keys = if ($answer.Trim()) { $answer -split '[,\s]+' | Where-Object { $_ } } else { @($blocks.Keys) }
}
$Keys = @($Keys | ForEach-Object { $_.ToLower() } | Select-Object -Unique)
$unknown = $Keys | Where-Object { -not $blocks.Contains($_) }
if ($unknown) {
    throw "Unknown key(s): $($unknown -join ', '). Valid: $($blocks.Keys -join ', ')"
}
$selected = ($blocks.Keys | Where-Object { $Keys -contains $_ } | ForEach-Object { $blocks[$_] }) -join ''
$agentConfig = "# BEGIN dotfiles-init 1Password`n${selected}Host *`n# END dotfiles-init 1Password"
Write-Info "Selected SSH keys: $($Keys -join ', ')"
$utf8 = New-Object System.Text.UTF8Encoding($false)
if (Test-Path -LiteralPath $configFile -PathType Container) {
    throw "$configFile is a directory. Remove or rename it, then rerun this script."
}
if (Test-Path -LiteralPath $configFile -PathType Leaf) {
    # Read-only/hidden attributes cause "Access denied" on write
    $item = Get-Item -LiteralPath $configFile -Force
    $item.Attributes = $item.Attributes -band -bnot ([System.IO.FileAttributes]::ReadOnly -bor [System.IO.FileAttributes]::Hidden)
}
$newConfig = "$agentConfig`n$existingConfig"
$currentConfig = if (Test-Path -LiteralPath $configFile) { [System.IO.File]::ReadAllText($configFile) } else { $null }
if ($currentConfig -ceq $newConfig) {
    Write-Info "SSH config already up to date"
} else {
    if ($null -ne $currentConfig) {
        Copy-Item -LiteralPath $configFile -Destination "$configFile.bak" -Force
        Write-Info "Backed up existing config to config.bak"
    }
    try {
        [System.IO.File]::WriteAllText($configFile, $newConfig, $utf8)
    } catch {
        throw "Cannot write $configFile ($($_.Exception.Message)). Close any app using it (e.g. VS Code/ssh) or fix its permissions with: icacls `"$configFile`" /grant `"$env:USERNAME`:F"
    }
}
Write-Success "Configured SSH public-key selectors to match dotfiles"

# Create .gitconfig with 1Password SSH agent configuration
Write-Info "Configuring .gitconfig for Windows SSH..."
$sshCommand = Join-Path $env:WINDIR 'System32/OpenSSH/ssh.exe'
if (-not (Test-Path -LiteralPath $sshCommand)) {
    throw "Install Windows OpenSSH Client from Optional Features, then rerun this script."
}
git config --global core.sshCommand ('"{0}"' -f ($sshCommand -replace '\\', '/'))
if ($LASTEXITCODE -ne 0) {
    throw "Failed to configure Windows OpenSSH (exit code $LASTEXITCODE)."
}

Write-Host ""
Write-Warn "Enable the SSH agent in 1Password desktop and unlock the app."
Write-Info "Register the matching public keys with your Git hosts. Private keys stay in 1Password."

$publicKeys = @($Keys | ForEach-Object { "$_.pub" })
$missingKeys = @($publicKeys | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path $sshDir $_) -PathType Leaf)
})
if ($missingKeys.Count -gt 0) {
    Write-Warn "Download these PUBLIC keys from 1Password to ${sshDir}: $($missingKeys -join ', ')"
    Read-Host "Press Enter after downloading the public keys"
}
$sshKeygen = Join-Path $env:WINDIR 'System32/OpenSSH/ssh-keygen.exe'
foreach ($publicKey in $publicKeys) {
    $keyPath = Join-Path $sshDir $publicKey
    if (-not (Test-Path -LiteralPath $keyPath -PathType Leaf)) {
        throw "Missing public key: $keyPath"
    }
    & $sshKeygen -lf $keyPath
    if ($LASTEXITCODE -ne 0) {
        throw "Invalid public key: $keyPath. Download the Public key directly from 1Password."
    }
}

Write-Info "Setting SSH permissions..."
icacls $sshDir /inheritance:r /grant:r "$($env:USERNAME):(OI)(CI)F" "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Failed to set SSH directory permissions (exit code $LASTEXITCODE)."
}
if (Test-Path $configFile) {
    icacls $configFile /inheritance:r /grant:r "$($env:USERNAME):F" "*S-1-5-18:F" "*S-1-5-32-544:F" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to set SSH config permissions (exit code $LASTEXITCODE)."
    }
    Write-Success "Set permissions for config (owner, SYSTEM, Administrators)"
}

# Initialize chezmoi
Write-Host ""
Write-Info "Ready to initialize chezmoi!"
Write-Host "Run: chezmoi init --apply git@github.com:onlyutkarsh/dotfiles.git"
Write-Host ""
Write-Success "Bootstrap complete! Chezmoi will handle the rest."
