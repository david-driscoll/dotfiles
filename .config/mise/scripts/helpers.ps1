# Shared helpers for mise PowerShell tasks (persona:*).
# Dot-source from a task:  . (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')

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
        if ($trimmed -match '^AGE-SECRET-KEY-(PQ-)?1[A-Z0-9]+$') {
            return $trimmed
        }
    }
    return $null
}

function Get-AgeSecretsFromText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    # Classic X25519 (AGE-SECRET-KEY-1...) and post-quantum hybrid (AGE-SECRET-KEY-PQ-1...) identities.
    return @($Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^AGE-SECRET-KEY-(PQ-)?1[A-Z0-9]+$' })
}

function Get-AgePublicKey {
    param([Parameter(Mandatory)][string]$SecretKey)
    $pub = $SecretKey | & age-keygen -y 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return ([string]($pub | Select-Object -First 1)).Trim()
}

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

function Get-AdminAgeRecipients {
    param([Parameter(Mandatory)][string]$DotfilesDir)

    $neoPath = Join-Path $DotfilesDir 'personas/neo.yaml'
    if (-not (Test-Path -LiteralPath $neoPath -PathType Leaf)) {
        throw "Neo persona not found: $neoPath"
    }
    $recipients = @(Get-SopsAgeRecipients -Path $neoPath)
    if ($recipients.Count -eq 0) { throw "No admin age recipients found in $neoPath." }

    # SOPS recipient metadata is not authenticated until decryption. Keep the
    # tracked policy as an independent check before trusting these recipients.
    $policyPath = Join-Path $DotfilesDir '.sops.yaml'
    $policyJson = & yq -o=json '[.creation_rules[] | select(.key_groups | anchor == "neo") | .key_groups[].age[]]' $policyPath
    if ($LASTEXITCODE -ne 0) { throw "Failed to read the neo admin policy from $policyPath." }
    $policyRecipients = @(($policyJson | ConvertFrom-Json) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    if ($policyRecipients.Count -eq 0 -or
        @(Compare-Object -ReferenceObject $policyRecipients -DifferenceObject $recipients).Count -gt 0) {
        throw "Recipient policy violation: $neoPath does not match the neo admin recipients in $policyPath."
    }
    return $recipients
}

function Get-FnoxExecutable {
    $command = Get-Command fnox -CommandType Application -ErrorAction Stop | Select-Object -First 1
    if ((Split-Path -Leaf (Split-Path -Parent $command.Source)) -eq 'shims') {
        # A mise shim re-applies [env], overriding our isolated FNOX_* values.
        $path = & mise which fnox 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $path) { throw 'Could not resolve the fnox executable through mise.' }
        return ([string]$path).Trim()
    }
    return $command.Source
}

