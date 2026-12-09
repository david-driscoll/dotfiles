#!/usr/bin/env pwsh
#MISE raw=true
#MISE description="Decrypt personas/<PERSONA>.yaml with SOPS and configure git, SSH, fnox, and mise layers for this machine"

$ErrorActionPreference = 'Stop'

$helpersPath = Join-Path $PSScriptRoot '../../scripts/helpers.ps1'
if (-not (Test-Path -LiteralPath $helpersPath)) {
    throw "Shared helpers not found at $helpersPath (expected ~/.config/mise/scripts/helpers.ps1; re-run mise bootstrap to link it)."
}
. $helpersPath

$personaName = if ($env:PERSONA) { $env:PERSONA.Trim() } else { '' }
if ([string]::IsNullOrWhiteSpace($personaName)) {
    throw 'PERSONA environment variable is required (e.g. PERSONA=neo mise bootstrap --yes).'
}
if ($personaName -notmatch '^[a-z0-9][a-z0-9-]*$') {
    throw "Invalid PERSONA name '$personaName'. Use lowercase alphanumeric/hyphen names (e.g. neo, commander-lock)."
}

# neo's admin age public keys: post-quantum + classic while the classic key is
# being retired. PERSONA_ADMIN_AGE_KEY overrides them (comma/space/newline separated).
$adminKeys = @(if ($env:PERSONA_ADMIN_AGE_KEY) {
    $env:PERSONA_ADMIN_AGE_KEY -split '[\s,]+' | Where-Object { $_ }
} else {
    'age1pq1qlzheysvwksvzqgg7ehr473d0p4605w4vymmjgv0mzzlase3qetrhx7xpdnqw7gncv0uvsqg3fr2w7065dnfcchj3suyd930unz3a85m24yyva05v4ckprrqdhjvjakc3mszcxandd7ylkwp6ccxz8g2dzjk8vg9yxhamvnlel3389htrylzrnchk3fyrcfqglgxpahmc6jsyfjcdyult9p4aajqqupv0myccq4yzjra3am0da5p783sgvxk2aejg78k733jngd3rxdu9yhsga2wdfcsw5t0mzj5ezcyxmwlc4wq5zas8wt5p4tjckd6krv8z5fh0qs60u7d977v2mc3zx20s2u2hq2wf3972zsgdwlz4fdnpjlp2gql9qa9z89pnsxqjcxx2jk0d92g7fgpr7w2a6acdpxcvqae5zqdpqd2k9cr4hwer6d2t2fz6gyppcdtgh9frfrpjrm3nwp5hs9atw42u2nxcu6ykftufdzwp35u0sc5f4sk0zw4dq7yrgaq6s4kkzafxutme4wufexfvx3tw96wpv3ddq36k26prj6lfy25v9y367cfktpxyqk3paptwp56zga7g7pmngep8pm9gk5k5v9cvjw5ggxfa7q8vdkced2djh45kx2ndnphk32thrl5gdkjyuckujd2yxumm0zcspm2d02vkxg3d2ds3zvauvug8jhu8wkf5s48jxjx7v3rnkt6fsrenvzlky4rpq9hf4ynyz9jupucrnefjsjv8jfp6de6l8fqwjv92t9uf3cygg4juuq080f87kcmw909rt7ekct8l4fdr44j6npt0zme9wzhh9tktep830tm43mte80jt0mlj5anm5yjt932v0rskqrv5ujsdpz7mdkq4xj9h9qppngavkhlq3jgmgrnvgmmrnqmn0wcrdfskswkvxqgd2jmm79s5q9qrgkvgxg4legx77c9708429ycs3e2xz7erycuq05h9euhpywejzlprgxu0vzyjhf6e2wmpwac30nwqlx6kzepdge8kv4mr2j5wzpxyv2zj3z4vrfzj5dmz6p2t85w829k7uz3lnr6kv89sa3j2pz2w76d27deje6ymdw85z58pgud0jy8fx587tgj3xumr0l8krg0x3kc665hqxm5xsnptrzddywx3qsys94qnuey4mqengw3xquh4y7f8dca4vzpgnxvjzkvspu0ezmu4zuds3q98ch6hem7ryv6zyfxhqg8kcvf7tlnxg4ptsmvrga730yu4ypuwheekzzjtxrhxdvxg65ajqryah55wp2qg4rayucuhsrr0379tuas5jq8skarge3tgwdg2jmnqxakzkv3qs9e24r5apfqajy323522c0fqury5qcfsz4f5psf3krk4u74rn7rky4cw33mxzk2hvvr37evwqhtm889365qwc4epta8ek20j0tsgc5a5wje7dnynq0fywknwtywzeglwqy8neturvyg0a0l5gk503qdwkyuy9qjx623wu3lza69ca8nqa93pzfgvlh9r740ndts33qc9fdkjs244rchkfpgyy4enzwasjnxpu6cl6wqku9xc3wmqxyx9fqqsqn32pqve3tpkh5jvukmzqse37xvk2y3t3wt0qt8kkfv4su3h7cgdeaxjtrdsjyh3w24hfnueytzgwuuxfejtr79kf72epp3lgrqwtcn2ev43t47v4qng968aj6etc7gxhwfxguz0pjx2jm3fgsxusdup0kurpgxweztnyx8pazgcwy6jz2pwweds5fh25dd3hexf20pfvtdp38526sfpzafw252k3js0vey8rla5yx7k3zndfuaph4yawq875a6uqq3l3p22nkyff6ph3y9hnezqrt6gh2640x3czdh2ffxnn7hmclfydsr56p4tehplsr07wmndv3d7mehggfjqjkn'
    'age150z0s36kl9vud8728c5e4zqq6nmyywekk76rwvjclcsfc8mrxuuqr0qfg6'
})
if ($adminKeys.Count -eq 0) { throw 'PERSONA_ADMIN_AGE_KEY is set but contains no age public keys.' }

