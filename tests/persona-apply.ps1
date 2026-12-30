#!/usr/bin/env pwsh
# Runs .config/mise/scripts/persona-apply.ps1 end to end in a throwaway home:
# real mise, sops, age, yq and fnox, throwaway age keys, a fake gopass, and no
# OS keychain. HOME points at the throwaway home, so the real one is never
# written; the last check confirms that.
#
# What it covers: the no-persona skip, name and recipient-policy rejection, key
# resolution (env, age.txt, the persona's own vault reference through the
# first-stage fnox providers), the machine-owned fnox config (imports, key
# reference, secrets kept across a re-apply and not carried to another
# persona), and the mise environment selection. The contents of the rendered
# git, SSH and fnox provider files are covered by tests/persona-templates.ps1.

$ErrorActionPreference = 'Stop'

if ($IsWindows) {
    Write-Output 'Skipped: this suite needs symbolic links and a POSIX shell for its fake gopass.'
    exit 0
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$realHome = $HOME
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "persona-apply-$([Guid]::NewGuid().ToString('N'))"
$testHome = Join-Path $testRoot 'home'
$dotfiles = Join-Path $testHome 'dotfiles'
$workDir = Join-Path $testRoot 'work'
$fakeBin = Join-Path $testRoot 'fakebin'
$fnoxDir = Join-Path $testHome '.config/fnox'
$stateDir = Join-Path $testHome '.local/state/dotfiles'
$applyScript = Join-Path $dotfiles '.config/mise/scripts/persona-apply.ps1'
$pwshPath = (Get-Process -Id $PID).Path

function Assert-That {
    param([bool]$Condition, [string]$Message, [string]$Detail)
    if (-not $Condition) { throw "FAILED: $Message`n$Detail" }
    Write-Output "ok - $Message"
}

# Unset when the value is null: .NET would store an empty string instead.
function Set-TestEnv {
    param([string]$Name, [AllowNull()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue } else { Set-Item -LiteralPath "Env:$Name" -Value $Value }
}

function Get-FileState {
    param([string[]]$Path)
    return ($Path | ForEach-Object {
        if (Test-Path -LiteralPath $_ -PathType Leaf) { "$_ $((Get-FileHash -LiteralPath $_).Hash)" } else { "$_ absent" }
    }) -join "`n"
}

function New-AgeKeyPair {
    # Classic keys keep the fixtures small; post-quantum handling is covered by the template tests.
    $text = (& age-keygen -pq=false 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "age-keygen failed: $text" }
    return [pscustomobject]@{
        PublicKey = [regex]::Match($text, '(?m)^#\s*public key:\s*(age1[a-z0-9]+)\s*$').Groups[1].Value
        SecretKey = [regex]::Match($text, '(?m)^(AGE-SECRET-KEY-1[A-Z0-9]+)\s*$').Groups[1].Value
    }
}

# The real tools, resolved before the environment is isolated.
$toolDirs = foreach ($tool in @('mise', 'sops', 'yq', 'fnox', 'age-keygen', 'git')) {
    $path = (Get-Command $tool -CommandType Application -All -ErrorAction SilentlyContinue |
        Where-Object { (Split-Path -Leaf (Split-Path -Parent $_.Source)) -ne 'shims' } | Select-Object -First 1).Source
    if (-not $path) { $path = "$(& mise which $tool 2>$null)".Trim() }
    if (-not $path) { throw "This suite needs '$tool' on PATH (run it through mise)." }
    Split-Path -Parent $path
}

$realFiles = @('.gitconfig.machine', '.ssh/config.persona', '.config/fnox/config.toml', '.config/fnox/providers.local.toml', '.local/state/dotfiles/persona.json') |
    ForEach-Object { Join-Path $realHome $_ }
$realBefore = Get-FileState -Path $realFiles

# Everything the script and the tools read from the environment.
$managedEnv = @(
    'HOME', 'USERPROFILE', 'PATH', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME',
    'MISE_CONFIG_DIR', 'MISE_DATA_DIR', 'MISE_STATE_DIR', 'MISE_CACHE_DIR', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_ENV', 'MISE_YES', 'MISE_AUTO_INSTALL',
    'FNOX_CONFIG_DIR', 'FNOX_PROFILE', 'FNOX_AGE_KEY', 'FNOX_AGE_KEY_FILE', 'SOPS_AGE_KEY', 'SOPS_AGE_KEY_FILE', 'SOPS_AGE_KEY_CMD', 'SOPS_AGE_RECIPIENTS',
    'PERSONA', 'PERSONA_HOME', 'PERSONA_DOTFILES_DIR', 'PERSONA_OS_OVERRIDE', 'PERSONA_SKIP_KEYCHAIN', 'PERSONA_NONINTERACTIVE', 'PERSONA_INTERACTIVE',
    'PERSONA_SKIP_1MCP_RUNTIME', 'PERSONA_1MCP_EXECUTABLE', 'PERSONA_KEYCHAIN_TOUCH_ID', 'PERSONA_KEYCHAIN_SERVICE', 'PERSONA_KEYCHAIN_ACCOUNT', 'PERSONA_KEY_PROVIDER', 'PERSONA_KEY_REF',
    'PERSONA_OP_VAULT', 'PERSONA_BW_CLIENT', 'PERSONA_GOPASS_MOUNT', 'WSL_DISTRO_NAME', 'FAKE_GOPASS_FAIL', 'DOTFILES_ACTIVE_PERSONA', 'PERSONA_SECRET_BACKEND'
)
$savedEnv = @{}
foreach ($name in $managedEnv) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

# Run the script as the bootstrap hook would, with extra environment for one run.
function Invoke-Apply {
    param([string]$Persona, [hashtable]$With = @{}, [string]$From = $workDir)
    $names = @('PERSONA') + @($With.Keys)
    $previous = @{}
    foreach ($name in $names) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    Push-Location -LiteralPath $From
    try {
        Set-TestEnv -Name 'PERSONA' -Value $Persona
        foreach ($name in $With.Keys) { Set-TestEnv -Name $name -Value $With[$name] }
        $output = ($null | & $pwshPath -NoProfile -File $applyScript 2>&1 | ForEach-Object { "$_" }) -join "`n"
        return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $output }
    } finally {
        Pop-Location
        foreach ($name in $names) { Set-TestEnv -Name $name -Value $previous[$name] }
    }
}

function Invoke-Fnox {
    Push-Location -LiteralPath $workDir
    try { return ($input | & fnox --no-daemon @args 2>&1 | ForEach-Object { "$_" }) -join "`n" } finally { Pop-Location }
}

function Invoke-Mise {
    Push-Location -LiteralPath $workDir
    try { return ($null | & mise @args 2>&1 | ForEach-Object { "$_" }) -join "`n" } finally { Pop-Location }
}

try {
    New-Item -ItemType Directory -Path $workDir, $fakeBin, (Join-Path $dotfiles 'personas'), (Join-Path $dotfiles '.config'), (Join-Path $testHome '.config/mise') -Force | Out-Null

    # A copy of what persona setup reads from the repository, at ~/dotfiles of the throwaway home.
    Copy-Item -LiteralPath (Join-Path $repoRoot '.config/mise') -Destination (Join-Path $dotfiles '.config/mise') -Recurse
    Copy-Item -LiteralPath (Join-Path $repoRoot '.config/fnox') -Destination (Join-Path $dotfiles '.config/fnox') -Recurse
    Copy-Item -LiteralPath (Join-Path $repoRoot 'personas/templates') -Destination (Join-Path $dotfiles 'personas/templates') -Recurse
    New-Item -ItemType Directory -Path (Join-Path $dotfiles 'mcp') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot 'mcp/1mcp') -Destination (Join-Path $dotfiles 'mcp/1mcp') -Recurse
    Get-ChildItem -LiteralPath (Join-Path $dotfiles '.config/mise') -Force -Filter '*.local.toml' | Remove-Item -Force
    foreach ($name in @('config.toml', 'miserc.toml')) {
        Copy-Item -LiteralPath (Join-Path $dotfiles ".config/mise/$name") -Destination (Join-Path $testHome ".config/mise/$name")
    }

    foreach ($name in $managedEnv) { Set-TestEnv -Name $name -Value $null }
    $env:HOME = $testHome
    $env:USERPROFILE = $testHome
    $env:PATH = (@($fakeBin) + @($toolDirs | Select-Object -Unique) + @('/usr/bin', '/bin', '/usr/sbin', '/sbin')) -join [IO.Path]::PathSeparator
    $env:MISE_CONFIG_DIR = Join-Path $testHome '.config/mise'
    $env:MISE_DATA_DIR = Join-Path $testRoot 'mise-data'
    $env:MISE_STATE_DIR = Join-Path $testRoot 'mise-state'
    $env:MISE_CACHE_DIR = Join-Path $testRoot 'mise-cache'
    $env:MISE_YES = '1'
    $env:MISE_AUTO_INSTALL = 'false'
    # Never the login session's launchd or the OS keychain, and never a prompt.
    $env:PERSONA_OS_OVERRIDE = 'linux'
    $env:PERSONA_SKIP_KEYCHAIN = '1'
    $env:PERSONA_NONINTERACTIVE = '1'
    # Render the 1MCP hub's files but never start a hub from a test.
    $env:PERSONA_SKIP_1MCP_RUNTIME = '1'

    # Throwaway keys and encrypted personas under a test recipient policy.
    $admin = New-AgeKeyPair; $morpheus = New-AgeKeyPair; $trinity = New-AgeKeyPair; $lock = New-AgeKeyPair; $stranger = New-AgeKeyPair
    $policy = [System.Collections.Generic.List[string]]::new()
    $policy.Add('creation_rules:')
    $policy.Add('  - path_regex: (^|[/\\])personas[/\\]neo\.yaml$')
    $policy.Add('    unencrypted_regex: ^(persona|secret_backend|secret_key)$')
    $policy.Add('    key_groups: &neo')
    $policy.Add('      - age:')
    $policy.Add("          - $($admin.PublicKey)")
    foreach ($entry in @(@('morpheus', $morpheus), @('trinity', $trinity), @('commander-lock', $lock), @('cypher', $stranger), @('oracle', $morpheus))) {
        $policy.Add("  - path_regex: (^|[/\\])personas[/\\]$([regex]::Escape($entry[0]))\.yaml$")
        $policy.Add('    unencrypted_regex: ^(persona|secret_backend|secret_key)$')
        $policy.Add('    key_groups:')
        $policy.Add('      - age:')
        $policy.Add("          - $($entry[1].PublicKey)")
        $policy.Add("          - $($admin.PublicKey)")
        if ($entry[0] -eq 'cypher') { $policy.Add("          - $($lock.PublicKey)") }
    }
    $sopsConfig = Join-Path $dotfiles '.sops.yaml'
    Set-Content -LiteralPath $sopsConfig -Value $policy -Encoding utf8NoBOM

    function New-TestPersona {
        param([string]$Name, [string]$Backend, [string]$SecretKey, [string]$PublicKey, [string]$Extra = '', [string]$DeclaredName)
        $declared = if ($DeclaredName) { $DeclaredName } else { $Name }
        $target = Join-Path $dotfiles "personas/$Name.yaml"
        Set-Content -LiteralPath $target -Encoding utf8NoBOM -Value @"
persona: $declared
secret_backend: $Backend
secret_key: $SecretKey
age:
  public_keys:
    - $PublicKey
git:
  name: $Name
  email: $Name@example.com
ssh:
  keys:
    - name: primary
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyFor$($Name.Replace('-', ''))
      signing: true
      authorized: true
$Extra
"@
        $result = (& sops --config $sopsConfig encrypt -i $target 2>&1) -join "`n"
        if ($LASTEXITCODE -ne 0) { throw "sops could not encrypt the $Name fixture: $result" }
        Set-Content -LiteralPath (Join-Path $dotfiles "personas/$Name.fnox.toml") -Encoding utf8NoBOM -Value "#:schema https://fnox.jdx.dev/schema.json`n`n[secrets]`n"
    }
    New-TestPersona -Name 'neo' -Backend 'local' -SecretKey 'age-key' -PublicKey $admin.PublicKey
    New-TestPersona -Name 'trinity' -Backend 'local' -SecretKey 'age-key' -PublicKey $trinity.PublicKey
    New-TestPersona -Name 'morpheus' -Backend 'gopass' -SecretKey 'age/morpheus' -PublicKey $morpheus.PublicKey -Extra "backend:`n  mount: ship-store"
    New-TestPersona -Name 'commander-lock' -Backend 'bitwarden' -SecretKey 'Age Key/password' -PublicKey $lock.PublicKey -Extra "backend:`n  client: rbw"
    New-TestPersona -Name 'cypher' -Backend 'local' -SecretKey 'age-key' -PublicKey $stranger.PublicKey
    New-TestPersona -Name 'oracle' -Backend 'gopass' -SecretKey 'age/morpheus' -PublicKey $morpheus.PublicKey -DeclaredName 'morpheus'

    # A fake gopass that serves only morpheus's key, and records what it was asked.
    $gopassLog = Join-Path $testRoot 'gopass-calls.log'
    $morpheusKeyFile = Join-Path $testRoot 'morpheus.key'
    Set-Content -LiteralPath $morpheusKeyFile -Value $morpheus.SecretKey -Encoding utf8NoBOM
    Set-Content -LiteralPath (Join-Path $fakeBin 'gopass') -Encoding utf8NoBOM -Value @"
#!/bin/sh
echo "`$*" >> '$gopassLog'
[ -n "`$FAKE_GOPASS_FAIL" ] && { echo 'entry not found' >&2; exit 1; }
case "`$*" in *age/morpheus*) cat '$morpheusKeyFile' ;; *) echo 'entry not found' >&2; exit 1 ;; esac
"@
    & chmod +x (Join-Path $fakeBin 'gopass')

    # What `mise bootstrap` lays down before the hook runs.
    # Absolute targets: pwsh would expand a leading ~ to the real home it started with.
    $seedTargets = @('.config/mise/conf.d/backends', '.config/fnox/config.toml', '.config/fnox/config.global.toml', '.config/fnox/config.local.toml', '.config/fnox/providers.local.toml') |
        ForEach-Object { "$testHome/$_" }
    $seed = Invoke-Mise dot apply --yes --force @seedTargets
    Assert-That ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $fnoxDir 'config.toml'))) 'the base dotfiles apply in the throwaway home' $seed
    $baseState = Get-FileState -Path @((Join-Path $fnoxDir 'config.toml'), (Join-Path $fnoxDir 'providers.local.toml'))

    # --- Nothing selected, bad names, and the recipient policy -----------------
    $run = Invoke-Apply -Persona ''
    Assert-That ($run.Code -eq 0 -and $run.Output -match 'No persona selected' -and (Get-FileState -Path @((Join-Path $fnoxDir 'config.toml'), (Join-Path $fnoxDir 'providers.local.toml'))) -eq $baseState) 'no persona selected: nothing is changed' $run.Output
    $run = Invoke-Apply -Persona 'Bad_Name'
    Assert-That ($run.Code -ne 0 -and $run.Output -match 'Invalid PERSONA name') 'an invalid persona name is refused' $run.Output
    $run = Invoke-Apply -Persona 'nobody'
    Assert-That ($run.Code -ne 0 -and $run.Output -match 'Persona file not found') 'a persona without a file is refused' $run.Output
    $run = Invoke-Apply -Persona 'oracle' -With @{ SOPS_AGE_KEY = $morpheus.SecretKey }
    Assert-That ($run.Code -ne 0 -and $run.Output -match "declares persona 'morpheus'") 'a file that declares a different persona is refused' $run.Output
    $run = Invoke-Apply -Persona 'cypher' -With @{ SOPS_AGE_KEY = $stranger.SecretKey }
    Assert-That ($run.Code -ne 0 -and $run.Output -match 'Recipient policy violation' -and $run.Output.Contains($lock.PublicKey)) 'a recipient that is neither the persona nor the admin is refused' $run.Output
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $stateDir 'persona.json'))) 'a refused persona leaves no decrypted data behind'
    Assert-That ((Invoke-Mise vars persona).Trim() -eq '') 'a refused persona is not saved as the selected one'

    # --- Local backend: key from ~/.config/fnox/age.txt ------------------------
    $run = Invoke-Apply -Persona 'trinity'
    Assert-That ($run.Code -ne 0 -and $run.Output -match 'No age private key matching' -and $run.Output -notmatch 'AGE-SECRET-KEY') 'without a key the run stops and prints no secret' $run.Output
    Set-Content -LiteralPath (Join-Path $fnoxDir 'age.txt') -Value $trinity.SecretKey -Encoding utf8NoBOM
    # From inside the checkout, as install.sh runs the first bootstrap of a new
    # home: there the repository's own mise config outranks the persona's.
    $result = Get-ChildItem -LiteralPath (Join-Path $dotfiles '.config/mise') -Filter '*.toml' | ForEach-Object { & mise trust --quiet $_.FullName 2>&1 }
    Assert-That -Condition ($LASTEXITCODE -eq 0) -Message 'the checkout is trusted, as install.sh does' -Detail ($result -join "`n")
    $run = Invoke-Apply -Persona 'trinity' -From $dotfiles
    Assert-That -Condition ($run.Code -eq 0 -and $run.Output -match "Applied persona 'trinity' \(backend=local") -Message 'the local persona applies from inside the checkout with the key from age.txt' -Detail $run.Output
    Assert-That ($run.Output -notmatch 'AGE-SECRET-KEY') 'the run prints no secret key'

    $personaData = Get-Content -LiteralPath (Join-Path $stateDir 'persona.json') -Raw | ConvertFrom-Json
    $machine = Get-Content -LiteralPath (Join-Path $stateDir 'persona-machine.json') -Raw | ConvertFrom-Json
    Assert-That ($personaData.persona -eq 'trinity' -and $personaData.git.email -eq 'trinity@example.com') 'the decrypted persona is handed to the templates'
    Assert-That ($machine.age_file_identity -eq $true -and $machine.keychain_ready -eq $false -and $machine.touch_id -eq $false -and $machine.sops_provider -eq '') 'the machine facts record a usable age.txt and no keychain' ($machine | ConvertTo-Json)
    Assert-That ((Get-Content -LiteralPath (Join-Path $testHome '.gitconfig.machine') -Raw) -match 'email = trinity@example.com') 'mise rendered the git identity'
    Assert-That ((Get-Content -LiteralPath (Join-Path $testHome '.ssh/config.persona') -Raw) -match 'trinity / local / linux') 'mise rendered the SSH config'

    $machineConfig = Get-Content -LiteralPath (Join-Path $fnoxDir 'config.toml') -Raw
    Assert-That ($machineConfig.Contains('# Generated by mise persona:apply (trinity / local)') -and $machineConfig -match '(?m)^import = \["\./providers\.local\.toml", "\./config\.global\.toml", "\./config\.local\.toml"\]$') 'the machine fnox config imports the providers first' $machineConfig
    Assert-That ($machineConfig -notmatch '\[providers') 'the machine fnox config holds no providers'
    Assert-That ($machineConfig -match 'SOPS_AGE_KEY' -and $machineConfig -notmatch 'AGE-SECRET-KEY') 'the local age key is stored only as ciphertext' $machineConfig
    Assert-That ((Invoke-Fnox get SOPS_AGE_KEY).Trim() -ceq $trinity.SecretKey) 'fnox decrypts the stored age key through the layered config'
    foreach ($name in @('config.local.toml', 'config.global.toml', 'backend.local.toml')) {
        Assert-That ((Get-Item -LiteralPath (Join-Path $fnoxDir $name) -Force).LinkType -eq 'SymbolicLink') "$name is a mise-managed symlink"
    }
    Assert-That ((Get-Item -LiteralPath (Join-Path $fnoxDir 'config.local.toml') -Force).Target -like '*personas/trinity.fnox.toml') 'config.local.toml points at the persona store'
    $providerList = Invoke-Fnox provider list
    Assert-That ($providerList -match '(?m)^age\b' -and $providerList -match '(?m)^persona-keychain\b') 'fnox loads the rendered providers' $providerList

    Assert-That ((Invoke-Mise vars persona).Trim() -eq 'trinity') 'the applied persona is saved in mise vars'
    $hubDir = Join-Path $testHome '.config/1mcp'
    $hubState = Get-Content -LiteralPath (Join-Path $hubDir 'dotfiles-state.json') -Raw | ConvertFrom-Json
    $hubConfig = Get-Content -LiteralPath (Join-Path $hubDir 'mcp.json') -Raw | ConvertFrom-Json -AsHashtable
    Assert-That ($run.Output -match '\[1mcp\] Rendered' -and $hubState.persona -eq 'trinity' -and $hubConfig.mcpServers.Contains('microsoft-learn') -and $hubConfig.mcpTemplates.Contains('mise')) 'the 1MCP hub is rendered from the shared inventory for the persona' -Detail $run.Output
    $miserc = Get-Content -LiteralPath (Join-Path $testHome '.config/mise/miserc.local.toml') -Raw
    Assert-That ($miserc -match 'computer = \["trinity", "backend-local"\]') 'miserc.local.toml selects the persona and its backend layer' $miserc
    $miseEnv = Invoke-Mise env --json | ConvertFrom-Json
    Assert-That ($miseEnv.PERSONA_SECRET_BACKEND -eq 'local' -and $miseEnv.DOTFILES_ACTIVE_PERSONA -eq 'trinity' -and $miseEnv.SOPS_AGE_KEY_CMD -eq 'fnox get SOPS_AGE_KEY' -and -not $miseEnv.FNOX_PROFILE) 'mise env carries the backend layer and no fnox profile' ($miseEnv | ConvertTo-Json)

    # --- Re-apply: machine secrets stay --------------------------------------
    $result = 'kept-value' | Invoke-Fnox set --global DEMO_SECRET
    Assert-That ($LASTEXITCODE -eq 0 -and (Get-Content -LiteralPath (Join-Path $fnoxDir 'config.toml') -Raw) -match 'DEMO_SECRET') 'fnox set --global writes to the machine config' $result
    Assert-That ((Get-Content -LiteralPath (Join-Path $dotfiles 'personas/trinity.fnox.toml') -Raw) -notmatch 'DEMO_SECRET') 'and not to the persona store in the repository'
    # The way the 1MCP hub stores its generated admin password: piped, never an argument.
    $result = 'piped-value' | Invoke-Fnox set --global PIPED_SECRET --description 'piped'
    Assert-That ($LASTEXITCODE -eq 0 -and (Invoke-Fnox get PIPED_SECRET).Trim() -eq 'piped-value') 'fnox set --global stores a value piped on stdin' -Detail $result
    $run = Invoke-Apply -Persona ''
    Assert-That ($run.Code -eq 0 -and $run.Output -match "Applied persona 'trinity'") 'with no PERSONA the saved persona is applied again' $run.Output
    Assert-That ((Invoke-Fnox get DEMO_SECRET).Trim() -eq 'kept-value') 'a machine secret survives a re-apply'
    Assert-That ((Invoke-Fnox get SOPS_AGE_KEY).Trim() -ceq $trinity.SecretKey) 'the stored age key still decrypts after a re-apply'
    Assert-That (@(Get-ChildItem -LiteralPath $fnoxDir -Filter 'config.toml.persona-backup-*').Count -ge 1) 'the previous machine config is backed up'

    # --- gopass: the persona's own vault reference, through the first stage ---
    # age.txt still holds trinity's key; it must be passed over, not used.
    $run = Invoke-Apply -Persona 'morpheus' -With @{ FAKE_GOPASS_FAIL = '1' }
    Assert-That ($run.Code -ne 0 -and $run.Output -match 'No age private key matching' -and $run.Output.Contains($trinity.PublicKey) -and $run.Output -match 'gopass:age/morpheus') 'a failed vault lookup stops the run and names the key that did not fit' $run.Output
    Assert-That ((Invoke-Mise vars persona).Trim() -eq 'trinity') 'a failed switch keeps the previously saved persona'
    $firstStage = Get-Content -LiteralPath (Join-Path $fnoxDir 'providers.local.toml') -Raw
    Assert-That ($firstStage -match '(?m)^\[providers\.gopass\]' -and $firstStage -match 'SOPS_AGE_KEY = \{ provider = "gopass", value = "age/morpheus" \}' -and $firstStage -notmatch 'providers\.age') 'mise rendered the first-stage providers from the plaintext header' $firstStage

    Remove-Item -LiteralPath $gopassLog -Force -ErrorAction SilentlyContinue
    $run = Invoke-Apply -Persona 'morpheus'
    Assert-That ($run.Code -eq 0 -and $run.Output -match "Applied persona 'morpheus' \(backend=gopass" -and $run.Output -match 'Using age key from gopass:age/morpheus') 'the gopass persona applies with the key fnox fetched from the vault' $run.Output
    Assert-That ((Get-Content -LiteralPath $gopassLog -Raw) -match 'age/morpheus') 'gopass was asked for the reference in the persona file'
    $machineConfig = Get-Content -LiteralPath (Join-Path $fnoxDir 'config.toml') -Raw
    Assert-That ($machineConfig.Contains('# Generated by mise persona:apply (morpheus / gopass)') -and $machineConfig -match 'SOPS_AGE_KEY = \{ provider = "gopass", value = "age/morpheus" \}') 'the machine config points SOPS_AGE_KEY at the vault' $machineConfig
    Assert-That ($machineConfig -notmatch 'DEMO_SECRET') "another persona's machine secrets are not carried over" $machineConfig
    $providers = Get-Content -LiteralPath (Join-Path $fnoxDir 'providers.local.toml') -Raw
    Assert-That ($providers -match '(?m)^mount = "ship-store"$' -and $providers -match '(?m)^\[providers\.age\]') 'the full providers replace the first stage, with the decrypted mount' $providers
    Assert-That ((Get-Item -LiteralPath (Join-Path $fnoxDir 'config.local.toml') -Force).Target -like '*personas/morpheus.fnox.toml') 'config.local.toml now points at the new persona store'
    Assert-That ((Invoke-Mise vars persona).Trim() -eq 'morpheus' -and (Get-Content -LiteralPath (Join-Path $testHome '.config/mise/miserc.local.toml') -Raw) -match '"morpheus", "backend-gopass"') 'the switch is saved and selects the gopass layer'
    Assert-That ((Get-Content -LiteralPath (Join-Path $testHome '.gitconfig.machine') -Raw) -match 'email = morpheus@example.com') 'the git identity follows the switch'

    # --- Bitwarden: key from the environment ----------------------------------
    $run = Invoke-Apply -Persona 'commander-lock' -With @{ SOPS_AGE_KEY = $lock.SecretKey }
    Assert-That ($run.Code -eq 0 -and $run.Output -match "Applied persona 'commander-lock' \(backend=bitwarden") 'the Bitwarden persona applies with SOPS_AGE_KEY from the environment' $run.Output
    $providers = Get-Content -LiteralPath (Join-Path $fnoxDir 'providers.local.toml') -Raw
    Assert-That ($providers -match '(?m)^backend = "rbw"$' -and $providers -match 'SOPS_AGE_KEY = \{ provider = "bitwarden", value = "Age Key/password" \}') 'its providers use the decrypted Bitwarden client' $providers
    Assert-That ((Get-Content -LiteralPath (Join-Path $testHome '.ssh/config.persona') -Raw) -match 'IdentityAgent "~/\.bitwarden-ssh-agent\.sock"') 'its SSH config uses the socket the Bitwarden layer found'
    Assert-That ((Invoke-Mise env --json | ConvertFrom-Json).SSH_AUTH_SOCK -eq "$testHome/.bitwarden-ssh-agent.sock") 'mise env sets SSH_AUTH_SOCK from the Bitwarden layer'

    # --- The real home was never touched --------------------------------------
    Assert-That ((Get-FileState -Path $realFiles) -eq $realBefore) 'the real home is unchanged'

    Write-Output 'Persona apply tests passed.'
} finally {
    foreach ($name in $managedEnv) { Set-TestEnv -Name $name -Value $savedEnv[$name] }
    if (-not $env:PERSONA_TEST_KEEP) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue } else { Write-Output "kept $testRoot" }
}