# Run fnox against a throwaway config without loading the user's global
# ~/.config/fnox/config.toml. Before persona:apply has written
# config.local.toml, the global config references `default_provider = "age"`
# with no [providers.age], so any fnox call that loads it fails.
function Invoke-FnoxIsolated {
    $isolatedDir = Join-Path ([IO.Path]::GetTempPath()) ("fnox-isolated-{0}" -f [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $isolatedDir -Force | Out-Null
    $prevConfigDir = $env:FNOX_CONFIG_DIR
    $prevProfile = $env:FNOX_PROFILE
    # Call the fnox executable, never the `fnox` function that `fnox activate
    # pwsh` defines in profiles: that wrapper cannot take pipeline input, so
    # `$key | fnox set ...` fails under a profile-loading pwsh (e.g. mise tasks).
    $fnoxExe = Get-FnoxExecutable
    try {
        $env:FNOX_CONFIG_DIR = $isolatedDir
        Remove-Item Env:\FNOX_PROFILE -ErrorAction SilentlyContinue
        $input | & $fnoxExe @args
    } finally {
        if ($null -ne $prevProfile) { $env:FNOX_PROFILE = $prevProfile } else { Remove-Item Env:\FNOX_PROFILE -ErrorAction SilentlyContinue }
        if ($null -ne $prevConfigDir) { $env:FNOX_CONFIG_DIR = $prevConfigDir } else { Remove-Item Env:\FNOX_CONFIG_DIR -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $isolatedDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Return the first candidate secret key whose public key is in -Recipients.
# Non-matching keys are recorded in -Rejected as "<source>: <public key>".
function Select-MatchingAgeKey {
    param(
        [string[]]$Candidates,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string[]]$Recipients,
        [System.Collections.Generic.List[string]]$Rejected
    )
    foreach ($candidate in $Candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        $pub = Get-AgePublicKey -SecretKey $candidate
        if ($pub -and $Recipients -contains $pub) {
            return $candidate
        }
        if ($null -ne $Rejected) {
            $Rejected.Add("${Source}: $(if ($pub) { $pub } else { '<unparseable key>' })")
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# External vault lookup + interactive key-source prompts
# ---------------------------------------------------------------------------

# True when we can ask the user questions: stdin is a terminal, not CI, and
# PERSONA_NONINTERACTIVE is not set (PERSONA_INTERACTIVE=1 forces prompts on). mise only connects stdin to tasks that
# run with `raw` (see `#MISE raw=true` in the persona tasks).
function Test-PersonaInteractive {
    if ($env:PERSONA_NONINTERACTIVE -eq '1') { return $false }
    if ($env:PERSONA_INTERACTIVE -eq '1') { return $true }
    if ($env:CI) { return $false }
    try { return -not [Console]::IsInputRedirected } catch { return $false }
}

function Read-PersonaValue {
    param([Parameter(Mandatory)][string]$Prompt, [string]$Default)
    $suffix = if ($Default) { " [$Default]" } else { '' }
    $answer = Read-Host "$Prompt$suffix"
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return $answer.Trim()
}

# Normalised description of where to fetch the age key from. Built from the
# PERSONA_KEY_* env vars or from Read-PersonaKeySource.
function New-PersonaKeySource {
    param(
        [Parameter(Mandatory)][string]$Provider,
        [string]$Ref,
        [string]$OpVault,
        [string]$BwClient,
        [string]$GopassMount
    )
    $prov = $Provider.Trim().ToLowerInvariant()
    if ($prov -eq 'op') { $prov = '1password' }
    if ($prov -notin @('1password', 'bitwarden', 'gopass')) {
        throw "Unsupported PERSONA_KEY_PROVIDER '$Provider' (expected 1password, op, bitwarden, or gopass)."
    }
    return [pscustomobject]@{
        Provider    = $prov
        Ref         = if ($Ref) { $Ref.Trim() } else { '' }
        OpVault     = $OpVault
        BwClient    = if ($BwClient) { $BwClient } else { 'bw' }
        GopassMount = $GopassMount
    }
}

function Get-PersonaKeySourceFromEnv {
    if (-not $env:PERSONA_KEY_PROVIDER -or -not $env:PERSONA_KEY_REF) { return $null }
    return New-PersonaKeySource -Provider $env:PERSONA_KEY_PROVIDER -Ref $env:PERSONA_KEY_REF `
        -OpVault $env:PERSONA_OP_VAULT -BwClient $env:PERSONA_BW_CLIENT -GopassMount $env:PERSONA_GOPASS_MOUNT
}

# Env var lines that reproduce a key source non-interactively next time.
function Format-PersonaKeySourceEnv {
    param([Parameter(Mandatory)]$Source)
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add("PERSONA_KEY_PROVIDER=$($Source.Provider)")
    if ($Source.Provider -eq '1password' -and $Source.OpVault) { $parts.Add("PERSONA_OP_VAULT='$($Source.OpVault)'") }
    if ($Source.Provider -eq 'bitwarden' -and $Source.BwClient -ne 'bw') { $parts.Add("PERSONA_BW_CLIENT=$($Source.BwClient)") }
    if ($Source.Provider -eq 'gopass' -and $Source.GopassMount) { $parts.Add("PERSONA_GOPASS_MOUNT='$($Source.GopassMount)'") }
    $parts.Add("PERSONA_KEY_REF='$($Source.Ref)'")
    return ($parts -join ' ')
}

# Read the keys .sops.yaml leaves in plaintext (persona, secret_backend,
# secret_key) without decrypting. Returns
# [pscustomobject]@{ Persona; Backend; Source } where Source is a key source
# for 1password/bitwarden/gopass backends with a secret_key, else $null.
function Get-PersonaPlaintextHeader {
    param([Parameter(Mandatory)][string]$PersonaFile)
    $json = & yq -o=json '{"persona": .persona, "secret_backend": .secret_backend, "secret_key": .secret_key}' $PersonaFile 2>$null
    if ($LASTEXITCODE -ne 0) { return [pscustomobject]@{ Persona = $null; Backend = $null; Source = $null } }
    $raw = $json | ConvertFrom-Json
    $clean = {
        param($v)
        $text = if ($null -eq $v) { '' } else { ([string]$v).Trim() }
        # Older files encrypt these keys; treat ENC[...] as absent.
        if ($text -eq '' -or $text.StartsWith('ENC[')) { return $null }
        return $text
    }
    $persona = & $clean $raw.persona
    $backend = & $clean $raw.secret_backend
    $secretKey = & $clean $raw.secret_key

    $source = $null
    if ($backend -and $secretKey -and $backend.ToLowerInvariant() -in @('1password', 'op', 'bitwarden', 'gopass')) {
        $source = New-PersonaKeySource -Provider $backend -Ref $secretKey `
            -OpVault $env:PERSONA_OP_VAULT `
            -BwClient $env:PERSONA_BW_CLIENT -GopassMount $env:PERSONA_GOPASS_MOUNT
    }
    return [pscustomobject]@{ Persona = $persona; Backend = $backend; Source = $source }
}

# Ask which secret manager holds the age key, then the fields that manager
# needs. Returns a key source, a [pscustomobject]@{ Provider = 'paste'; Key = ... },
# or $null if the user chose to skip.
function Read-PersonaKeySource {
    param([string]$Reason = 'decrypt the persona', $Suggested)

    # Defaults come from -Suggested (e.g. the persona's plaintext header).
    $sugProvider = if ($Suggested) { $Suggested.Provider } else { '' }
    $sugRef = if ($Suggested) { $Suggested.Ref } else { '' }
    $sugItem = ''; $sugField = ''
    if ($sugRef -match '^([^/]+)/(.+)$') { $sugItem = $Matches[1]; $sugField = $Matches[2] } elseif ($sugRef) { $sugItem = $sugRef }
    $defaultChoice = switch ($sugProvider) { 'bitwarden' { '2' } 'gopass' { '3' } default { '1' } }

    Write-Host ''
    Write-Host "No usable age private key was found to $Reason."
    Write-Host 'Where is the key stored?'
    Write-Host '  1) 1Password'
    Write-Host '  2) Bitwarden'
    Write-Host '  3) gopass'
    Write-Host '  4) Paste the AGE-SECRET-KEY-1... or AGE-SECRET-KEY-PQ-1... value'
    Write-Host '  5) Skip'
    $choice = Read-PersonaValue -Prompt 'Choice' -Default $defaultChoice

    switch ($choice.ToLowerInvariant()) {
        { $_ -in '1', '1password', 'op' } {
            if (-not (Get-Command op -ErrorAction SilentlyContinue)) {
                Write-Warning "The 1Password CLI ('op') is not on PATH; the lookup will fail until it is installed."
            }
            $vault = Read-PersonaValue -Prompt '1Password vault' -Default $(if ($Suggested -and $Suggested.OpVault) { $Suggested.OpVault } elseif ($env:PERSONA_OP_VAULT) { $env:PERSONA_OP_VAULT } else { '' })
            $item = Read-PersonaValue -Prompt '1Password item name' -Default $(if ($sugProvider -eq '1password' -and $sugItem) { $sugItem } else { 'age.key' })
            $field = Read-PersonaValue -Prompt 'Field holding the key' -Default $(if ($sugProvider -eq '1password' -and $sugField) { $sugField } else { 'credential' })
            return New-PersonaKeySource -Provider '1password' -OpVault $vault -Ref "$item/$field"
        }
        { $_ -in '2', 'bitwarden', 'bw' } {
            $client = Read-PersonaValue -Prompt 'Bitwarden client (bw or rbw)' -Default $(if ($env:PERSONA_BW_CLIENT) { $env:PERSONA_BW_CLIENT } else { 'bw' })
            if (-not (Get-Command $client -ErrorAction SilentlyContinue)) {
                Write-Warning "'$client' is not on PATH; the lookup will fail until it is installed."
            } elseif ($client -eq 'bw' -and -not $env:BW_SESSION) {
                Write-Warning "BW_SESSION is not set. If the vault is locked, run 'bw unlock' and export BW_SESSION first."
            }
            $item = Read-PersonaValue -Prompt 'Bitwarden item name' -Default $(if ($sugProvider -eq 'bitwarden' -and $sugItem) { $sugItem } else { 'age.key' })
            $field = Read-PersonaValue -Prompt 'Field (blank = password; e.g. notes or a custom field)' -Default $(if ($sugProvider -eq 'bitwarden') { $sugField } else { '' })
            $ref = if ($field) { "$item/$field" } else { $item }
            return New-PersonaKeySource -Provider 'bitwarden' -BwClient $client -Ref $ref
        }
        { $_ -in '3', 'gopass' } {
            if (-not (Get-Command gopass -ErrorAction SilentlyContinue)) {
                Write-Warning "'gopass' is not on PATH; the lookup will fail until it is installed."
            }
            $mount = Read-PersonaValue -Prompt 'gopass mount (blank = root store)' -Default $env:PERSONA_GOPASS_MOUNT
            $path = Read-PersonaValue -Prompt 'gopass entry path' -Default $(if ($sugProvider -eq 'gopass' -and $sugRef) { $sugRef } else { 'age/key' })
            return New-PersonaKeySource -Provider 'gopass' -GopassMount $mount -Ref $path
        }
        { $_ -in '4', 'paste' } {
            $secure = Read-Host 'Paste AGE-SECRET-KEY-1... or AGE-SECRET-KEY-PQ-1... (input hidden)' -AsSecureString
            $plain = [System.Net.NetworkCredential]::new('', $secure).Password
            return [pscustomobject]@{ Provider = 'paste'; Key = $plain }
        }
        default { return $null }
    }
}

# Fetch candidate age secret keys from a vault through fnox. Returns
# [pscustomobject]@{ Keys = string[]; Error = string|null; Label = string }.
# Interactive lookups let the vault CLI prompt (e.g. 1Password unlock).
function Get-AgeKeysFromVault {
    param([Parameter(Mandatory)]$Source, [switch]$Interactive)

    $label = "$($Source.Provider):$($Source.Ref)"
    if ([string]::IsNullOrWhiteSpace($Source.Ref)) {
        return [pscustomobject]@{ Keys = @(); Error = 'empty reference'; Label = $label }
    }
    if ($Source.Provider -eq '1password' -and -not $Source.OpVault -and $Source.Ref -notmatch '^op://[^/]+/[^/]+/.+') {
        return [pscustomobject]@{ Keys = @(); Error = "no 1Password vault: write secret_key as op://<vault>/<item>/<field>, or set PERSONA_OP_VAULT"; Label = $label }
    }
    $providerLines = switch ($Source.Provider) {
        '1password' {
            'type = "1password"'
            if ($Source.OpVault) { "vault = $(ConvertTo-TomlString -Value $Source.OpVault)" }
        }
        'bitwarden' {
            'type = "bitwarden"'
            "backend = $(ConvertTo-TomlString -Value $Source.BwClient)"
        }
        'gopass' {
            'type = "gopass"'
            if ($Source.GopassMount) { "mount = $(ConvertTo-TomlString -Value $Source.GopassMount)" }
        }
    }
    $tmpCfg = Join-Path ([IO.Path]::GetTempPath()) ("fnox-vault-read-{0}.toml" -f [Guid]::NewGuid().ToString('N'))
    try {
        @(
            '#:schema https://fnox.jdx.dev/schema.json'
            ''
            'if_missing = "error"'
            '[providers.v]'
            $providerLines
            '[secrets]'
            "AGE_IDENTITY = { provider = `"v`", value = $(ConvertTo-TomlString -Value $Source.Ref) }"
        ) -join "`n" | Set-Content -LiteralPath $tmpCfg -Encoding utf8NoBOM

        return Get-AgeKeysFromFnoxConfig -Path $tmpCfg -Secret 'AGE_IDENTITY' -Label $label -Interactive:$Interactive
    } finally {
        Remove-Item -LiteralPath $tmpCfg -Force -ErrorAction SilentlyContinue
    }
}

# Read one secret through a fnox config file and return the age keys in it, as
# [pscustomobject]@{ Keys; Error; Label }. Nothing but that file is loaded.
function Get-AgeKeysFromFnoxConfig {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Secret, [Parameter(Mandatory)][string]$Label, [switch]$Interactive)
    $fnoxArgs = @('--no-daemon')
    if (-not $Interactive) { $fnoxArgs += '--non-interactive' }
    $fnoxArgs += @('-c', $Path, 'get', $Secret)
    $out = Invoke-FnoxIsolated @fnoxArgs 2>&1
    $code = $LASTEXITCODE
    $text = ($out | ForEach-Object { "$_" }) -join "`n"
    $keys = Get-AgeSecretsFromText -Text $text
    if ($code -ne 0 -or $keys.Count -eq 0) {
        $msg = if ($code -ne 0) { ($text -replace 'AGE-SECRET-KEY-(PQ-)?1[A-Z0-9]+', '<redacted>').Trim() } else { 'value is not an AGE-SECRET-KEY-1... or AGE-SECRET-KEY-PQ-1... key' }
        return [pscustomobject]@{ Keys = @(); Error = $msg; Label = $Label }
    }
    return [pscustomobject]@{ Keys = $keys; Error = $null; Label = $Label }
}

# Prompt until a key passes -Accept (a scriptblock taking the candidate keys and
# a source label, returning the chosen key or $null), or the user skips.
function Read-AgeKeyInteractively {
    param(
        [Parameter(Mandatory)][scriptblock]$Accept,
        [string]$Reason = 'decrypt the persona',
        [string]$LogPrefix = '[persona]',
        $Suggested
    )
    while ($true) {
        $source = Read-PersonaKeySource -Reason $Reason -Suggested $Suggested
        if (-not $source) { return $null }

        if ($source.Provider -eq 'paste') {
            $key = & $Accept (Get-AgeSecretsFromText -Text $source.Key) 'prompt:paste'
            if ($key) { return $key }
            Write-Warning "$LogPrefix The pasted value is not a usable key here."
            continue
        }

        $result = Get-AgeKeysFromVault -Source $source -Interactive
        if ($result.Error) {
            Write-Warning "$LogPrefix Lookup of $($result.Label) failed: $($result.Error)"
            continue
        }
        $key = & $Accept $result.Keys "vault:$($result.Label)"
        if ($key) {
            Write-Host "$LogPrefix Found the key. To skip this prompt next time, set:"
            Write-Host "    $(Format-PersonaKeySourceEnv -Source $source)"
            return $key
        }
        Write-Warning "$LogPrefix $($result.Label) holds a key, but it is not usable here."
    }
}

# ---------------------------------------------------------------------------
# OS keychain (fnox keychain provider) + macOS Touch ID
# ---------------------------------------------------------------------------

# fnox's Touch ID support needs the signed Fnox.app helper in /Applications,
# ~/Applications, or beside the fnox binary, or fnox running from inside it
# (mise installs the Touch ID build on macOS: .../Fnox.app/Contents/MacOS/fnox); without it every protected read
# fails with a missing-entitlement error. Returns the helper path or $null.
function Find-FnoxTouchIdHelper {
    $candidates = [System.Collections.Generic.List[string]]::new()
    $candidates.Add('/Applications/Fnox.app')
    $candidates.Add((Join-Path $HOME 'Applications/Fnox.app'))
    $fnoxPaths = [System.Collections.Generic.List[string]]::new()
    if (Get-Command mise -ErrorAction SilentlyContinue) {
        $miseFnox = & mise which fnox 2>$null
        if ($LASTEXITCODE -eq 0 -and $miseFnox) { $fnoxPaths.Add(([string]$miseFnox).Trim()) }
    }
    $cmd = Get-Command fnox -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $fnoxPaths.Add($cmd.Source) }
    foreach ($p in $fnoxPaths) {
        $item = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
        $resolved = if ($item -and $item.ResolvedTarget) { [string]$item.ResolvedTarget } else { $p }
        foreach ($bin in @($p, $resolved) | Select-Object -Unique) {
            # fnox installed as the Touch ID build itself: .../Fnox.app/Contents/MacOS/fnox
            if ($bin -match '^(.+\.app)/Contents/MacOS/[^/]+$') { $candidates.Add($Matches[1]) }
            $candidates.Add((Join-Path (Split-Path -Parent $bin) 'Fnox.app'))
        }
    }
    foreach ($c in ($candidates | Select-Object -Unique)) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}

# Whether the keychain provider should use Touch ID. macOS only.
# PERSONA_KEYCHAIN_TOUCH_ID: '1' forces on, '0' forces off, unset = on when
# the Fnox.app helper is installed.
function Test-FnoxTouchIdEnabled {
    param([string]$Platform = $(if ($IsMacOS) { 'macos' } else { 'other' }))
    if ($Platform -ne 'macos') { return $false }
    switch ($env:PERSONA_KEYCHAIN_TOUCH_ID) {
        '0' { return $false }
        '1' { return $true }
    }
    return [bool](Find-FnoxTouchIdHelper)
}

# TOML for a fnox keychain provider block.
function Get-KeychainProviderToml {
    param(
        [string]$Name = 'keychain',
        [Parameter(Mandatory)][string]$Service,
        [bool]$TouchId
    )
    $lines = @(
        "[providers.$Name]"
        'type = "keychain"'
        "service = $(ConvertTo-TomlString -Value $Service)"
    )
    if ($TouchId) { $lines += 'touch_id = true' }
    return ($lines -join "`n")
}

# ---------------------------------------------------------------------------
# Generated files
# ---------------------------------------------------------------------------

function Get-DefaultPersonaApmManifest {
    <#
    .SYNOPSIS
        The APM user manifest for a persona that has none of its own: default targets, no dependencies.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name
    )
    $lines = @(
        "name: $Name"
        'version: 1.0.0'
        "description: APM user manifest for the $Name persona"
        'targets:'
        '  - claude'
        '  - copilot'
        '  - opencode'
        '  - gemini'
        '  - antigravity'
        'dependencies:'
        '  apm: []'
        '  mcp: []'
        'includes: auto'
        'scripts: {}'
    )
    return (($lines -join "`n") + "`n")
}

function Test-ApmManifestRestorable {
    <#
    .SYNOPSIS
        True when replacing a user APM manifest loses nothing the dotfiles repo can't recreate.
    .DESCRIPTION
        That is the case for a generated persona manifest (first line says so) and for a file
        byte-identical to the default (.apm/apm.yml) or a plaintext persona manifest
        (personas/*.apm.yml). Anything else may hold hand edits and gets backed up first.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$DotfilesDir
    )
    $firstLine = Get-Content -LiteralPath $Path -TotalCount 1 -ErrorAction SilentlyContinue
    if ($firstLine -and ($firstLine.StartsWith('# Generated by mise persona:apply') -or
        $firstLine.StartsWith('# Generated by mise apm:configure-persona'))) { return $true }
    $hash = (Get-FileHash -LiteralPath $Path).Hash
    $tracked = @(Join-Path $DotfilesDir '.apm/apm.yml')
    $personasDir = Join-Path $DotfilesDir 'personas'
    if (Test-Path -LiteralPath $personasDir) {
        $tracked += @(Get-ChildItem -LiteralPath $personasDir -Filter '*.apm.yml' -File | ForEach-Object { $_.FullName })
    }
    foreach ($candidate in $tracked) {
        if ((Test-Path -LiteralPath $candidate -PathType Leaf) -and (Get-FileHash -LiteralPath $candidate).Hash -eq $hash) { return $true }
    }
    return $false
}

function Invoke-SopsDecrypt {
    <#
    .SYNOPSIS
        Decrypt a SOPS file in memory with an age private key and return its text.
    .DESCRIPTION
        The key reaches sops through SOPS_AGE_KEY only for the duration of the call; the previous
        SOPS_AGE_KEY and SOPS_AGE_KEY_FILE are restored afterwards.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$AgeKey
    )
    $previousKey = [Environment]::GetEnvironmentVariable('SOPS_AGE_KEY')
    $previousKeyFile = [Environment]::GetEnvironmentVariable('SOPS_AGE_KEY_FILE')
    try {
        $env:SOPS_AGE_KEY = $AgeKey
        Remove-Item Env:\SOPS_AGE_KEY_FILE -ErrorAction SilentlyContinue
        $decrypted = & sops -d $Path
        if ($LASTEXITCODE -ne 0) {
            throw "sops decryption failed for $Path (exit code $LASTEXITCODE)."
        }
        return (($decrypted -join "`n") + "`n")
    } finally {
        if ($null -ne $previousKey) { $env:SOPS_AGE_KEY = $previousKey } else { Remove-Item Env:\SOPS_AGE_KEY -ErrorAction SilentlyContinue }
        if ($null -ne $previousKeyFile) { $env:SOPS_AGE_KEY_FILE = $previousKeyFile } else { Remove-Item Env:\SOPS_AGE_KEY_FILE -ErrorAction SilentlyContinue }
    }
}

function Initialize-FnoxPersonaStore {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [string]$LegacyConfig,
        [string]$LegacyStore,
        [string]$SopsProvider,
        [string]$SopsReference
    )
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    if (-not (Test-Path -LiteralPath $Path)) {
        if ($LegacyStore -and (Test-Path -LiteralPath $LegacyStore -PathType Leaf)) {
            Copy-Item -LiteralPath $LegacyStore -Destination $Path
        } else {
            Set-Content -LiteralPath $Path -Value '[secrets]' -Encoding utf8NoBOM
        }
    }
    $profileSecrets = ".profiles.$(ConvertTo-TomlString -Value $Name).secrets"
    $legacySecrets = if ($LegacyConfig) { '($legacy.secrets // {}) + ' + '($legacy.profiles.' + (ConvertTo-TomlString -Value $Name) + '.secrets // {}) + ' } else { '' }
    # Replace whole entries: deep merging can attach an old source's cache to a new reference.
    $profilePath = ".profiles.$(ConvertTo-TomlString -Value $Name)"
    $expression = '.import = (.import // [] | map(select(. != "./fnox.global.toml" and . != "./config.global.toml" and . != "./config.local.toml" and . != "./providers.local.toml" and . != "./backend.local.toml"))) | del(.import | select(length == 0)) | ' +
        ".secrets = ($legacySecrets(.secrets // {}) + ($profileSecrets // {})) | del($profileSecrets) | del($profilePath | select(length == 0)) | del(.profiles | select(length == 0))"
    $expression += ' | with(.secrets; select(has("SOPS_AGE_KEY_FILE") or has("SOPS_AGE_KEY")) |= (.SOPS_AGE_KEY = (.SOPS_AGE_KEY // .SOPS_AGE_KEY_FILE) | del(.SOPS_AGE_KEY_FILE) | del(.SOPS_AGE_KEY.as_file)))'
    if ($SopsProvider -and $SopsReference) {
        $entry = '.secrets.SOPS_AGE_KEY'
        $provider = ConvertTo-TomlString -Value $SopsProvider
        $reference = ConvertTo-TomlString -Value $SopsReference
        # A cache for a different source must never survive a key-source change.
        $expression += " | with($entry; (select(.provider != $provider or .value != $reference) |= del(.sync)) | .provider = $provider | .value = $reference | del(.default))"
    }
    $result = if ($LegacyConfig) {
        & yq eval-all -p=toml -o=toml -i ('select(fileIndex == 0) as $profile | select(fileIndex == 1) as $legacy | $profile | ' + $expression) $Path $LegacyConfig 2>&1
    } else {
        & yq -p=toml -o=toml -i $expression $Path 2>&1
    }
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to update fnox persona store '$Name' in $Path (yq exit $LASTEXITCODE)."
    }
    Write-FnoxConfig -Path $Path -Content (Get-Content -LiteralPath $Path -Raw)
}

function Write-FnoxConfig {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    if ($Content -notmatch '(?m)^#:schema https://fnox\.jdx\.dev/schema\.json\r?$') {
        $Content = "#:schema https://fnox.jdx.dev/schema.json`n`n$Content"
    }
    Write-GeneratedFile -Path $Path -Content $Content
}

# Write a generated file as a real file. If the target is a symlink (even a
# dangling one, e.g. a leftover link into the dotfiles repo), remove the link
# first so the content never lands in the link's target.
function Write-GeneratedFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    $existing = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($existing -and $existing.LinkType) {
        Remove-Item -LiteralPath $Path -Force
    }
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Set-Content -LiteralPath $Path -Value $Content -Encoding utf8NoBOM -NoNewline
}

# Where the 1Password SSH agent reads agent.toml
# (https://www.1password.dev/ssh/agent/config/):
#   Windows      %LOCALAPPDATA%\1Password\config\ssh\agent.toml
#   macOS/Linux  $XDG_CONFIG_HOME/1Password/ssh/agent.toml if XDG_CONFIG_HOME
#                is set, else ~/.config/1Password/ssh/agent.toml
# With a synthetic PERSONA_HOME the same layout is used under that home.
function Get-OnePasswordAgentConfigPath {
    param(
        [Parameter(Mandatory)][string]$Platform,
        [Parameter(Mandatory)][string]$HomeDir,
        [bool]$IsSyntheticHome
    )
    if ($Platform -eq 'windows') {
        $localAppData = if (-not $IsSyntheticHome -and $env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HomeDir 'AppData/Local' }
        return (Join-Path $localAppData '1Password/config/ssh/agent.toml')
    }
    $configHome = if (-not $IsSyntheticHome -and $env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HomeDir '.config' }
    return (Join-Path $configHome '1Password/ssh/agent.toml')
}

# --- Bitwarden item creation for persona:new (bw CLI only) -----------------
# The session token travels in BW_SESSION and the key on stdin, never in argv.

# Run bw with a session, returning its stdout lines; $LASTEXITCODE is bw's.
function Invoke-BitwardenCli {
    [CmdletBinding(PositionalBinding = $false)]
    param([Parameter(Mandatory)][string]$Bw, [string]$Session, [Parameter(ValueFromPipeline)]$InputObject, [Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
    begin { $piped = [System.Collections.Generic.List[object]]::new() }
    process { if ($null -ne $InputObject) { $piped.Add($InputObject) } }
    end {
        $previous = $env:BW_SESSION
        try {
            if ($Session) { $env:BW_SESSION = $Session }
            # Always give bw a closed stdin so it can never sit waiting for input.
            if ($piped.Count -gt 0) { $piped | & $Bw @Arguments 2>$null } else { $null | & $Bw @Arguments 2>$null }
        } finally {
            if ($null -eq $previous) { Remove-Item Env:\BW_SESSION -ErrorAction SilentlyContinue } else { $env:BW_SESSION = $previous }
        }
    }
}

# A usable session token: the one in the environment, or a fresh `bw unlock`
# (bw asks for the master password itself).
function Get-BitwardenSession {
    param([Parameter(Mandatory)][string]$Bw)
    foreach ($name in @('FNOX_BW_SESSION', 'BW_SESSION')) {
        $value = [Environment]::GetEnvironmentVariable($name, 'Process')
        if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
    }
    $status = $null
    try { $status = (($null | & $Bw status 2>$null) -join "`n" | ConvertFrom-Json).status } catch { $status = $null }
    if ($status -eq 'unauthenticated') { throw 'Bitwarden CLI is not logged in. Run `bw login`, then try again.' }
    $session = ([string](& $Bw unlock --raw)).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($session)) { throw 'Could not unlock the Bitwarden vault.' }
    return $session
}

# Ids of the vault items whose name is exactly -Name (bw's search is a substring match).
function Find-BitwardenItem {
    param([Parameter(Mandatory)][string]$Bw, [Parameter(Mandatory)][string]$Session, [Parameter(Mandatory)][string]$Name)
    $json = (Invoke-BitwardenCli -Bw $Bw -Session $Session list items --search $Name) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "Could not search the Bitwarden vault for '$Name'." }
    return @(($json | ConvertFrom-Json) | Where-Object { $_.name -ceq $Name } | ForEach-Object { [string]$_.id })
}

# Create a login item holding the age identity as its password, and read it
# back. Refuses when an item of that name exists. Returns the new item's id.
function New-BitwardenAgeKeyItem {
    param(
        [Parameter(Mandatory)][string]$Bw,
        [Parameter(Mandatory)][string]$Session,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$PersonaName,
        [Parameter(Mandatory)][string]$SecretKey
    )
    if ($Name -match '/') { throw "Bitwarden item name '$Name' must not contain '/' (fnox splits item/field there)." }
    Invoke-BitwardenCli -Bw $Bw -Session $Session sync | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not sync the Bitwarden vault.' }
    if ((Find-BitwardenItem -Bw $Bw -Session $Session -Name $Name).Count -gt 0) {
        throw "Bitwarden item '$Name' already exists; refusing to add a second one."
    }
    $item = (Invoke-BitwardenCli -Bw $Bw -Session $Session get template item) -join "`n" | ConvertFrom-Json -AsHashtable
    if ($LASTEXITCODE -ne 0 -or -not $item) { throw 'Could not read the Bitwarden item template.' }
    $item.type = 1
    $item.name = $Name
    $item.notes = "age identity for the dotfiles persona '$PersonaName' (created by mise persona:new)"
    $item.login = @{ username = $PersonaName; password = $SecretKey; uris = @(); totp = $null }
    $item.Remove('secureNote'); $item.Remove('card'); $item.Remove('identity'); $item.Remove('sshKey')
    $encoded = ($item | ConvertTo-Json -Depth 10 -Compress) | Invoke-BitwardenCli -Bw $Bw -Session $Session encode
    $item = $null
    if ($LASTEXITCODE -ne 0 -or -not $encoded) { throw 'bw could not encode the new item.' }
    $created = ($encoded | Invoke-BitwardenCli -Bw $Bw -Session $Session create item) -join "`n"
    $encoded = $null
    if ($LASTEXITCODE -ne 0) { throw "bw could not create the item '$Name'." }
    $id = [string]($created | ConvertFrom-Json).id
    $created = $null
    if ([string]::IsNullOrWhiteSpace($id)) { throw "bw did not report an id for the new item '$Name'." }
    $stored = (Invoke-BitwardenCli -Bw $Bw -Session $Session get password $id) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $stored.Trim() -cne $SecretKey) {
        throw "Could not verify the Bitwarden item '$Name' (id $id) after creating it."
    }
    return $id
}
