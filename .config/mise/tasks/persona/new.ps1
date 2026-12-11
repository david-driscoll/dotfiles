#!/usr/bin/env pwsh
#MISE raw=true
#MISE description="Create a SOPS-encrypted persona"

[CmdletBinding()]
param([string]$Name)

$ErrorActionPreference = 'Stop'

$helpersPath = Join-Path $PSScriptRoot '../../scripts/helpers.ps1'
if (-not (Test-Path -LiteralPath $helpersPath -PathType Leaf)) {
    throw "Shared helpers not found at $helpersPath."
}
. $helpersPath

function ConvertTo-YamlString {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)
    return ConvertTo-Json -InputObject $Value -Compress
}

function Write-NewUtf8File {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    $encoding = [System.Text.UTF8Encoding]::new($false)
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $bytes = $encoding.GetBytes($Content)
        $stream.Write($bytes, 0, $bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function Protect-PersonaYaml {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$InputName,
        [Parameter(Mandatory)][string]$OutputPath
    )

    $process = $null
    $processStarted = $false
    try {
        $sopsCommand = Get-Command sops -CommandType Application -ErrorAction Stop | Select-Object -First 1
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $sopsCommand.Source
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardInput = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($argument in @(
                'encrypt',
                '--filename-override', $InputName,
                '--input-type', 'yaml',
                '--output-type', 'yaml'
            )) {
            [void]$startInfo.ArgumentList.Add($argument)
        }

        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            throw 'Could not start SOPS.'
        }
        $processStarted = $true
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Write($Text)
        $process.StandardInput.Close()

        if (-not $process.WaitForExit(60000)) {
            throw 'SOPS did not finish encrypting the persona YAML within 60 seconds.'
        }
        $encryptedText = $stdoutTask.GetAwaiter().GetResult()
        $errorText = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw "SOPS encryption failed for $InputName (exit $($process.ExitCode)): $errorText"
        }
        if ($encryptedText -notmatch '(?m)^sops:\s*$' -or $encryptedText -notmatch 'ENC\[AES256_GCM') {
            throw "SOPS returned output without encrypted metadata for $InputName."
        }
        Write-NewUtf8File -Path $OutputPath -Content $encryptedText
    } finally {
        if ($process -and $processStarted) {
            if (-not $process.HasExited) {
                try { $process.Kill($true) } catch { }
            }
        }
        if ($process) {
            $process.Dispose()
        }
    }
}

function Get-ConfiguredBackend {
    Write-Host ''
    Write-Host 'Select a secret backend:'
    Write-Host '  1) local'
    Write-Host '  2) gopass'
    Write-Host '  3) 1password (not yet supported by persona:new)'
    Write-Host '  4) bitwarden'
    $choice = Read-Host 'Backend [local]'
    switch ($choice.Trim().ToLowerInvariant()) {
        '' { return 'local' }
        '1' { return 'local' }
        'local' { return 'local' }
        '2' { return 'gopass' }
        'gopass' { return 'gopass' }
        '3' { return '1password' }
        '1password' { return '1password' }
        '4' { return 'bitwarden' }
        'bitwarden' { return 'bitwarden' }
        default { throw "Unknown backend '$choice'. Choose local, gopass, 1password, or bitwarden." }
    }
}