# SOPS age recipients of a file, from the single-group layout (sops.age) or the
# key-group layout (sops.key_groups[].age). More than one key group means Shamir
# secret sharing: no single age key can decrypt, which breaks the recipient policy.
function Get-SopsAgeRecipients {
    param([Parameter(Mandatory)][string]$Path)
    $groupCount = & yq '(.sops.key_groups // []) | length' $Path
    if ($LASTEXITCODE -ne 0) { throw "Failed to inspect SOPS metadata in $Path" }
    if ([int]$groupCount -gt 1) {
        throw "$Path uses $groupCount SOPS key groups (Shamir threshold), so no single age key can decrypt it. List every recipient in one key group in .sops.yaml, then run: sops updatekeys $Path"
    }
    $json = & yq -o=json '[(.sops.age // [])[], (.sops.key_groups // [])[].age[]?] | map(.recipient)' $Path
    if ($LASTEXITCODE -ne 0) { throw "Failed to inspect SOPS metadata in $Path" }
    return @(($json | ConvertFrom-Json) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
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
$personaLocalToml = Join-Path $miseConfigDir 'conf.d/persona/mise.local.toml'
$existingPersonaConfig = Get-Item -LiteralPath $personaLocalToml -Force -ErrorAction SilentlyContinue
if ($existingPersonaConfig) {
    if ($existingPersonaConfig.PSIsContainer -or $existingPersonaConfig.LinkType) {
        throw "Cannot replace an unmanaged persona config: $personaLocalToml"
    }
    $header = Get-Content -LiteralPath $personaLocalToml -TotalCount 1
    if (-not $header -or -not $header.StartsWith('# Generated by mise persona:apply')) {
        throw "Cannot replace an unmanaged persona config: $personaLocalToml"
    }
}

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

# macOS: protect the keychain age identity with Touch ID when fnox's signed
# Fnox.app helper is installed (PERSONA_KEYCHAIN_TOUCH_ID=1/0 forces on/off).
$keychainTouchId = Test-FnoxTouchIdEnabled -Platform $platform
$keychainLabel = "$keychainService/$keychainAccount$(if ($keychainTouchId) { ' (Touch ID)' })"
if ($platform -eq 'macos' -and -not $keychainTouchId -and $env:PERSONA_KEYCHAIN_TOUCH_ID -ne '0' -and $env:PERSONA_SKIP_KEYCHAIN -ne '1') {
    Write-Output "[persona:apply] Touch ID for the keychain is off: fnox's Fnox.app helper was not found in /Applications or beside fnox."
}

$personaFile = Join-Path (Join-Path $dotfilesDir 'personas') "$personaName.yaml"
if (-not (Test-Path -LiteralPath $personaFile)) {
    throw "Persona file not found: $personaFile"
}

# 1. Verify SOPS recipient metadata before decryption
$sopsRecipients = Get-SopsAgeRecipients -Path $personaFile
if ($sopsRecipients.Count -eq 0) {
    throw "$personaFile is not SOPS+age encrypted (no sops.age recipients found)."
}
if (@($sopsRecipients | Where-Object { $_ -in $adminKeys }).Count -eq 0) {
    throw "Recipient policy violation in ${personaFile}: an admin age key ($($adminKeys -join ', ')) must be an authorized recipient."
}
if ($personaName -eq 'neo') {
    $unauthorized = @($sopsRecipients | Where-Object { $_ -notin $adminKeys })
    if ($unauthorized.Count -gt 0) {
        throw "Recipient policy violation in ${personaFile}: neo may only authorize the admin keys, found extra recipient(s): $($unauthorized -join ', ')"
    }
}

# Plaintext header (.sops.yaml keeps persona/secret_backend/secret_key
# unencrypted) tells us where this persona's age key lives.
$personaHeader = Get-PersonaPlaintextHeader -PersonaFile $personaFile
if ($personaHeader.Persona -and $personaHeader.Persona -ne $personaName) {
    throw "$personaFile declares persona '$($personaHeader.Persona)', but PERSONA is '$personaName'."
}

# 2. Resolve age private key (never inside ~/.config/mise)
# Every source is tried in order (env, key files, vault, then the OS keychain);
# the first key whose public key is an actual SOPS recipient of this persona file wins. A stale/unrelated key in an earlier
# source (e.g. ~/.config/fnox/age.txt) no longer masks the keychain or vault.
$ageSecretKey = $null
$keyFromKeychain = $false
$rejectedKeys = [System.Collections.Generic.List[string]]::new()

foreach ($envName in @('SOPS_AGE_KEY', 'FNOX_AGE_KEY')) {
    if ($ageSecretKey) { break }
    $ageSecretKey = Select-MatchingAgeKey -Recipients $sopsRecipients -Rejected $rejectedKeys -Source "env:$envName" -Candidates (Get-AgeSecretsFromText -Text ([Environment]::GetEnvironmentVariable($envName)))
}

$keyFiles = [System.Collections.Generic.List[string]]::new()
foreach ($envName in @('SOPS_AGE_KEY_FILE', 'FNOX_AGE_KEY_FILE')) {
    $path = [Environment]::GetEnvironmentVariable($envName)
    if (-not [string]::IsNullOrWhiteSpace($path)) { $keyFiles.Add($path) }
}
$keyFiles.Add((Join-Path $fnoxConfigDir 'age.txt'))
if ($IsWindows -and -not $isSyntheticHome -and $env:APPDATA) {
    $keyFiles.Add((Join-Path $env:APPDATA 'sops/age/keys.txt'))
} else {
    $keyFiles.Add((Join-Path $homeDir '.config/sops/age/keys.txt'))
}
foreach ($path in $keyFiles) {
    if ($ageSecretKey) { break }
    if (Test-Path -LiteralPath $path) {
        $ageSecretKey = Select-MatchingAgeKey -Recipients $sopsRecipients -Rejected $rejectedKeys -Source $path -Candidates (Get-AgeSecretsFromText -Text (Get-Content -LiteralPath $path -Raw))
    }
}

$interactive = Test-PersonaInteractive
if (-not $ageSecretKey) {
    $envSource = Get-PersonaKeySourceFromEnv
    if ($envSource) {
        $result = Get-AgeKeysFromVault -Source $envSource -Interactive:$interactive
        if ($result.Error) {
            Write-Warning "[persona:apply] Lookup of $($result.Label) failed: $($result.Error)"
        } else {
            $ageSecretKey = Select-MatchingAgeKey -Recipients $sopsRecipients -Rejected $rejectedKeys -Source "vault:$($result.Label)" -Candidates $result.Keys
        }
    }
}
# The persona's own secret_backend + secret_key (plaintext in the file).
if (-not $ageSecretKey -and $personaHeader.Source) {
    $result = Get-AgeKeysFromVault -Source $personaHeader.Source -Interactive:$interactive
    if ($result.Error) {
        Write-Warning "[persona:apply] Lookup of $($result.Label) (from personas/$personaName.yaml) failed: $($result.Error)"
    } else {
        $ageSecretKey = Select-MatchingAgeKey -Recipients $sopsRecipients -Rejected $rejectedKeys -Source "persona:$($result.Label)" -Candidates $result.Keys
        if ($ageSecretKey) { Write-Output "[persona:apply] Using age key from $($result.Label) (secret_backend/secret_key in personas/$personaName.yaml)." }
    }
}
# The OS keychain is only a fallback (vault offline or locked): the vault sources
# above win, so a rotated key (e.g. classic -> post-quantum) replaces the cached one.
if (-not $ageSecretKey -and $env:PERSONA_SKIP_KEYCHAIN -ne '1') {
    $tmpKcRead = Join-Path ([IO.Path]::GetTempPath()) ("fnox-kc-read-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
    try {
        @"
#:schema https://fnox.jdx.dev/schema.json

if_missing = "error"
$(Get-KeychainProviderToml -Service $keychainService -TouchId $keychainTouchId)
[secrets]
AGE_IDENTITY = { provider = "keychain", value = $(ConvertTo-TomlString -Value $keychainAccount) }
"@ | Set-Content -LiteralPath $tmpKcRead -Encoding utf8NoBOM
        $kcVal = Invoke-FnoxIsolated --no-daemon -c $tmpKcRead get AGE_IDENTITY 2>$null
        if ($LASTEXITCODE -eq 0) {
            $ageSecretKey = Select-MatchingAgeKey -Recipients $sopsRecipients -Rejected $rejectedKeys -Source "keychain:$keychainLabel" -Candidates (Get-AgeSecretsFromText -Text ($kcVal -join "`n"))
            if ($ageSecretKey) { $keyFromKeychain = $true }
        }
    } finally {
        Remove-Item -LiteralPath $tmpKcRead -Force -ErrorAction SilentlyContinue
    }
}
# Nothing usable found: ask which secret manager holds the key.
if (-not $ageSecretKey -and $interactive) {
    $ageSecretKey = Read-AgeKeyInteractively -Reason "decrypt personas/$personaName.yaml" -LogPrefix '[persona:apply]' -Suggested $personaHeader.Source -Accept {
        param($keys, $label)
        $match = Select-MatchingAgeKey -Recipients $sopsRecipients -Rejected $rejectedKeys -Source $label -Candidates $keys
        if (-not $match -and $rejectedKeys.Count -gt 0) {
            Write-Warning "[persona:apply] Not a recipient of personas/$personaName.yaml -> $($rejectedKeys[-1])"
        }
        $match
    }
}
if (-not $ageSecretKey) {
    $rejectedNote = if ($rejectedKeys.Count -gt 0) {
        "`nKeys found but not authorized for this persona:`n  - " + ($rejectedKeys -join "`n  - ")
    } else { '' }
    throw "No age private key matching a SOPS recipient of $personaFile ($($sopsRecipients -join ', ')).$rejectedNote`nProvide the matching key via SOPS_AGE_KEY, FNOX_AGE_KEY, SOPS_AGE_KEY_FILE, FNOX_AGE_KEY_FILE, ~/.config/fnox/age.txt, OS keychain ($keychainService/$keychainAccount), or PERSONA_KEY_PROVIDER + PERSONA_KEY_REF."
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
$allowedRecipients = @($adminKeys) + $personaAgeKeys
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
#:schema https://fnox.jdx.dev/schema.json

if_missing = "error"
$(Get-KeychainProviderToml -Service $keychainService -TouchId $keychainTouchId)
"@ | Set-Content -LiteralPath $tmpKcWrite -Encoding utf8NoBOM
        $ageSecretKey | Invoke-FnoxIsolated --no-daemon -c $tmpKcWrite set AGE_IDENTITY --provider keychain --key-name $keychainAccount 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $keychainReady = $true
            Write-Output "[persona:apply] Stored the age key in the OS keychain ($keychainLabel)."
        } else {
            Write-Warning "[persona:apply] OS keychain ($keychainLabel) unavailable; falling back to file-based age identity."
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

# 9. Generate the 1Password SSH agent.toml for the 1password backend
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

    $opAgentToml = Get-OnePasswordAgentConfigPath -Platform $platform -HomeDir $homeDir -IsSyntheticHome $isSyntheticHome
    $opLines = [System.Collections.Generic.List[string]]::new()
    $opLines.Add("# Generated by mise persona:apply ($personaName) — do not edit by hand.")
    foreach ($vault in $opVaults) {
        $opLines.Add('[[ssh-keys]]')
        $opLines.Add("vault = $(ConvertTo-TomlString -Value $vault)")
    }
    # 1Password only reads this file (it is never synced); persona:apply owns it.
    # Write-GeneratedFile replaces a leftover symlink (e.g. into the dotfiles
    # repo) with a real file instead of writing through it.
    Write-GeneratedFile -Path $opAgentToml -Content (($opLines -join "`n") + "`n")
}

# 10. Prepare the backend and persona for mise-managed links.
New-Item -ItemType Directory -Path $fnoxConfigDir -Force | Out-Null
$fnoxBackendSource = Join-Path $dotfilesDir ".config/fnox/backends/$backend.toml"
if (-not (Test-Path -LiteralPath $fnoxBackendSource -PathType Leaf)) {
    throw "fnox backend configuration not found: $fnoxBackendSource"
}

$fnoxPersonaSource = Join-Path $dotfilesDir "personas/$personaName.fnox.toml"
$legacyPersonaSource = Join-Path $dotfilesDir ".config/fnox/personas/$personaName.toml"
$fnoxPersonaTarget = Join-Path $fnoxConfigDir 'config.local.toml'
$fnoxMachinePath = Join-Path $fnoxConfigDir 'config.toml'
$fnoxGlobalSource = Join-Path $dotfilesDir '.config/fnox/config.toml'
if (-not (Test-Path -LiteralPath $fnoxGlobalSource -PathType Leaf)) {
    throw "Shared fnox configuration not found: $fnoxGlobalSource"
}
$previousMachineConfig = $null
$machineItem = Get-Item -LiteralPath $fnoxMachinePath -Force -ErrorAction SilentlyContinue
if ($machineItem) {
    if ($machineItem.PSIsContainer) { throw "Expected a fnox configuration file, not a directory: $fnoxMachinePath" }
    if (Test-Path -LiteralPath $fnoxMachinePath) {
        $backup = "$fnoxMachinePath.persona-backup-$([Guid]::NewGuid().ToString('N'))"
        Copy-Item -LiteralPath $fnoxMachinePath -Destination $backup
        Write-Output "[persona:apply] Preserved previous file at $backup"
        $header = @(Get-Content -LiteralPath $backup -TotalCount 3)
        $samePersona = @($header -match "^# Generated by mise persona:apply \($([regex]::Escape($personaName)) /").Count -gt 0
        $oldPersonaLink = $machineItem.LinkType -eq 'SymbolicLink' -and
            [IO.Path]::GetFullPath($machineItem.ResolvedTarget) -eq [IO.Path]::GetFullPath($fnoxPersonaSource)
        if ($samePersona -or $oldPersonaLink) { $previousMachineConfig = $backup }
    }
}
$sopsReference = if ($persona.PSObject.Properties['secret_key']) { ([string]$persona.secret_key).Trim() } else { '' }
$sopsProvider = switch ($backend) {
    '1password' { 'op' }
    'bitwarden' { 'bitwarden' }
    'gopass' { 'gopass' }
    'local' { if ($keychainReady) { 'persona-keychain' } }
}
if ($backend -eq 'local' -and $keychainReady) { $sopsReference = $keychainAccount }
if ($backend -ne 'local' -and -not $sopsReference) {
    if ($persona.age.PSObject.Properties['key_source'] -and $persona.age.key_source -and
        [string]$persona.age.key_source.provider -in @($sopsProvider, $backend)) {
        $sopsReference = ([string]$persona.age.key_source.value).Trim()
    }
    if (-not $sopsReference) { throw "Persona '$personaName' must define secret_key for secret_backend '$backend'." }
}
Initialize-FnoxPersonaStore -Path $fnoxPersonaSource -Name $personaName -LegacyStore $legacyPersonaSource

# The persona's APM user manifest: the encrypted personas/<name>.apm.yaml (decrypted with the same
# age key and held to the same recipient policy as the persona file), else a plaintext
# personas/<name>.apm.yml, else the default with no dependencies. It is staged under ~/.config/apm
# and mise copies it to ~/.apm/apm.yml (a copy: `apm compile -g` rejects a symlinked manifest).
$apmEncryptedSource = Join-Path $dotfilesDir "personas/$personaName.apm.yaml"
$apmPlainSource = Join-Path $dotfilesDir "personas/$personaName.apm.yml"
$apmStagedSource = Join-Path $homeDir '.config/apm/persona.apm.yml'
$apmPersonaTarget = Join-Path $homeDir '.apm/apm.yml'
if (Test-Path -LiteralPath $apmEncryptedSource -PathType Leaf) {
    $apmRecipients = Get-SopsAgeRecipients -Path $apmEncryptedSource
    if ($apmRecipients.Count -eq 0) {
        throw "$apmEncryptedSource is not SOPS+age encrypted (no sops.age recipients found)."
    }
    if (@($apmRecipients | Where-Object { $_ -in $adminKeys }).Count -eq 0) {
        throw "Recipient policy violation in ${apmEncryptedSource}: an admin age key ($($adminKeys -join ', ')) must be an authorized recipient."
    }
    $apmUnauthorized = @($apmRecipients | Where-Object { $_ -notin $allowedRecipients })
    if ($personaName -eq 'neo') { $apmUnauthorized = @($apmRecipients | Where-Object { $_ -notin $adminKeys }) }
    if ($apmUnauthorized.Count -gt 0) {
        throw "Recipient policy violation in ${apmEncryptedSource}: unauthorized SOPS recipient(s): $($apmUnauthorized -join ', ')"
    }
    $apmDecrypted = Invoke-SopsDecrypt -Path $apmEncryptedSource -AgeKey $ageSecretKey
    $apmType = $apmDecrypted | & yq '.dependencies | type' -
    if ($LASTEXITCODE -ne 0 -or $apmType -ne '!!map') {
        throw "$apmEncryptedSource does not decrypt to an APM manifest with a dependencies mapping."
    }
    $apmContent = "# Generated by mise persona:apply ($personaName) from personas/$personaName.apm.yaml - do not edit by hand.`n" + $apmDecrypted
} elseif (Test-Path -LiteralPath $apmPlainSource -PathType Leaf) {
    $apmContent = Get-Content -LiteralPath $apmPlainSource -Raw
} else {
    $apmContent = Get-DefaultPersonaApmManifest -Name $personaName
}
Write-GeneratedFile -Path $apmStagedSource -Content $apmContent
if (-not $IsWindows) { & chmod 600 $apmStagedSource }

$fnoxDefaultProvider = if ($persona.PSObject.Properties['fnox'] -and $persona.fnox -and $persona.fnox.PSObject.Properties['default_provider'] -and -not [string]::IsNullOrWhiteSpace([string]$persona.fnox.default_provider)) {
    [string]$persona.fnox.default_provider
} else {
    'age'
}

$fnoxLines = [System.Collections.Generic.List[string]]::new()
$fnoxLines.Add("# Generated by mise persona:apply ($personaName / $backend) — do not edit by hand.")
# Global imports are only loaded one level deep in fnox 1.50.0.
# Import both layers directly; nested global imports are not followed.
$fnoxLines.Add('import = ["./config.global.toml", "./config.local.toml"]')
$fnoxLines.Add("default_provider = $(ConvertTo-TomlString -Value $fnoxDefaultProvider)")

# Keep persona keychain settings separate from the shared keychain provider.
$fnoxLines.Add('')
$fnoxLines.Add((Get-KeychainProviderToml -Name 'persona-keychain' -Service $keychainService -TouchId $keychainTouchId))

# Backend-specific provider overrides from persona YAML
$bCfg = if ($persona.PSObject.Properties['backend']) { $persona.backend } else { $null }
if ($backend -eq '1password') {
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.op]')
    $fnoxLines.Add('type = "1password"')
    if ($bCfg -and $bCfg.PSObject.Properties['vault'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.vault)) {
        $fnoxLines.Add("vault = $(ConvertTo-TomlString -Value ([string]$bCfg.vault))")
    }
    if ($bCfg -and $bCfg.PSObject.Properties['account'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.account)) {
        $fnoxLines.Add("account = $(ConvertTo-TomlString -Value ([string]$bCfg.account))")
    }
} elseif ($backend -eq 'bitwarden') {
    $bwClient = if ($bCfg -and $bCfg.PSObject.Properties['client'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.client)) { [string]$bCfg.client } else { 'bw' }
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.bitwarden]')
    $fnoxLines.Add('type = "bitwarden"')
    $fnoxLines.Add("backend = $(ConvertTo-TomlString -Value $bwClient)")
    if ($bwClient -eq 'rbw') {
        $fnoxLines.Add('auth_command = "rbw unlock"')
    }
    foreach ($optField in @('folder', 'profile', 'organization_id', 'collection')) {
        if ($bCfg -and $bCfg.PSObject.Properties[$optField] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.$optField)) {
            $fnoxLines.Add("$optField = $(ConvertTo-TomlString -Value ([string]$bCfg.$optField))")
        }
    }
} elseif ($backend -eq 'gopass') {
    $fnoxLines.Add('')
    $fnoxLines.Add('[providers.gopass]')
    $fnoxLines.Add('type = "gopass"')
    if ($bCfg -and $bCfg.PSObject.Properties['mount'] -and -not [string]::IsNullOrWhiteSpace([string]$bCfg.mount)) {
        $fnoxLines.Add("mount = $(ConvertTo-TomlString -Value ([string]$bCfg.mount))")
    }
}

