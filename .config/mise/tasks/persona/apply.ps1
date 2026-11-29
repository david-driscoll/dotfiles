#!/usr/bin/env pwsh
#MISE description="Decrypt personas/<PERSONA>.yaml with SOPS and configure git, SSH, fnox, and mise layers for this machine"

$ErrorActionPreference = 'Stop'

function ConvertTo-TomlString {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n')
    return "`"$escaped`""
}

function ConvertTo-TomlValue {
    param($Value)
    if ($Value -is [bool]) {
        return $(if ($Value) { 'true' } else { 'false' })
    }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double]) {
        return "$Value"
    }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        $items = foreach ($item in $Value) { ConvertTo-TomlValue -Value $item }
        return '[' + ($items -join ', ') + ']'
    }
    return ConvertTo-TomlString -Value ([string]$Value)
}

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

$personaName = if ($env:PERSONA) { $env:PERSONA.Trim() } else { '' }
if ([string]::IsNullOrWhiteSpace($personaName)) {
    throw 'PERSONA environment variable is required (e.g. PERSONA=neo mise bootstrap --yes).'
}
if ($personaName -notmatch '^[a-z0-9][a-z0-9-]*$') {
    throw "Invalid PERSONA name '$personaName'. Use lowercase alphanumeric/hyphen names (e.g. neo, commander-lock)."
}

$adminKey = if ($env:PERSONA_ADMIN_AGE_KEY) {
    $env:PERSONA_ADMIN_AGE_KEY.Trim()
} else {
    'age150z0s36kl9vud8728c5e4zqq6nmyywekk76rwvjclcsfc8mrxuuqr0qfg6'
}

$isSyntheticHome = -not [string]::IsNullOrWhiteSpace($env:PERSONA_HOME)
$homeDir = if ($isSyntheticHome) { $env:PERSONA_HOME } else { $HOME }
$dotfilesDir = if ($env:PERSONA_DOTFILES_DIR) { $env:PERSONA_DOTFILES_DIR } else { Join-Path $homeDir 'dotfiles' }
$miseConfigDir = if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $homeDir '.config/mise' }
$fnoxConfigDir = if ($env:FNOX_CONFIG_DIR -and -not $env:FNOX_CONFIG_DIR.StartsWith('~')) {
    $env:FNOX_CONFIG_DIR
} else {
    Join-Path $homeDir '.config/fnox'
}
$keychainService = if ($env:PERSONA_KEYCHAIN_SERVICE) { $env:PERSONA_KEYCHAIN_SERVICE } else { 'fnox-global' }
$keychainAccount = if ($env:PERSONA_KEYCHAIN_ACCOUNT) { $env:PERSONA_KEYCHAIN_ACCOUNT } else { 'age-key' }

$platform = if ($env:PERSONA_OS_OVERRIDE) {
    $env:PERSONA_OS_OVERRIDE.Trim().ToLowerInvariant()
} elseif ($IsMacOS) {
    'macos'
} elseif ($IsWindows) {
    'windows'
} elseif ((Test-Path -LiteralPath '/proc/version') -and ((Get-Content -LiteralPath '/proc/version' -Raw) -match 'microsoft')) {
    'wsl'
} else {
    'linux'
}
if ($platform -notin @('macos', 'linux', 'wsl', 'windows')) {
    throw "Unsupported platform '$platform' (expected macos, linux, wsl, or windows)."
}

$personaFile = Join-Path (Join-Path $dotfilesDir 'personas') "$personaName.yaml"
if (-not (Test-Path -LiteralPath $personaFile)) {
    throw "Persona file not found: $personaFile"
}

# 1. Verify SOPS recipient metadata before decryption
$sopsAgeJson = & yq -o=json '.sops.age // []' $personaFile
if ($LASTEXITCODE -ne 0) {
    throw "Failed to inspect SOPS metadata in $personaFile"
}
$sopsAgeEntries = @($sopsAgeJson | ConvertFrom-Json)
$sopsRecipients = @($sopsAgeEntries | ForEach-Object { $_.recipient } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
if ($sopsRecipients.Count -eq 0) {
    throw "$personaFile is not SOPS+age encrypted (no sops.age recipients found)."
}
if ($sopsRecipients -notcontains $adminKey) {
    throw "Recipient policy violation in ${personaFile}: admin age key ($adminKey) must be an authorized recipient."
}
if ($personaName -eq 'neo') {
    $unauthorized = @($sopsRecipients | Where-Object { $_ -ne $adminKey })
    if ($unauthorized.Count -gt 0) {
        throw "Recipient policy violation in ${personaFile}: neo may only authorize the admin key, found extra recipient(s): $($unauthorized -join ', ')"
    }
}

# 2. Resolve age private key (never inside ~/.config/mise)
$ageSecretKey = $null
$keyFromKeychain = $false

foreach ($envName in @('SOPS_AGE_KEY', 'FNOX_AGE_KEY')) {
    $candidate = Get-AgeSecretFromText -Text ([Environment]::GetEnvironmentVariable($envName))
    if ($candidate) {
        $ageSecretKey = $candidate
        break
    }
}
if (-not $ageSecretKey) {
    foreach ($envName in @('SOPS_AGE_KEY_FILE', 'FNOX_AGE_KEY_FILE')) {
        $path = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) {
            $candidate = Get-AgeSecretFromText -Text (Get-Content -LiteralPath $path -Raw)
            if ($candidate) {
                $ageSecretKey = $candidate
                break
            }
        }
    }
}
if (-not $ageSecretKey) {
    $defaultKeyFiles = [System.Collections.Generic.List[string]]::new()
    $defaultKeyFiles.Add((Join-Path $fnoxConfigDir 'age.txt'))
    if ($IsWindows -and -not $isSyntheticHome -and $env:APPDATA) {
        $defaultKeyFiles.Add((Join-Path $env:APPDATA 'sops/age/keys.txt'))
    } else {
        $defaultKeyFiles.Add((Join-Path $homeDir '.config/sops/age/keys.txt'))
    }
    foreach ($path in $defaultKeyFiles) {
        if (Test-Path -LiteralPath $path) {
            $candidate = Get-AgeSecretFromText -Text (Get-Content -LiteralPath $path -Raw)
            if ($candidate) {
                $ageSecretKey = $candidate
                break
            }
        }
    }
}
if (-not $ageSecretKey -and $env:PERSONA_SKIP_KEYCHAIN -ne '1') {
    $tmpKcRead = Join-Path ([IO.Path]::GetTempPath()) ("fnox-kc-read-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
    try {
        @"
if_missing = "error"
[providers.keychain]
type = "keychain"
service = $(ConvertTo-TomlString -Value $keychainService)
[secrets]
AGE_IDENTITY = { provider = "keychain", value = $(ConvertTo-TomlString -Value $keychainAccount) }
"@ | Set-Content -LiteralPath $tmpKcRead -Encoding utf8NoBOM
        $kcVal = & fnox --no-daemon -c $tmpKcRead get AGE_IDENTITY 2>$null
        if ($LASTEXITCODE -eq 0) {
            $candidate = Get-AgeSecretFromText -Text ($kcVal -join "`n")
            if ($candidate) {
                $ageSecretKey = $candidate
                $keyFromKeychain = $true
            }
        }
    } finally {
        Remove-Item -LiteralPath $tmpKcRead -Force -ErrorAction SilentlyContinue
    }
}
if (-not $ageSecretKey -and $env:PERSONA_KEY_PROVIDER -and $env:PERSONA_KEY_REF) {
    $prov = $env:PERSONA_KEY_PROVIDER.Trim().ToLowerInvariant()
    $ref = $env:PERSONA_KEY_REF.Trim()
    $tmpVaultCfg = Join-Path ([IO.Path]::GetTempPath()) ("fnox-vault-read-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
    try {
        $providerToml = switch ($prov) {
            '1password' {
                $vaultLine = if ($env:PERSONA_OP_VAULT) { "vault = $(ConvertTo-TomlString -Value $env:PERSONA_OP_VAULT)`n" } else { '' }
                "[providers.v]`ntype = `"1password`"`n$vaultLine"
            }
            'op' {
                $vaultLine = if ($env:PERSONA_OP_VAULT) { "vault = $(ConvertTo-TomlString -Value $env:PERSONA_OP_VAULT)`n" } else { '' }
                "[providers.v]`ntype = `"1password`"`n$vaultLine"
            }
            'bitwarden' {
                $bwClient = if ($env:PERSONA_BW_CLIENT) { $env:PERSONA_BW_CLIENT } else { 'bw' }
                "[providers.v]`ntype = `"bitwarden`"`nbackend = $(ConvertTo-TomlString -Value $bwClient)`n"
            }
            'gopass' {
                $mountLine = if ($env:PERSONA_GOPASS_MOUNT) { "mount = $(ConvertTo-TomlString -Value $env:PERSONA_GOPASS_MOUNT)`n" } else { '' }
                "[providers.v]`ntype = `"gopass`"`n$mountLine"
            }
            default { throw "Unsupported PERSONA_KEY_PROVIDER '$prov'." }
        }
        @"
if_missing = "error"
$providerToml
[secrets]
AGE_IDENTITY = { provider = "v", value = $(ConvertTo-TomlString -Value $ref) }
"@ | Set-Content -LiteralPath $tmpVaultCfg -Encoding utf8NoBOM
        $vaultVal = & fnox --no-daemon --non-interactive -c $tmpVaultCfg get AGE_IDENTITY 2>$null
        if ($LASTEXITCODE -eq 0) {
            $candidate = Get-AgeSecretFromText -Text ($vaultVal -join "`n")
            if ($candidate) {
                $ageSecretKey = $candidate
            }
        }
    } finally {
        Remove-Item -LiteralPath $tmpVaultCfg -Force -ErrorAction SilentlyContinue
    }
}
if (-not $ageSecretKey) {
    throw "No age private key found to decrypt $personaFile. Provide SOPS_AGE_KEY, FNOX_AGE_KEY, SOPS_AGE_KEY_FILE, FNOX_AGE_KEY_FILE, ~/.config/fnox/age.txt, OS keychain ($keychainService/$keychainAccount), or PERSONA_KEY_PROVIDER + PERSONA_KEY_REF."
}

# 3. Decrypt persona YAML in memory with SOPS
$prevSopsKey = [Environment]::GetEnvironmentVariable('SOPS_AGE_KEY')
$prevSopsKeyFile = [Environment]::GetEnvironmentVariable('SOPS_AGE_KEY_FILE')
try {
    $env:SOPS_AGE_KEY = $ageSecretKey
    Remove-Item Env:\SOPS_AGE_KEY_FILE -ErrorAction SilentlyContinue
    $decryptedYaml = & sops -d $personaFile
    if ($LASTEXITCODE -ne 0) {
        throw "sops decryption failed for $personaFile (exit code $LASTEXITCODE)."
    }
    $personaJson = ($decryptedYaml -join "`n") | & yq -o=json -
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to parse decrypted YAML for $personaFile."
    }
    $persona = $personaJson | ConvertFrom-Json
} finally {
    if ($null -ne $prevSopsKey) { $env:SOPS_AGE_KEY = $prevSopsKey } else { Remove-Item Env:\SOPS_AGE_KEY -ErrorAction SilentlyContinue }
    if ($null -ne $prevSopsKeyFile) { $env:SOPS_AGE_KEY_FILE = $prevSopsKeyFile } else { Remove-Item Env:\SOPS_AGE_KEY_FILE -ErrorAction SilentlyContinue }
}