function Get-SshPublicKey {
    param(
        [Parameter(Mandatory)][string]$Email,
        [Parameter(Mandatory)][string]$PersonaName
    )

    Write-Host ''
    Write-Host 'Choose an existing SSH public key or generate a new Ed25519 key.'
    Write-Host 'Enter a public-key line, a .pub file path, or G to generate.'
    while ($true) {
        $answer = Read-Host 'SSH key [G]'
        if ([string]::IsNullOrWhiteSpace($answer) -or $answer.Trim().ToLowerInvariant() -in @('g', 'generate')) {
            $sshDirectory = Join-Path $HOME '.ssh'
            New-Item -ItemType Directory -Path $sshDirectory -Force | Out-Null
            $privatePath = Join-Path $sshDirectory "id_ed25519_$PersonaName"
            if ((Test-Path -LiteralPath $privatePath) -or (Test-Path -LiteralPath "$privatePath.pub")) {
                throw "Refusing to overwrite an existing SSH key at $privatePath or $privatePath.pub."
            }
            $sshKeygen = Get-Command ssh-keygen -CommandType Application -ErrorAction Stop | Select-Object -First 1
            Write-Host "Generating an Ed25519 SSH key at $privatePath. Enter a passphrase when prompted."
            & $sshKeygen.Source -t ed25519 -C $Email -f $privatePath
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath "$privatePath.pub" -PathType Leaf)) {
                throw 'ssh-keygen did not create the requested public key.'
            }
            $publicKey = (Get-Content -LiteralPath "$privatePath.pub" -Raw).Trim()
            return [pscustomobject]@{
                PublicKey   = $publicKey
                IdentityFile = "~/.ssh/id_ed25519_$PersonaName"
                Generated   = $true
            }
        }

        $publicKey = $answer.Trim()
        $publicKeyPath = $null
        if (Test-Path -LiteralPath $publicKey -PathType Leaf) {
            $publicKeyPath = (Resolve-Path -LiteralPath $publicKey).Path
            $publicKey = (Get-Content -LiteralPath $publicKeyPath -Raw).Trim()
        }
        if ($publicKey -match '^(?:ssh-(?:ed25519|rsa)|ecdsa-sha2-nistp\d+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+\S+(?:\s+.*)?$') {
            $identityFile = $null
            if ($publicKeyPath) {
                $privateCandidate = $publicKeyPath -replace '\.pub$', ''
                if (Test-Path -LiteralPath $privateCandidate -PathType Leaf) {
                    $homeRoot = [IO.Path]::GetFullPath($HOME).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
                    $fullPrivatePath = [IO.Path]::GetFullPath($privateCandidate)
                    if ($fullPrivatePath.StartsWith($homeRoot, [StringComparison]::OrdinalIgnoreCase)) {
                        $relativePath = $fullPrivatePath.Substring($homeRoot.Length).Replace('\', '/')
                        $identityFile = "~/$relativePath"
                    } else {
                        $identityFile = $fullPrivatePath.Replace('\', '/')
                    }
                }
            }
            return [pscustomobject]@{
                PublicKey    = $publicKey
                IdentityFile = $identityFile
                Generated    = $false
            }
        }
        Write-Host 'That is not a supported SSH public-key line or readable .pub file.'
    }
}

function Add-PersonaSopsRules {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$PersonaName,
        [Parameter(Mandatory)][string[]]$Recipients
    )

    $newline = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $trimmed = $Text.TrimEnd("`r", "`n")
    $recipientLines = $Recipients | ForEach-Object { "          - $_" }
    $rules = @(
        ''
        "  - path_regex: (^|[/\\])personas[/\\]$PersonaName\.yaml$"
        '    unencrypted_regex: ^(persona|secret_backend|secret_key)$'
        '    key_groups:'
        '      - age:'
        $recipientLines
        ''
        "  - path_regex: (^|[/\\])personas[/\\]$PersonaName\.apm\.yaml$"
        '    key_groups:'
        '      - age:'
        $recipientLines
    ) -join $newline
    $fallbackRule = [regex]::Match($Text, '(?m)^  # Default rule for any other encrypted files')
    if ($fallbackRule.Success) {
        $prefix = $Text.Substring(0, $fallbackRule.Index).TrimEnd("`r", "`n")
        $suffix = $Text.Substring($fallbackRule.Index).TrimStart("`r", "`n")
        $updatedText = $prefix + $rules + $newline + $suffix
    } else {
        $updatedText = $trimmed + $rules + $newline
    }
    Write-NewUtf8File -Path "$Path.persona-new" -Content $updatedText
    Move-Item -LiteralPath "$Path.persona-new" -Destination $Path -Force
}

$repoRoot = if ($env:PERSONA_DOTFILES_DIR) { $env:PERSONA_DOTFILES_DIR } else { Join-Path $HOME 'dotfiles' }
$repoRoot = [IO.Path]::GetFullPath($repoRoot)
Push-Location -LiteralPath $repoRoot
$keychainConfigPath = $null
$ageSecretKey = $null
$ageKeygenOutput = $null
$storedKeyOutput = $null
$gopassOutput = $null