# Age provider with strict persona recipients + keychain/file/vault identities
$ageFileIdentityPath = (Join-Path $fnoxConfigDir 'age.txt').Replace('\', '/')
# A `file` identity is only written when ~/.config/fnox/age.txt actually exists
# (it normally does not; the key lives in the keychain or a vault).
$ageFileIdentityExists = Test-Path -LiteralPath (Join-Path $fnoxConfigDir 'age.txt')
if ($ageFileIdentityExists) {
    $ageFileIdentityExists = [bool](Select-MatchingAgeKey -Recipients $sopsRecipients -Source 'fnox age.txt' `
        -Candidates (Get-AgeSecretsFromText -Text (Get-Content -LiteralPath (Join-Path $fnoxConfigDir 'age.txt') -Raw)))
}
$ageKeySourceIdentity = if ($backend -ne 'local' -and $sopsReference) { $sopsProvider } else { $null }
if (-not $ageKeySourceIdentity -and $persona.age.PSObject.Properties['key_source'] -and $persona.age.key_source -and
    $persona.age.key_source.PSObject.Properties['provider'] -and $persona.age.key_source.PSObject.Properties['value']) {
    $ksProvName = [string]$persona.age.key_source.provider
    if (-not [string]::IsNullOrWhiteSpace($ksProvName) -and $ksProvName -ne 'file' -and -not [string]::IsNullOrWhiteSpace([string]$persona.age.key_source.value)) {
        $ageKeySourceIdentity = $ksProvName
    }
}
# Default to an identity that is actually defined below.
$ageDefaultIdentity = if ($keychainReady) { 'keychain' } elseif ($ageFileIdentityExists) { 'file' } elseif ($ageKeySourceIdentity) { $ageKeySourceIdentity } else { 'keychain' }

$fnoxLines.Add('')
$fnoxLines.Add('[providers.age]')
$fnoxLines.Add('type = "age"')
$fnoxLines.Add("default_identity = $(ConvertTo-TomlString -Value $ageDefaultIdentity)")
$fnoxLines.Add('')
$fnoxLines.Add('[providers.age.recipients]')
$fnoxRecipients = [System.Collections.Generic.List[object]]::new()
$idx = 0
foreach ($pk in $personaAgeKeys) {
    $label = if ($idx -eq 0) { $personaName } else { "$personaName-$idx" }
    $fnoxRecipients.Add([PSCustomObject]@{ Label = $label; Key = [string]$pk })
    $idx++
}
if ($personaName -ne 'neo') {
    $adminIdx = 0
    foreach ($ak in @($adminKeys | Where-Object { $_ -notin $personaAgeKeys })) {
        $label = if ($adminIdx -eq 0) { 'neo' } else { "neo-$adminIdx" }
        $fnoxRecipients.Add([PSCustomObject]@{ Label = $label; Key = [string]$ak })
        $adminIdx++
    }
}
# age refuses to mix post-quantum (age1pq1...) and classic recipients in one
# ciphertext, so once any PQ key exists fnox encrypts to the PQ keys only.
# SOPS recipients are unaffected (each recipient wraps the data key separately).
if (@($fnoxRecipients | Where-Object { $_.Key.StartsWith('age1pq1') }).Count -gt 0) {
    $classicLabels = @($fnoxRecipients | Where-Object { -not $_.Key.StartsWith('age1pq1') } | ForEach-Object { $_.Label })
    if ($classicLabels.Count -gt 0) {
        Write-Output "[persona:apply] fnox age provider uses post-quantum recipients only; omitting classic recipient(s): $($classicLabels -join ', ')."
    }
    $fnoxRecipients = @($fnoxRecipients | Where-Object { $_.Key.StartsWith('age1pq1') })
}
foreach ($recipient in $fnoxRecipients) {
    $fnoxLines.Add("$($recipient.Label) = $(ConvertTo-TomlString -Value $recipient.Key)")
}
$fnoxLines.Add('')
$fnoxLines.Add('[providers.age.identities]')
$fnoxLines.Add("keychain = { provider = `"persona-keychain`", value = $(ConvertTo-TomlString -Value $keychainAccount) }")
if ($ageFileIdentityExists) {
    $fnoxLines.Add("file = $(ConvertTo-TomlString -Value $ageFileIdentityPath)")
}
if ($backend -ne 'local' -and $sopsReference) {
    $fnoxLines.Add("$sopsProvider = { provider = $(ConvertTo-TomlString -Value $sopsProvider), value = $(ConvertTo-TomlString -Value $sopsReference) }")
} elseif ($persona.age.PSObject.Properties['key_source'] -and $persona.age.key_source -and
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
$fnoxSecrets = [System.Collections.Generic.List[string]]::new()
if ($sopsProvider -and $sopsReference) {
    $fnoxSecrets.Add("SOPS_AGE_KEY = { provider = $(ConvertTo-TomlString -Value $sopsProvider), value = $(ConvertTo-TomlString -Value $sopsReference) }")
}
if ($persona.PSObject.Properties['fnox'] -and $persona.fnox -and $persona.fnox.PSObject.Properties['secrets'] -and $persona.fnox.secrets) {
    $secretProps = @($persona.fnox.secrets.PSObject.Properties)
    if ($secretProps.Count -gt 0) {
        foreach ($sProp in $secretProps) {
            # SOPS is managed from secret_backend/secret_key, not legacy overrides.
            if ($sProp.Name -in @('SOPS_AGE_KEY', 'SOPS_AGE_KEY_FILE')) { continue }
            $fields = foreach ($fProp in $sProp.Value.PSObject.Properties) {
                "$($fProp.Name) = $(ConvertTo-TomlValue -Value $fProp.Value)"
            }
            $fnoxSecrets.Add("$($sProp.Name) = { $($fields -join ', ') }")
        }
    }
}
if ($fnoxSecrets.Count -gt 0) {
    $fnoxLines.Add('')
    $fnoxLines.Add('[secrets]')
    foreach ($secretLine in $fnoxSecrets) { $fnoxLines.Add($secretLine) }
}

$fnoxProvidersPath = Join-Path $fnoxConfigDir 'providers.local.toml'
Write-FnoxConfig -Path $fnoxProvidersPath -Content (($fnoxLines -join "`n") + "`n")
$mergedLocal = & yq eval-all -p=toml -o=toml 'select(fileIndex == 0) as $backend | select(fileIndex == 1) as $generated | ($backend // {}) * $generated' $fnoxBackendSource $fnoxProvidersPath 2>&1
if ($LASTEXITCODE -ne 0) { throw "Failed to merge fnox backend and persona configuration (yq exit $LASTEXITCODE)." }
Write-FnoxConfig -Path $fnoxMachinePath -Content ("# Generated by mise persona:apply ($personaName / $backend) - providers managed; secrets stay on this machine.`n" + (($mergedLocal -join "`n") + "`n"))
if ($previousMachineConfig) {
    $mergeSecrets = 'select(fileIndex == 0) as $generated | select(fileIndex == 1) as $previous | $generated | .secrets = (($generated.secrets // {}) + ($previous.secrets // {})'
    if ($sopsProvider -and $sopsReference) {
        $mergeSecrets += ' + {"SOPS_AGE_KEY": (if $previous.secrets.SOPS_AGE_KEY.provider == $generated.secrets.SOPS_AGE_KEY.provider and $previous.secrets.SOPS_AGE_KEY.value == $generated.secrets.SOPS_AGE_KEY.value then $previous.secrets.SOPS_AGE_KEY else $generated.secrets.SOPS_AGE_KEY end)}'
    }
    $mergeSecrets += ') | del(.secrets.SOPS_AGE_KEY_FILE)'
    if ($sopsProvider -and $sopsReference) {
        $mergeSecrets += ' | del(.secrets.SOPS_AGE_KEY.default, .secrets.SOPS_AGE_KEY.as_file)'
    }
    $result = & yq eval-all -p=toml -o=toml -i $mergeSecrets $fnoxMachinePath $previousMachineConfig 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Failed to preserve machine-local fnox secrets (yq exit $LASTEXITCODE)." }
}
$result = & yq eval-all -p=toml -o=toml -i 'select(fileIndex == 0) as $machine | select(fileIndex == 1) as $persona | $machine | .import = (.import + ($persona.import // []) | unique)' $fnoxMachinePath $fnoxPersonaSource 2>&1
if ($LASTEXITCODE -ne 0) { throw "Failed to include persona custom imports (yq exit $LASTEXITCODE)." }

# 11. Write a higher-precedence local folder fragment for mise.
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

$fnoxTargetRoot = if ($isSyntheticHome) { $fnoxConfigDir.Replace('\', '/') } else { $fnoxConfigDir }
if (-not $isSyntheticHome -and $fnoxConfigDir -eq (Join-Path $homeDir '.config/fnox')) {
    $fnoxTargetRoot = '~/.config/fnox'
}
$misePersonaLines.Add('')
$misePersonaLines.Add('[settings.dotfiles]')
$misePersonaLines.Add('windows_symlinks = true')
$misePersonaLines.Add('')
$misePersonaLines.Add('[dotfiles]')
$misePersonaLines.Add("$(ConvertTo-TomlString -Value "$fnoxTargetRoot/config.local.toml") = { source = $(ConvertTo-TomlString -Value $fnoxPersonaSource), mode = `"symlink`" }")
$misePersonaLines.Add("$(ConvertTo-TomlString -Value "$fnoxTargetRoot/config.global.toml") = { source = $(ConvertTo-TomlString -Value $fnoxGlobalSource), mode = `"symlink`" }")
$misePersonaLines.Add("$(ConvertTo-TomlString -Value "$fnoxTargetRoot/backend.local.toml") = { source = $(ConvertTo-TomlString -Value $fnoxBackendSource), mode = `"symlink`" }")
# A copy, not a symlink: `apm compile -g` rejects a symlinked manifest.
$apmTargetRoot = if ($isSyntheticHome) { $apmPersonaTarget.Replace('\', '/') } else { '~/.apm/apm.yml' }
$misePersonaLines.Add("$(ConvertTo-TomlString -Value $apmTargetRoot) = { source = $(ConvertTo-TomlString -Value $apmStagedSource), mode = `"copy`" }")

if ($platform -eq 'macos' -and $sshAuthSockLiteral) {
    $misePersonaLines.Add('')
    $misePersonaLines.Add('[bootstrap.macos.launchd.agents.persona-ssh-agent]')
    $misePersonaLines.Add('program = "/bin/launchctl"')
    $misePersonaLines.Add("args = [`"setenv`", `"SSH_AUTH_SOCK`", $(ConvertTo-TomlString -Value $sshAuthSockLiteral)]")
    $misePersonaLines.Add('run_at_load = true')
}

Write-GeneratedFile -Path $personaLocalToml -Content (($misePersonaLines -join "`n") + "`n")
$oldPersonaConfig = Join-Path $confD 'persona.local.toml'
$oldPersonaItem = Get-Item -LiteralPath $oldPersonaConfig -Force -ErrorAction SilentlyContinue
if ($oldPersonaItem -and -not $oldPersonaItem.PSIsContainer) {
    $oldHeader = Get-Content -LiteralPath $oldPersonaConfig -TotalCount 1
    if ($oldHeader -and $oldHeader.StartsWith('# Generated by mise persona:apply')) {
        Remove-Item -LiteralPath $oldPersonaConfig -Force
    } else {
        Write-Warning "Leaving unrecognized previous persona config in place: $oldPersonaConfig"
    }
}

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

# Back up regular files before mise adopts them; existing links are repointed.
$apmItem = Get-Item -LiteralPath $apmPersonaTarget -Force -ErrorAction SilentlyContinue
if ($apmItem -and -not $apmItem.PSIsContainer -and (Test-Path -LiteralPath $apmPersonaTarget) -and
    -not (Test-ApmManifestRestorable -Path $apmPersonaTarget -DotfilesDir $dotfilesDir)) {
    $apmBackup = "$apmPersonaTarget.persona-backup-$([Guid]::NewGuid().ToString('N'))"
    Copy-Item -LiteralPath $apmPersonaTarget -Destination $apmBackup
    Write-Output "[persona:apply] Preserved previous file at $apmBackup"
}
foreach ($path in @($fnoxPersonaTarget, (Join-Path $fnoxConfigDir 'config.global.toml'), (Join-Path $fnoxConfigDir 'backend.local.toml'))) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if ($item -and -not $item.LinkType) {
        if ($item.PSIsContainer) { throw "Expected a fnox configuration file, not a directory: $path" }
        $backup = "$path.persona-backup-$([Guid]::NewGuid().ToString('N'))"
        Copy-Item -LiteralPath $path -Destination $backup
        Write-Output "[persona:apply] Preserved previous file at $backup"
    }
}
if (-not $IsWindows) {
    & mise dot apply --yes --force "$fnoxTargetRoot/config.local.toml" "$fnoxTargetRoot/config.global.toml" "$fnoxTargetRoot/backend.local.toml" $apmTargetRoot
    if ($LASTEXITCODE -ne 0) { throw 'mise failed to apply the persona links and APM manifest.' }
    $apmApplied = Get-Item -LiteralPath $apmPersonaTarget -Force
    if ($apmApplied.LinkType -or (Get-FileHash -LiteralPath $apmPersonaTarget).Hash -ne (Get-FileHash -LiteralPath $apmStagedSource).Hash) {
        throw "mise did not copy $apmStagedSource to $apmPersonaTarget."
    }
    foreach ($path in @($fnoxPersonaTarget, (Join-Path $fnoxConfigDir 'config.global.toml'), (Join-Path $fnoxConfigDir 'backend.local.toml'))) {
        if ((Get-Item -LiteralPath $path -Force).LinkType -ne 'SymbolicLink') {
            throw "mise did not create a symbolic link at $path."
        }
    }
}

if ($backend -eq 'local' -and -not $keychainReady) {
    # Encrypt in an isolated config, then copy only the ciphertext.
    $fnoxExe = Get-FnoxExecutable
    $previousFnoxDir = $env:FNOX_CONFIG_DIR
    $previousFnoxProfile = $env:FNOX_PROFILE
    $temporaryFnoxDir = Join-Path ([System.IO.Path]::GetTempPath()) "fnox-persona-$([Guid]::NewGuid().ToString('N'))"
    try {
        New-Item -ItemType Directory -Path $temporaryFnoxDir -ErrorAction Stop | Out-Null
        $temporaryConfig = Join-Path $temporaryFnoxDir 'config.toml'
        Copy-Item -LiteralPath $fnoxMachinePath -Destination $temporaryConfig
        $result = & yq -p=toml -o=toml -i 'del(.import)' $temporaryConfig 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Failed to isolate local key encryption config (yq exit $LASTEXITCODE)." }
        $env:FNOX_CONFIG_DIR = $temporaryFnoxDir
        Remove-Item Env:\FNOX_PROFILE -ErrorAction SilentlyContinue
        $result = $ageSecretKey | & $fnoxExe --no-daemon --config $temporaryConfig set --global SOPS_AGE_KEY --provider age 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Failed to store the local persona's SOPS_AGE_KEY with age (fnox exit $LASTEXITCODE)." }
        $result = & yq eval-all -p=toml -o=toml -i 'select(fileIndex == 0) as $target | select(fileIndex == 1) as $encrypted | $target | .secrets.SOPS_AGE_KEY = $encrypted.secrets.SOPS_AGE_KEY' $fnoxMachinePath $temporaryConfig 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Failed to add the encrypted SOPS_AGE_KEY to $fnoxMachinePath (yq exit $LASTEXITCODE)." }
    } finally {
        if ($null -ne $previousFnoxDir) { $env:FNOX_CONFIG_DIR = $previousFnoxDir } else { Remove-Item Env:\FNOX_CONFIG_DIR -ErrorAction SilentlyContinue }
        if ($null -ne $previousFnoxProfile) { $env:FNOX_PROFILE = $previousFnoxProfile } else { Remove-Item Env:\FNOX_PROFILE -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $temporaryFnoxDir) { Remove-Item -LiteralPath $temporaryFnoxDir -Recurse -Force }
    }
}

# 13. On real macOS, load the LaunchAgent and set SSH_AUTH_SOCK immediately
if ($platform -eq 'macos' -and $IsMacOS -and -not $env:PERSONA_OS_OVERRIDE -and $sshAuthSockLiteral) {
    & /bin/launchctl setenv SSH_AUTH_SOCK $sshAuthSockLiteral
    & mise bootstrap macos launchd-agents apply --yes
}

if ($IsWindows) {
    $targetArgs = @('config.local.toml', 'config.global.toml', 'backend.local.toml') |
        ForEach-Object { "'$("$fnoxTargetRoot/$_".Replace("'", "''"))'" }
    $targetArgs += "'$($apmTargetRoot.Replace("'", "''"))'"
    Write-Output "[persona:apply] Prepared persona '$personaName' (backend=$backend, platform=$platform, keychain=$keychainReady, touch_id=$keychainTouchId); in an administrator PowerShell window run: mise dot apply --yes --force $($targetArgs -join ' ')"
} else {
    Write-Output "[persona:apply] Applied persona '$personaName' (backend=$backend, platform=$platform, keychain=$keychainReady, touch_id=$keychainTouchId)."
}
