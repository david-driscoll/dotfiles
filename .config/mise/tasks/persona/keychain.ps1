#!/usr/bin/env pwsh
#MISE description="Bootstrap the OS keychain (fnox keychain provider) with this machine's age private key"

$ErrorActionPreference = 'Stop'

function Get-AgeSecretFromText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    foreach ($line in ($Text -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^AGE-SECRET-KEY-1[A-Z0-9]+$') {
            return $trimmed
        }
    }
    return $null
}

$homeDir = if ($env:PERSONA_HOME) { $env:PERSONA_HOME } else { $HOME }
$fnoxConfigDir = if ($env:FNOX_CONFIG_DIR -and -not $env:FNOX_CONFIG_DIR.StartsWith('~')) {
    $env:FNOX_CONFIG_DIR
} elseif ($env:PERSONA_HOME) {
    Join-Path $homeDir '.config/fnox'
} else {
    Join-Path $HOME '.config/fnox'
}
$keychainService = if ($env:PERSONA_KEYCHAIN_SERVICE) { $env:PERSONA_KEYCHAIN_SERVICE } else { 'fnox-global' }
$keychainAccount = if ($env:PERSONA_KEYCHAIN_ACCOUNT) { $env:PERSONA_KEYCHAIN_ACCOUNT } else { 'age-key' }

$resolvedKey = $null
$sourceLabel = $null

# 1. Explicit inline env vars
foreach ($envName in @('SOPS_AGE_KEY', 'FNOX_AGE_KEY')) {
    $val = [Environment]::GetEnvironmentVariable($envName)
    $candidate = Get-AgeSecretFromText -Text $val
    if ($candidate) {
        $resolvedKey = $candidate
        $sourceLabel = "env:$envName"
        break
    }
}

# 2. Explicit key file env vars
if (-not $resolvedKey) {
    foreach ($envName in @('SOPS_AGE_KEY_FILE', 'FNOX_AGE_KEY_FILE')) {
        $path = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) {
            $candidate = Get-AgeSecretFromText -Text (Get-Content -LiteralPath $path -Raw)
            if ($candidate) {
                $resolvedKey = $candidate
                $sourceLabel = "file:$path"
                break
            }
        }
    }
}

# 3. Default user key files (never ~/.config/mise)
if (-not $resolvedKey) {
    $defaultKeyFiles = [System.Collections.Generic.List[string]]::new()
    $defaultKeyFiles.Add((Join-Path $fnoxConfigDir 'age.txt'))
    if ($IsWindows -and -not $env:PERSONA_HOME -and $env:APPDATA) {
        $defaultKeyFiles.Add((Join-Path $env:APPDATA 'sops/age/keys.txt'))
    } else {
        $defaultKeyFiles.Add((Join-Path $homeDir '.config/sops/age/keys.txt'))
    }
    foreach ($path in $defaultKeyFiles) {
        if (Test-Path -LiteralPath $path) {
            $candidate = Get-AgeSecretFromText -Text (Get-Content -LiteralPath $path -Raw)
            if ($candidate) {
                $resolvedKey = $candidate
                $sourceLabel = "file:$path"
                break
            }
        }
    }
}