try {
    if ([string]::IsNullOrWhiteSpace($Name) -and $args.Count -gt 0) {
        $Name = [string]$args[0]
    }
    if ([string]::IsNullOrWhiteSpace($Name)) {
        $Name = Read-Host 'New persona name (lowercase letters, numbers, and hyphens)'
    }
    $Name = $Name.Trim()
    if ($Name -notmatch '^[a-z0-9][a-z0-9-]*$') {
        throw "Invalid persona name '$Name'. Use lowercase letters, numbers, and hyphens."
    }

    $backend = Get-ConfiguredBackend
    if ($backend -eq '1password') {
        throw "persona:new does not create $backend age-key items yet. Its safe, create-only CLI input/API contract is not verified; no persona files or keys were created. Use local or gopass, or create the vault item securely before using persona:apply."
    }

    $personaFile = Join-Path $repoRoot "personas/$Name.yaml"
    $apmFile = Join-Path $repoRoot "personas/$Name.apm.yaml"
    $fnoxFile = Join-Path $repoRoot "personas/$Name.fnox.toml"
    $sopsConfigPath = Join-Path $repoRoot '.sops.yaml'
    foreach ($path in @($personaFile, $apmFile, $fnoxFile)) {
        if (Test-Path -LiteralPath $path) {
            throw "Refusing to overwrite existing persona file: $path"
        }
    }
    if (-not (Test-Path -LiteralPath $sopsConfigPath -PathType Leaf)) {
        throw "SOPS recipient policy file not found: $sopsConfigPath"
    }

    $sopsConfigText = [IO.File]::ReadAllText($sopsConfigPath)
    $personaRulePattern = "(?m)^\s*-\s*path_regex:\s*.*personas[/\\]$([regex]::Escape($Name))\\\.yaml"
    if ([regex]::IsMatch($sopsConfigText, $personaRulePattern)) {
        throw "A SOPS creation rule for persona '$Name' already exists; refusing to modify it."
    }
    $adminRecipients = @(Get-AdminAgeRecipients -DotfilesDir $repoRoot)

    $gitName = Read-Host 'Git name'
    if ([string]::IsNullOrWhiteSpace($gitName) -or $gitName -match '[\r\n]') {
        throw 'Git name must be a non-empty single line.'
    }
    $gitEmail = Read-Host 'Git email'
    if ($gitEmail -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') {
        throw 'Enter a valid email address for Git identity.'
    }

    $gopassReference = "personas/$Name/age-key"
    $gopassCommand = $null
    if ($backend -eq 'gopass') {
        $gopassMount = (Read-Host 'Optional gopass mount (leave blank for the default store)').Trim().Trim('/')
        if ($gopassMount) {
            if ($gopassMount -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._/-]*$' -or $gopassMount -match '(^|/)\.\.?(/|$)') {
                throw 'Invalid gopass mount.'
            }
            $gopassReference = "$gopassMount/$gopassReference"
        }
        $gopassCommand = Get-Command gopass -CommandType Application -ErrorAction Stop | Select-Object -First 1
        $gopassProbe = & $gopassCommand.Source show -o $gopassReference 2>$null
        $gopassProbeExit = $LASTEXITCODE
        $gopassProbe = $null
        if ($gopassProbeExit -eq 0) {
            throw "gopass entry '$gopassReference' already exists; refusing to overwrite it."
        }
    }

    $bitwardenItem = "persona-$Name-age-key"
    $bitwardenCommand = $null
    $bitwardenSession = $null
    if ($backend -eq 'bitwarden') {
        # Items are created with the official bw CLI; rbw can read them afterwards.
        $bitwardenCommand = Get-Command bw -CommandType Application -ErrorAction Stop | Select-Object -First 1
        $bitwardenSession = Get-BitwardenSession -Bw $bitwardenCommand.Source
        if ((Find-BitwardenItem -Bw $bitwardenCommand.Source -Session $bitwardenSession -Name $bitwardenItem).Count -gt 0) {
            throw "Bitwarden item '$bitwardenItem' already exists; refusing to add a second one."
        }
    }

    $sshKey = Get-SshPublicKey -Email $gitEmail.Trim() -PersonaName $Name
    if ($sshKey.PublicKey -notmatch '^(?:ssh-(?:ed25519|rsa)|ecdsa-sha2-nistp\d+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+\S+(?:\s+.*)?$') {
        throw 'The selected SSH public key is invalid.'
    }

    $keychainService = if ($env:PERSONA_KEYCHAIN_SERVICE) { $env:PERSONA_KEYCHAIN_SERVICE } else { 'fnox-global' }
    $keychainAccount = if ($env:PERSONA_KEYCHAIN_ACCOUNT) { $env:PERSONA_KEYCHAIN_ACCOUNT } else { 'age-key' }
    $keychainConfigPath = Join-Path ([IO.Path]::GetTempPath()) "fnox-persona-new-$([Guid]::NewGuid().ToString('N')).toml"
    $keychainConfigText = @"