# 4. Validate persona schema & strict recipient boundary
$backend = [string]$persona.secret_backend
if ($backend -notin @('1password', 'bitwarden', 'gopass', 'local')) {
    throw "Invalid secret_backend '$backend' in $personaFile (expected 1password, bitwarden, gopass, or local)."
}
if ([string]::IsNullOrWhiteSpace([string]$persona.git.name) -or [string]::IsNullOrWhiteSpace([string]$persona.git.email)) {
    throw "Persona $personaFile must define git.name and git.email."
}
$sshKeys = @($persona.ssh.keys | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.public_key) })
if ($sshKeys.Count -lt 1) {
    throw "Persona $personaFile must define at least one entry in ssh.keys."
}
$personaAgeKeys = @($persona.age.public_keys | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
if ($personaAgeKeys.Count -lt 1) {
    throw "Persona $personaFile must define at least one public key in age.public_keys."
}
$allowedRecipients = @($adminKey) + $personaAgeKeys
$extraRecipients = @($sopsRecipients | Where-Object { $_ -notin $allowedRecipients })
if ($extraRecipients.Count -gt 0) {
    throw "Recipient policy violation in ${personaFile}: unauthorized SOPS recipient(s): $($extraRecipients -join ', ')"
}

# 5. Bootstrap OS keychain with the verified age private key
$keychainReady = $keyFromKeychain
if ($env:PERSONA_SKIP_KEYCHAIN -ne '1' -and -not $keychainReady) {
    $tmpKcWrite = Join-Path ([IO.Path]::GetTempPath()) ("fnox-kc-write-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
    try {
        @"
if_missing = "error"
[providers.keychain]
type = "keychain"
service = $(ConvertTo-TomlString -Value $keychainService)
"@ | Set-Content -LiteralPath $tmpKcWrite -Encoding utf8NoBOM
        $ageSecretKey | & fnox --no-daemon -c $tmpKcWrite set AGE_IDENTITY --provider keychain --key-name $keychainAccount 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $keychainReady = $true
        } else {
            Write-Warning "[persona:apply] OS keychain ($keychainService/$keychainAccount) unavailable; falling back to file-based age identity."
        }
    } catch {
        Write-Warning "[persona:apply] OS keychain bootstrap skipped: $($_.Exception.Message)"
    } finally {
        Remove-Item -LiteralPath $tmpKcWrite -Force -ErrorAction SilentlyContinue
    }
}

# 6. Write ~/.gitconfig.machine
$signingKey = [string]$persona.git.signing_key
if ([string]::IsNullOrWhiteSpace($signingKey)) {
    $firstSigning = $sshKeys | Where-Object { $_.signing -eq $true } | Select-Object -First 1
    if ($firstSigning) { $signingKey = [string]$firstSigning.public_key } else { $signingKey = [string]$sshKeys[0].public_key }
}
$gitLines = [System.Collections.Generic.List[string]]::new()
$gitLines.Add("# Generated by mise persona:apply ($personaName) — do not edit by hand.")
$gitLines.Add("# Update personas/$personaName.yaml with sops and re-run mise run persona:apply.")
$gitLines.Add('[user]')
$gitLines.Add("`tname = $($persona.git.name)")
$gitLines.Add("`temail = $($persona.git.email)")
if (-not [string]::IsNullOrWhiteSpace($signingKey)) {
    $gitLines.Add("`tsigningkey = $signingKey")
}
if ($persona.git.PSObject.Properties['extra'] -and $persona.git.extra) {
    foreach ($sectionProp in $persona.git.extra.PSObject.Properties) {
        $gitLines.Add('')
        $gitLines.Add("[$($sectionProp.Name)]")
        foreach ($kvProp in $sectionProp.Value.PSObject.Properties) {
            $val = if ($kvProp.Value -is [bool]) {
                if ($kvProp.Value) { 'true' } else { 'false' }
            } else {
                [string]$kvProp.Value
            }
            $gitLines.Add("`t$($kvProp.Name) = $val")
        }
    }
}
$gitMachinePath = Join-Path $homeDir '.gitconfig.machine'
Set-Content -LiteralPath $gitMachinePath -Value (($gitLines -join "`n") + "`n") -Encoding utf8NoBOM

# 7. Write ~/.ssh/allowed_signers and ~/.ssh/authorized_keys
$sshDir = Join-Path $homeDir '.ssh'
New-Item -ItemType Directory -Path $sshDir -Force | Out-Null

$allowedSigners = [System.Collections.Generic.List[string]]::new()
$authorizedKeys = [System.Collections.Generic.List[string]]::new()
foreach ($key in $sshKeys) {
    $pubKey = ([string]$key.public_key).Trim()
    if ($key.PSObject.Properties['signing'] -and $key.signing -eq $true) {
        $signerEmail = if ($key.PSObject.Properties['email'] -and -not [string]::IsNullOrWhiteSpace([string]$key.email)) {
            ([string]$key.email).Trim()
        } else {
            ([string]$persona.git.email).Trim()
        }
        $allowedSigners.Add("$signerEmail $pubKey")
    }
    $isAuthorized = -not ($key.PSObject.Properties['authorized'] -and $key.authorized -eq $false)
    if ($isAuthorized) {
        $authorizedKeys.Add($pubKey)
    }
}
if ($allowedSigners.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($signingKey)) {
    $allowedSigners.Add("$(([string]$persona.git.email).Trim()) $($signingKey.Trim())")
}

$allowedSignersPath = Join-Path $sshDir 'allowed_signers'
$authorizedKeysPath = Join-Path $sshDir 'authorized_keys'
Set-Content -LiteralPath $allowedSignersPath -Value (($allowedSigners -join "`n") + "`n") -Encoding utf8NoBOM
Set-Content -LiteralPath $authorizedKeysPath -Value (($authorizedKeys -join "`n") + "`n") -Encoding utf8NoBOM

# 8. Determine SSH agent socket & write ~/.ssh/config.persona
$homeExpr = if ($isSyntheticHome) { $homeDir.Replace('\', '/') } else { '{' + '{env.HOME}' + '}' }
$homeTilde = if ($isSyntheticHome) { $homeDir.Replace('\', '/') } else { '~' }

$sshAuthSockMise = $null
$sshAuthSockLiteral = $null
$identityAgent = $null
$wslRelay = $false

switch ($backend) {
    '1password' {
        switch ($platform) {
            'macos' {
                $sshAuthSockMise = "$homeExpr/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
                $sshAuthSockLiteral = "$($homeDir.Replace('\', '/'))/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
                $identityAgent = "$homeTilde/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
            }
            'linux' {
                $sshAuthSockMise = "$homeExpr/.1password/agent.sock"
                $sshAuthSockLiteral = "$($homeDir.Replace('\', '/'))/.1password/agent.sock"
                $identityAgent = "$homeTilde/.1password/agent.sock"
            }
            'wsl' {
                $sshAuthSockMise = "$homeExpr/.ssh/agent.sock"
                $sshAuthSockLiteral = "$($homeDir.Replace('\', '/'))/.ssh/agent.sock"
                $identityAgent = "$homeTilde/.ssh/agent.sock"
                $wslRelay = $true
            }
            'windows' {
                $sshAuthSockMise = '\\.\pipe\openssh-ssh-agent'
                $sshAuthSockLiteral = '\\.\pipe\openssh-ssh-agent'
            }
        }
    }
    'bitwarden' {
        switch ($platform) {
            'macos' {
                $sshAuthSockMise = "$homeExpr/.bitwarden-ssh-agent.sock"
                $sshAuthSockLiteral = "$($homeDir.Replace('\', '/'))/.bitwarden-ssh-agent.sock"
                $identityAgent = "$homeTilde/.bitwarden-ssh-agent.sock"
            }
            'linux' {
                $sshAuthSockMise = "$homeExpr/.bitwarden-ssh-agent.sock"
                $sshAuthSockLiteral = "$($homeDir.Replace('\', '/'))/.bitwarden-ssh-agent.sock"
                $identityAgent = "$homeTilde/.bitwarden-ssh-agent.sock"
            }
            'wsl' {
                $sshAuthSockMise = "$homeExpr/.ssh/agent.sock"
                $sshAuthSockLiteral = "$($homeDir.Replace('\', '/'))/.ssh/agent.sock"
                $identityAgent = "$homeTilde/.ssh/agent.sock"
                $wslRelay = $true
            }
            'windows' {
                $sshAuthSockMise = '\\.\pipe\openssh-ssh-agent'
                $sshAuthSockLiteral = '\\.\pipe\openssh-ssh-agent'
            }
        }
    }
    default {
        # gopass / local: native ssh-agent (no vault SSH_AUTH_SOCK override)
    }
}

$sshConfigLines = [System.Collections.Generic.List[string]]::new()
$sshConfigLines.Add("# Generated by mise persona:apply ($personaName / $backend / $platform) — do not edit by hand.")
if ($backend -eq '1password') {
    $sshConfigLines.Add("Include $homeTilde/.ssh/1Password/config")
}

$globalIdentityFiles = [System.Collections.Generic.List[string]]::new()
foreach ($key in $sshKeys) {
    $hasHosts = ($key.PSObject.Properties['hosts'] -and @($key.hosts).Count -gt 0)
    $idFile = if ($key.PSObject.Properties['identity_file'] -and -not [string]::IsNullOrWhiteSpace([string]$key.identity_file)) {
        ([string]$key.identity_file).Trim()
    } else {
        $null
    }
    if ($hasHosts) {
        $sshConfigLines.Add('')
        $sshConfigLines.Add("Host $((@($key.hosts) | ForEach-Object { [string]$_ }) -join ' ')")
        if ($key.PSObject.Properties['hostname'] -and -not [string]::IsNullOrWhiteSpace([string]$key.hostname)) {
            $sshConfigLines.Add("  HostName $($key.hostname)")
        }
        if ($key.PSObject.Properties['user'] -and -not [string]::IsNullOrWhiteSpace([string]$key.user)) {
            $sshConfigLines.Add("  User $($key.user)")
        }
        if ($key.PSObject.Properties['port'] -and $key.port) {
            $sshConfigLines.Add("  Port $($key.port)")
        }
        if ($idFile) {
            $sshConfigLines.Add("  IdentityFile $idFile")
            $idOnly = -not ($key.PSObject.Properties['identities_only'] -and $key.identities_only -eq $false)
            if ($idOnly) {
                $sshConfigLines.Add('  IdentitiesOnly yes')
            }
        }
    } elseif ($idFile) {
        $globalIdentityFiles.Add($idFile)
    }
}

$sshConfigLines.Add('')
$sshConfigLines.Add('Host *')
if ($identityAgent) {
    $sshConfigLines.Add("  IdentityAgent `"$identityAgent`"")
} elseif ($backend -in @('gopass', 'local')) {
    $sshConfigLines.Add('  AddKeysToAgent yes')
    if ($platform -eq 'macos') {
        $sshConfigLines.Add('  IgnoreUnknown UseKeychain')
        $sshConfigLines.Add('  UseKeychain yes')
    }
    foreach ($idFile in $globalIdentityFiles) {
        $sshConfigLines.Add("  IdentityFile $idFile")
    }
} elseif ($platform -eq 'windows' -and $backend -in @('1password', 'bitwarden')) {
    $sshConfigLines.Add('  # Windows OpenSSH uses the native named pipe agent (\\.\pipe\openssh-ssh-agent).')
}

if ($persona.ssh.PSObject.Properties['extra_config'] -and -not [string]::IsNullOrWhiteSpace([string]$persona.ssh.extra_config)) {
    $sshConfigLines.Add('')
    $sshConfigLines.Add(([string]$persona.ssh.extra_config).TrimEnd())
}

$sshPersonaConfigPath = Join-Path $sshDir 'config.persona'
Set-Content -LiteralPath $sshPersonaConfigPath -Value (($sshConfigLines -join "`n") + "`n") -Encoding utf8NoBOM

if (-not $IsWindows) {
    & chmod 700 $sshDir
    & chmod 600 $authorizedKeysPath $sshPersonaConfigPath
}

# 9. Generate ~/.config/1Password/ssh/agent.toml for 1password backend
if ($backend -eq '1password') {
    $opVaults = [System.Collections.Generic.List[string]]::new()
    if ($persona.PSObject.Properties['backend'] -and $persona.backend) {
        if ($persona.backend.PSObject.Properties['ssh_agent_vaults'] -and @($persona.backend.ssh_agent_vaults).Count -gt 0) {
            foreach ($v in @($persona.backend.ssh_agent_vaults)) { $opVaults.Add([string]$v) }
        } elseif ($persona.backend.PSObject.Properties['vault'] -and -not [string]::IsNullOrWhiteSpace([string]$persona.backend.vault)) {
            $opVaults.Add([string]$persona.backend.vault)
        }
    }
    if ($opVaults.Count -eq 0) { $opVaults.Add('Development') }

    $opDir = Join-Path $homeDir '.config/1Password/ssh'
    New-Item -ItemType Directory -Path $opDir -Force | Out-Null
    $opLines = [System.Collections.Generic.List[string]]::new()
    $opLines.Add("# Generated by mise persona:apply ($personaName) — do not edit by hand.")
    foreach ($vault in $opVaults) {
        $opLines.Add('[[ssh-keys]]')
        $opLines.Add("vault = $(ConvertTo-TomlString -Value $vault)")
    }
    Set-Content -LiteralPath (Join-Path $opDir 'agent.toml') -Value (($opLines -join "`n") + "`n") -Encoding utf8NoBOM
}

# 10. Generate ~/.config/fnox/config.local.toml
New-Item -ItemType Directory -Path $fnoxConfigDir -Force | Out-Null
$fnoxBackendsDir = Join-Path $fnoxConfigDir 'backends'
$fnoxBackendTarget = Join-Path $fnoxBackendsDir "$backend.toml"
if (-not (Test-Path -LiteralPath $fnoxBackendTarget)) {
    $fnoxBackendSource = Join-Path $dotfilesDir ".config/fnox/backends/$backend.toml"
    if (Test-Path -LiteralPath $fnoxBackendSource) {
        New-Item -ItemType Directory -Path $fnoxBackendsDir -Force | Out-Null
        Copy-Item -LiteralPath $fnoxBackendSource -Destination $fnoxBackendTarget -Force
    }
}

$fnoxDefaultProvider = if ($persona.PSObject.Properties['fnox'] -and $persona.fnox -and $persona.fnox.PSObject.Properties['default_provider'] -and -not [string]::IsNullOrWhiteSpace([string]$persona.fnox.default_provider)) {
    [string]$persona.fnox.default_provider
} else {
    'age'
}

$fnoxLines = [System.Collections.Generic.List[string]]::new()
$fnoxLines.Add("# Generated by mise persona:apply ($personaName / $backend) — do not edit by hand.")
$fnoxLines.Add("import = [$(ConvertTo-TomlString -Value "./backends/$backend.toml")]")
$fnoxLines.Add("default_provider = $(ConvertTo-TomlString -Value $fnoxDefaultProvider)")

if ($keychainService -ne 'fnox-global') {
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.keychain]')
    $fnoxLines.Add('type = "keychain"')
    $fnoxLines.Add("service = $(ConvertTo-TomlString -Value $keychainService)")
}

# Backend-specific provider overrides from persona YAML
$bCfg = if ($persona.PSObject.Properties['backend']) { $persona.backend } else { $null }
if ($backend -eq '1password' -and $bCfg) {
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.op]')
    $fnoxLines.Add('type = "1password"')
    if ($bCfg.PSObject.Properties['vault'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.vault)) {
        $fnoxLines.Add("vault = $(ConvertTo-TomlString -Value ([string]$bCfg.vault))")
    }
    if ($bCfg.PSObject.Properties['account'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.account)) {
        $fnoxLines.Add("account = $(ConvertTo-TomlString -Value ([string]$bCfg.account))")
    }
} elseif ($backend -eq 'bitwarden' -and $bCfg) {
    $bwClient = if ($bCfg.PSObject.Properties['client'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.client)) { [string]$bCfg.client } else { 'bw' }
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.bitwarden]')
    $fnoxLines.Add('type = "bitwarden"')
    $fnoxLines.Add("backend = $(ConvertTo-TomlString -Value $bwClient)")
    if ($bwClient -eq 'rbw') {
        $fnoxLines.Add('auth_command = "rbw unlock"')
    }
    foreach ($optField in @('folder', 'profile', 'organization_id', 'collection')) {
        if ($bCfg.PSObject.Properties[$optField] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.$optField)) {
            $fnoxLines.Add("$optField = $(ConvertTo-TomlString -Value ([string]$bCfg.$optField))")
        }
    }
} elseif ($backend -eq 'gopass' -and $bCfg -and $bCfg.PSObject.Properties['mount'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.mount)) {
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.gopass]')
    $fnoxLines.Add('type = "gopass"')
    $fnoxLines.Add("mount = $(ConvertTo-TomlString -Value ([string]$bCfg.mount))")
}

# Age provider with strict persona recipients + keychain/file/vault identities
$ageDefaultIdentity = if ($keychainReady) { 'keychain' } else { 'file' }
$ageFileIdentityPath = if ($isSyntheticHome) {
    (Join-Path $fnoxConfigDir 'age.txt').Replace('\', '/')
} else {
    '~/.config/fnox/age.txt'
}

$fnoxLines.Add('')
$fnoxLines.Add('[providers.age]')
$fnoxLines.Add('type = "age"')
$fnoxLines.Add("default_identity = $(ConvertTo-TomlString -Value $ageDefaultIdentity)")
$fnoxLines.Add('')
$fnoxLines.Add('[providers.age.recipients]')
$idx = 0
foreach ($pk in $personaAgeKeys) {
    $label = if ($idx -eq 0) { $personaName } else { "$personaName-$idx" }
    $fnoxLines.Add("$label = $(ConvertTo-TomlString -Value ([string]$pk))")
    $idx++
}
if ($personaName -ne 'neo' -and ($personaAgeKeys -notcontains $adminKey)) {
    $fnoxLines.Add("neo = $(ConvertTo-TomlString -Value $adminKey)")
}
$fnoxLines.Add('')
$fnoxLines.Add('[providers.age.identities]')
$fnoxLines.Add("keychain = { provider = `"keychain`", value = $(ConvertTo-TomlString -Value $keychainAccount) }")
$fnoxLines.Add("file = $(ConvertTo-TomlString -Value $ageFileIdentityPath)")
if ($persona.age.PSObject.Properties['key_source'] -and $persona.age.key_source -and
    $persona.age.key_source.PSObject.Properties['provider'] -and $persona.age.key_source.PSObject.Properties['value']) {
    $ksProv = [string]$persona.age.key_source.provider
    $ksVal = [string]$persona.age.key_source.value
    if (-not [string]::IsNullOrWhiteSpace($ksProv) -and $ksProv -ne 'file' -and -not [string]::IsNullOrWhiteSpace($ksVal)) {
        $fnoxLines.Add("$ksProv = { provider = $(ConvertTo-TomlString -Value $ksProv), value = $(ConvertTo-TomlString -Value $ksVal) }")
    }
}

# Extra custom fnox providers from persona YAML
if ($persona.PSObject.Properties['fnox'] -and $persona.fnox -and $persona.fnox.PSObject.Properties['providers'] -and $persona.fnox.providers) {
    foreach ($pProp in $persona.fnox.providers.PSObject.Properties) {
        $fnoxLines.Add('')
        $fnoxLines.Add("[providers.$(ConvertTo-TomlString -Value $pProp.Name)]")
        foreach ($fieldProp in $pProp.Value.PSObject.Properties) {
            $fnoxLines.Add("$($fieldProp.Name) = $(ConvertTo-TomlValue -Value $fieldProp.Value)")
        }
    }
}

# Persona fnox secrets
if ($persona.PSObject.Properties['fnox'] -and $persona.fnox -and $persona.fnox.PSObject.Properties['secrets'] -and $persona.fnox.secrets) {
    $secretProps = @($persona.fnox.secrets.PSObject.Properties)
    if ($secretProps.Count -gt 0) {
        $fnoxLines.Add('')
        $fnoxLines.Add('[secrets]')
        foreach ($sProp in $secretProps) {
            $fields = foreach ($fProp in $sProp.Value.PSObject.Properties) {
                "$($fProp.Name) = $(ConvertTo-TomlValue -Value $fProp.Value)"
            }
            $fnoxLines.Add("$($sProp.Name) = { $($fields -join ', ') }")
        }
    }
}

Set-Content -LiteralPath (Join-Path $fnoxConfigDir 'config.local.toml') -Value (($fnoxLines -join "`n") + "`n") -Encoding utf8NoBOM

# 11. Write ~/.config/mise/conf.d/persona.local.toml
$confD = Join-Path $miseConfigDir 'conf.d'
New-Item -ItemType Directory -Path $confD -Force | Out-Null

$misePersonaLines = [System.Collections.Generic.List[string]]::new()
$misePersonaLines.Add("# Generated by mise persona:apply ($personaName / $backend / $platform) — do not edit by hand.")
$misePersonaLines.Add('# Gitignored machine-local layer; clear with `mise run persona:reset`.')
$misePersonaLines.Add('')
$misePersonaLines.Add('[env]')
$misePersonaLines.Add("DOTFILES_ACTIVE_PERSONA = $(ConvertTo-TomlString -Value $personaName)")
$misePersonaLines.Add("PERSONA_BACKEND = $(ConvertTo-TomlString -Value $backend)")
if ($sshAuthSockMise) {
    $misePersonaLines.Add("SSH_AUTH_SOCK = $(ConvertTo-TomlString -Value $sshAuthSockMise)")
}
if ($wslRelay) {
    $misePersonaLines.Add('PERSONA_WSL_SSH_RELAY = "1"')
}

if ($platform -eq 'macos' -and $sshAuthSockLiteral) {
    $misePersonaLines.Add('')
    $misePersonaLines.Add('[bootstrap.macos.launchd.agents.persona-ssh-agent]')
    $misePersonaLines.Add('program = "/bin/launchctl"')
    $misePersonaLines.Add("args = [`"setenv`", `"SSH_AUTH_SOCK`", $(ConvertTo-TomlString -Value $sshAuthSockLiteral)]")
    $misePersonaLines.Add('run_at_load = true')
}

$personaLocalToml = Join-Path $confD 'persona.local.toml'
Set-Content -LiteralPath $personaLocalToml -Value (($misePersonaLines -join "`n") + "`n") -Encoding utf8NoBOM

# 12. Update ~/.config/mise/miserc.local.toml to select backend-<backend> (preserving coder/codespaces)
$misercPath = Join-Path $miseConfigDir 'miserc.local.toml'
$preservedEnvs = [System.Collections.Generic.List[string]]::new()
$otherLines = [System.Collections.Generic.List[string]]::new()
if (Test-Path -LiteralPath $misercPath) {
    foreach ($line in (Get-Content -LiteralPath $misercPath)) {
        if ($line -match '^\s*env\s*=\s*\[(.*)\]\s*$') {
            $matchesRaw = [regex]::Matches($Matches[1], '"([^"]+)"')
            foreach ($m in $matchesRaw) {
                $envItem = $m.Groups[1].Value
                if (-not $envItem.StartsWith('backend-') -and -not $preservedEnvs.Contains($envItem)) {
                    $preservedEnvs.Add($envItem)
                }
            }
        } else {
            $otherLines.Add($line)
        }
    }
}
$preservedEnvs.Add("backend-$backend")
$misercOut = [System.Collections.Generic.List[string]]::new()
$misercOut.Add('env = [' + (($preservedEnvs | ForEach-Object { ConvertTo-TomlString -Value $_ }) -join ', ') + ']')
foreach ($ol in $otherLines) {
    if (-not [string]::IsNullOrWhiteSpace($ol)) { $misercOut.Add($ol) }
}
Set-Content -LiteralPath $misercPath -Value (($misercOut -join "`n") + "`n") -Encoding utf8NoBOM

# 13. On real macOS, load the LaunchAgent and set SSH_AUTH_SOCK immediately
if ($platform -eq 'macos' -and $IsMacOS -and -not $env:PERSONA_OS_OVERRIDE -and $sshAuthSockLiteral) {
    & /bin/launchctl setenv SSH_AUTH_SOCK $sshAuthSockLiteral
    & mise bootstrap macos launchd-agents apply --yes
}

Write-Output "[persona:apply] Applied persona '$personaName' (backend=$backend, platform=$platform, keychain=$keychainReady)."