# 4. External vault pull (optional PERSONA_KEY_PROVIDER + PERSONA_KEY_REF)
if (-not $resolvedKey -and $env:PERSONA_KEY_PROVIDER -and $env:PERSONA_KEY_REF) {
    $prov = $env:PERSONA_KEY_PROVIDER.Trim().ToLowerInvariant()
    $ref = $env:PERSONA_KEY_REF.Trim()
    $tmpVaultCfg = Join-Path ([IO.Path]::GetTempPath()) ("fnox-vault-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
    try {
        $providerToml = switch ($prov) {
            '1password' {
                $vaultLine = if ($env:PERSONA_OP_VAULT) { "vault = `"$($env:PERSONA_OP_VAULT)`"`n" } else { '' }
                "[providers.v]`ntype = `"1password`"`n$vaultLine"
            }
            'op' {
                $vaultLine = if ($env:PERSONA_OP_VAULT) { "vault = `"$($env:PERSONA_OP_VAULT)`"`n" } else { '' }
                "[providers.v]`ntype = `"1password`"`n$vaultLine"
            }
            'bitwarden' {
                $bwClient = if ($env:PERSONA_BW_CLIENT) { $env:PERSONA_BW_CLIENT } else { 'bw' }
                "[providers.v]`ntype = `"bitwarden`"`nbackend = `"$bwClient`"`n"
            }
            'gopass' {
                $mountLine = if ($env:PERSONA_GOPASS_MOUNT) { "mount = `"$($env:PERSONA_GOPASS_MOUNT)`"`n" } else { '' }
                "[providers.v]`ntype = `"gopass`"`n$mountLine"
            }
            default { throw "Unsupported PERSONA_KEY_PROVIDER '$prov' (expected 1password, op, bitwarden, or gopass)." }
        }
        $escapedRef = $ref.Replace('\', '\\').Replace('"', '\"')
        @"
if_missing = "error"
$providerToml
[secrets]
AGE_IDENTITY = { provider = "v", value = "$escapedRef" }
"@ | Set-Content -LiteralPath $tmpVaultCfg -Encoding utf8NoBOM
        $vaultOut = & fnox --no-daemon --non-interactive -c $tmpVaultCfg get AGE_IDENTITY 2>$null
        if ($LASTEXITCODE -eq 0) {
            $candidate = Get-AgeSecretFromText -Text ($vaultOut -join "`n")
            if ($candidate) {
                $resolvedKey = $candidate
                $sourceLabel = "vault:$prov"
            }
        }
    } finally {
        Remove-Item -LiteralPath $tmpVaultCfg -Force -ErrorAction SilentlyContinue
    }
}

$tmpKcCfg = Join-Path ([IO.Path]::GetTempPath()) ("fnox-kc-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
try {
    $escapedService = $keychainService.Replace('\', '\\').Replace('"', '\"')
    $escapedAccount = $keychainAccount.Replace('\', '\\').Replace('"', '\"')

    # 5. Check if already stored in OS keychain when no external input was given
    if (-not $resolvedKey) {
        @"
if_missing = "error"
[providers.keychain]
type = "keychain"
service = "$escapedService"
[secrets]
AGE_IDENTITY = { provider = "keychain", value = "$escapedAccount" }
"@ | Set-Content -LiteralPath $tmpKcCfg -Encoding utf8NoBOM
        $kcOut = & fnox --no-daemon -c $tmpKcCfg get AGE_IDENTITY 2>$null
        if ($LASTEXITCODE -eq 0 -and (Get-AgeSecretFromText -Text ($kcOut -join "`n"))) {
            Write-Output "[persona:keychain] OS keychain ($keychainService/$keychainAccount) already contains an age identity."
            exit 0
        }
        throw "No age private key found. Supply SOPS_AGE_KEY, FNOX_AGE_KEY, SOPS_AGE_KEY_FILE, FNOX_AGE_KEY_FILE, ~/.config/fnox/age.txt, or PERSONA_KEY_PROVIDER + PERSONA_KEY_REF."
    }

    if ($env:PERSONA_SKIP_KEYCHAIN -eq '1') {
        Write-Output "[persona:keychain] Skipping OS keychain write (PERSONA_SKIP_KEYCHAIN=1; resolved from $sourceLabel)."
        exit 0
    }

    @"
if_missing = "error"
[providers.keychain]
type = "keychain"
service = "$escapedService"
"@ | Set-Content -LiteralPath $tmpKcCfg -Encoding utf8NoBOM

    $resolvedKey | & fnox --no-daemon -c $tmpKcCfg set AGE_IDENTITY --provider keychain --key-name $keychainAccount | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to write age identity to OS keychain ($keychainService/$keychainAccount)."
    }
    Write-Output "[persona:keychain] Stored age identity in OS keychain ($keychainService/$keychainAccount) from $sourceLabel."
} finally {
    Remove-Item -LiteralPath $tmpKcCfg -Force -ErrorAction SilentlyContinue
}