#:schema https://fnox.jdx.dev/schema.json

if_missing = "error"
$(Get-KeychainProviderToml -Name 'keychain' -Service $keychainService -TouchId $false)

[secrets]
AGE_IDENTITY = { provider = "keychain", value = $(ConvertTo-TomlString -Value $keychainAccount) }
"@
    Write-NewUtf8File -Path $keychainConfigPath -Content (($keychainConfigText.TrimEnd() + "`n"))

    $ageKeygenOutput = & age-keygen 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw 'age-keygen failed; no persona files were created.'
    }
    $ageSecretKey = Get-AgeSecretFromText -Text ($ageKeygenOutput -join "`n")
    $ageKeygenOutput = $null
    if (-not $ageSecretKey) {
        throw 'age-keygen did not return a parseable private identity; no persona files were created.'
    }

    $agePublicKey = Get-AgePublicKey -SecretKey $ageSecretKey
    if ($agePublicKey -notmatch '^age1[a-z0-9]+$') {
        throw 'Could not derive a valid public recipient from the age identity.'
    }
    if ($agePublicKey -in $adminRecipients) {
        throw 'The generated age key unexpectedly matches an existing admin recipient.'
    }

    Write-Warning "Storing this identity replaces any existing keychain entry $keychainService/$keychainAccount."
    $ageSecretKey | Invoke-FnoxIsolated --no-daemon -c $keychainConfigPath set AGE_IDENTITY --provider keychain --key-name $keychainAccount 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Could not store the generated age identity in the OS keychain ($keychainService/$keychainAccount); no persona files were created."
    }
    $storedKeyOutput = Invoke-FnoxIsolated --no-daemon -c $keychainConfigPath get AGE_IDENTITY 2>$null
    if ($LASTEXITCODE -ne 0 -or (Get-AgeSecretFromText -Text ($storedKeyOutput -join "`n")) -ne $ageSecretKey) {
        throw "Could not verify the age identity in the OS keychain ($keychainService/$keychainAccount); no persona files were created."
    }

    if ($backend -eq 'gopass') {
        $ageSecretKey | & $gopassCommand.Source insert --multiline $gopassReference 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "gopass could not store '$gopassReference' without force; the age identity remains only in the OS keychain. No persona files were created."
        }
        $gopassOutput = & $gopassCommand.Source show -o $gopassReference 2>$null
        if ($LASTEXITCODE -ne 0 -or (Get-AgeSecretFromText -Text ($gopassOutput -join "`n")) -ne $ageSecretKey) {
            throw "Could not verify gopass entry '$gopassReference'; the age identity remains in the OS keychain. No persona files were created."
        }
        $gopassOutput = $null
    }

    if ($backend -eq 'bitwarden') {
        try {
            New-BitwardenAgeKeyItem -Bw $bitwardenCommand.Source -Session $bitwardenSession -Name $bitwardenItem -PersonaName $Name -SecretKey $ageSecretKey | Out-Null
        } catch {
            throw "$($_.Exception.Message) The age identity remains in the OS keychain. No persona files were created."
        }
    }

    $recipients = @($agePublicKey) + $adminRecipients | Select-Object -Unique
    Add-PersonaSopsRules -Path $sopsConfigPath -Text $sopsConfigText -PersonaName $Name -Recipients $recipients

    $yamlLines = [System.Collections.Generic.List[string]]::new()
    $yamlLines.Add("persona: $(ConvertTo-YamlString -Value $Name)")
    $yamlLines.Add("secret_backend: $(ConvertTo-YamlString -Value $backend)")
    $secretReference = switch ($backend) {
        'gopass' { $gopassReference }
        'bitwarden' { "$bitwardenItem/password" }
        default { $keychainAccount }
    }
    $yamlLines.Add("secret_key: $(ConvertTo-YamlString -Value $secretReference)")
    $yamlLines.Add('age:')
    $yamlLines.Add('  public_keys:')
    $yamlLines.Add("    - $(ConvertTo-YamlString -Value $agePublicKey)")
    $yamlLines.Add('git:')
    $yamlLines.Add("  name: $(ConvertTo-YamlString -Value $gitName.Trim())")
    $yamlLines.Add("  email: $(ConvertTo-YamlString -Value $gitEmail.Trim())")
    $yamlLines.Add("  signing_key: $(ConvertTo-YamlString -Value $sshKey.PublicKey)")
    $yamlLines.Add('ssh:')
    $yamlLines.Add('  keys:')
    $yamlLines.Add('    - name: primary')
    $yamlLines.Add("      public_key: $(ConvertTo-YamlString -Value $sshKey.PublicKey)")
    $yamlLines.Add('      signing: true')
    $yamlLines.Add('      authorized: true')
    if ($sshKey.IdentityFile) {
        $yamlLines.Add("      identity_file: $(ConvertTo-YamlString -Value $sshKey.IdentityFile)")
        if ($backend -in @('gopass', 'bitwarden') -and $sshKey.Generated) {
            $yamlLines.Add('      hosts:')
            $yamlLines.Add('        - "*"')
            $yamlLines.Add('      identities_only: true')
        }
    }
    $yamlLines.Add('backend:')
    if ($backend -eq 'gopass') {
        $yamlLines.Add('  {}')
    } elseif ($backend -eq 'bitwarden') {
        $yamlLines.Add('  client: bw')
    } else {
        $yamlLines.Add('  ssh_dir: "~/.ssh"')
    }
    $personaYaml = ($yamlLines -join "`n") + "`n"

    $apmYaml = Get-DefaultPersonaApmManifest -Name $Name
    Protect-PersonaYaml -Text $personaYaml -InputName "personas/$Name.yaml" -OutputPath $personaFile
    Protect-PersonaYaml -Text $apmYaml -InputName "personas/$Name.apm.yaml" -OutputPath $apmFile

    $fnoxText = @"
#:schema https://fnox.jdx.dev/schema.json

# Add only provider references here; secret values remain in fnox's machine-owned store.
[secrets]
"@
    Write-NewUtf8File -Path $fnoxFile -Content (($fnoxText.TrimEnd() + "`n"))

    Write-Host "Created encrypted persona '$Name' (backend=$backend)."
    Write-Host "The age private identity is stored in $keychainService/$keychainAccount; it was not written to the repository or a plaintext key file."
    if ($backend -eq 'gopass') {
        Write-Host "The same identity was also stored at gopass:$gopassReference."
    }
    if ($backend -eq 'bitwarden') {
        Write-Host "The same identity was also stored as the password of the Bitwarden item '$bitwardenItem'."
    }
    Write-Host "Run mise vars persona=$Name, then mise bootstrap, to configure this machine."
    Write-Host 'The shared persona template derives DOTFILES_ACTIVE_PERSONA from vars.persona and manages the persona fnox/APM links.'
} finally {
    $ageSecretKey = $null
    $ageKeygenOutput = $null
    $storedKeyOutput = $null
    $gopassOutput = $null
    $bitwardenSession = $null
    if ($keychainConfigPath -and (Test-Path -LiteralPath $keychainConfigPath)) {
        Remove-Item -LiteralPath $keychainConfigPath -Force -ErrorAction SilentlyContinue
    }
    Pop-Location
}
