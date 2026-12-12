<#
.SYNOPSIS
    Exercises persona store migration and native fnox reads, writes and sync
    with disposable age keys. Skips only symlink assertions when unavailable.
.EXAMPLE
    pwsh -NoProfile -File tests\fnox-persona.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot '.config/mise/scripts/helpers.ps1')
. (Join-Path $repoRoot '.config/mise/scripts/1mcp.ps1')
$fnoxExe = Get-FnoxExecutable
$toolDirectories = @($fnoxExe)
foreach ($tool in @('yq', 'age-keygen', 'sops')) {
    $toolPath = & mise which $tool
    if ($LASTEXITCODE -ne 0) { throw "Cannot find the installed $tool executable." }
    $toolDirectories += ([string]$toolPath).Trim()
}

function Assert-Profile {
    param([bool]$Condition, [string]$Message, [string]$Details)
    if (-not $Condition) { throw "FAIL: $Message`n$Details" }
    Write-Output "PASS: $Message"
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) "fnox-persona-$([Guid]::NewGuid().ToString('N'))"
$savedEnv = @{}
foreach ($name in @('FNOX_CONFIG_DIR', 'FNOX_PROFILE', 'FNOX_AGE_KEY', 'FNOX_AGE_KEY_FILE', 'FNOX_AGE_IDENTITY', 'FNOX_NO_DEFAULTS', 'MCP_FIXTURE',
        'SOPS_AGE_KEY', 'SOPS_AGE_KEY_FILE', 'SOPS_AGE_KEY_CMD', 'MISE_CONFIG_DIR', 'MISE_STATE_DIR', 'MISE_CACHE_DIR',
        'MISE_GLOBAL_CONFIG_ROOT', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_ENV', 'MISE_AUTO_ENV', 'MISE_AUTO_INSTALL', 'PATH',
        'PERSONA', 'PERSONA_HOME', 'PERSONA_DOTFILES_DIR', 'PERSONA_ADMIN_AGE_KEY', 'PERSONA_SKIP_KEYCHAIN',
        'PERSONA_NONINTERACTIVE', 'PERSONA_KEYCHAIN_TOUCH_ID', 'PERSONA_OS_OVERRIDE')) {
    $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name)
    Remove-Item -LiteralPath "Env:\$name" -ErrorAction SilentlyContinue
}
$env:PATH = ((@($toolDirectories | ForEach-Object { Split-Path -Parent $_ } | Select-Object -Unique) + @($savedEnv.PATH)) -join [IO.Path]::PathSeparator)
try {
    $configDir = Join-Path $testRoot 'config'
    $workDir = Join-Path $testRoot 'work'
    New-Item -ItemType Directory -Path $configDir, $workDir -Force | Out-Null
    $env:FNOX_CONFIG_DIR = $configDir
    $env:MISE_CONFIG_DIR = Join-Path $testRoot 'mise'
    $env:MISE_STATE_DIR = Join-Path $testRoot 'mise-state'
    $env:MISE_CACHE_DIR = Join-Path $testRoot 'mise-cache'
    $env:MISE_GLOBAL_CONFIG_ROOT = $testRoot
    $env:MISE_AUTO_INSTALL = 'false'
    New-Item -ItemType Directory -Path (Join-Path $env:MISE_CONFIG_DIR 'conf.d') -Force | Out-Null
    $emptyProfile = Join-Path $testRoot 'empty.toml'
    Initialize-FnoxPersonaStore -Path $emptyProfile -Name 'empty'
    $empty = ((& yq -p=toml -o=json '.' $emptyProfile) -join "`n") | ConvertFrom-Json
    Assert-Profile (-not $empty.secrets.PSObject.Properties['SOPS_AGE_KEY']) 'Initializing a store without a key source does not invent an empty secret'

    $pqKeyOutput = (& age-keygen -pq 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw 'Fixture post-quantum age key generation failed.' }
    $pqSecret = @(Get-AgeSecretsFromText -Text $pqKeyOutput)
    $pqRecipient = [regex]::Match($pqKeyOutput, 'age1pq1[a-z0-9]+').Value
    Assert-Profile ($pqSecret.Count -eq 1 -and $pqSecret[0].StartsWith('AGE-SECRET-KEY-PQ-1') -and
        (Get-AgeSecretFromText -Text $pqKeyOutput) -eq $pqSecret[0]) 'Post-quantum AGE-SECRET-KEY-PQ-1 identities are recognized'
    Assert-Profile ((Select-MatchingAgeKey -Candidates $pqSecret -Source 'fixture' -Recipients @($pqRecipient)) -eq $pqSecret[0]) 'A post-quantum identity matches its age1pq1 recipient'
    $profile = Join-Path $testRoot 'test-persona.toml'
    $legacy = Join-Path $testRoot 'legacy.toml'
    @'
[secrets]
LEGACY = { default = "legacy-fixture" }
'@ | Set-Content -LiteralPath $legacy -Encoding utf8NoBOM
    @'
[secrets]
KEEP = { provider = "bitwarden", value = "fixture/password", sync = { provider = "age", value = "fixture-ciphertext" } }
SOPS_AGE_KEY_FILE = { provider = "gopass", value = "age/fixture", as_file = true, sync = { provider = "age", value = "fixture-key-cache" } }
'@ | Set-Content -LiteralPath $profile -Encoding utf8NoBOM
    Initialize-FnoxPersonaStore -Path $profile -Name test-persona -LegacyConfig $legacy -SopsProvider gopass -SopsReference age/fixture
    $metadata = & yq -p=toml -o=json '.' $profile | ConvertFrom-Json
    Assert-Profile ($metadata.secrets.KEEP.sync.value -eq 'fixture-ciphertext' -and
        $metadata.secrets.LEGACY.default -eq 'legacy-fixture' -and
        $metadata.secrets.SOPS_AGE_KEY.sync.value -eq 'fixture-key-cache' -and
        -not $metadata.secrets.PSObject.Properties['SOPS_AGE_KEY_FILE'] -and
        -not $metadata.secrets.SOPS_AGE_KEY.PSObject.Properties['as_file']) 'Migration preserves root secrets and caches and renames the SOPS key'

    Initialize-FnoxPersonaStore -Path $profile -Name test-persona -SopsProvider bitwarden -SopsReference changed/password
    $metadata = & yq -p=toml -o=json '.secrets.SOPS_AGE_KEY' $profile | ConvertFrom-Json
    Assert-Profile ($metadata.provider -eq 'bitwarden' -and $metadata.value -eq 'changed/password' -and
        -not $metadata.PSObject.Properties['as_file'] -and -not $metadata.PSObject.Properties['sync']) 'Changed SOPS backend/reference invalidates only its stale sync cache'

    $precedence = Join-Path $testRoot 'precedence.toml'
    @'
[secrets]
SCOPED = { provider = "old", value = "old", sync = { provider = "age", value = "old-cache" } }
SOPS_AGE_KEY_FILE = { provider = "old", value = "old", sync = { provider = "age", value = "old-cache" } }
[profiles.test-persona.secrets]
SCOPED = { default = "selected" }
SOPS_AGE_KEY = { provider = "bitwarden", value = "new/password" }
'@ | Set-Content -LiteralPath $precedence -Encoding utf8NoBOM
    Initialize-FnoxPersonaStore -Path $precedence -Name test-persona -SopsProvider bitwarden -SopsReference new/password
    $metadata = & yq -p=toml -o=json '.secrets' $precedence | ConvertFrom-Json
    Assert-Profile ($metadata.SCOPED.default -eq 'selected' -and -not $metadata.SCOPED.PSObject.Properties['sync'] -and
        $metadata.SOPS_AGE_KEY.provider -eq 'bitwarden' -and -not $metadata.SOPS_AGE_KEY.PSObject.Properties['sync']) 'Existing profile entries and the direct SOPS key never inherit stale caches from legacy entries'
    $migratedStore = Join-Path $testRoot 'migrated.fnox.toml'
    $originalHash = (Get-FileHash -LiteralPath $profile).Hash
    Initialize-FnoxPersonaStore -Path $migratedStore -Name test-persona -LegacyStore $profile
    $copied = & yq -p=toml -o=json '.secrets' $migratedStore | ConvertFrom-Json
    Assert-Profile ($copied.KEEP.sync.value -eq 'fixture-ciphertext' -and
        (Get-FileHash -LiteralPath $profile).Hash -eq $originalHash) 'Migration copies the legacy store without modifying it'
    Initialize-FnoxPersonaStore -Path $migratedStore -Name test-persona -LegacyStore $precedence
    $copied = & yq -p=toml -o=json '.secrets' $migratedStore | ConvertFrom-Json
    Assert-Profile ($copied.KEEP.sync.value -eq 'fixture-ciphertext' -and -not $copied.PSObject.Properties['SCOPED']) 'Reapply does not overwrite the new store with stale legacy contents'
    $priorNamed = Join-Path $testRoot 'named.toml'
    @'
import = ["./fnox.global.toml", "./config.local.toml", "./custom.toml", "./backend.local.toml"]
[profiles.test-persona.secrets]
NAMED = { provider = "age", value = "ciphertext", sync = { provider = "age", value = "cached-ciphertext" } }
'@ | Set-Content -LiteralPath $priorNamed -Encoding utf8NoBOM
    $rootStore = Join-Path $testRoot 'root.fnox.toml'
    Initialize-FnoxPersonaStore -Path $rootStore -Name test-persona -LegacyStore $priorNamed
    $migrated = & yq -p=toml -o=json '.' $rootStore | ConvertFrom-Json
    Assert-Profile ($migrated.secrets.NAMED.sync.value -eq 'cached-ciphertext' -and
        -not $migrated.PSObject.Properties['profiles'] -and
        $migrated.import.Count -eq 1 -and
        $migrated.import[0] -eq './custom.toml' -and
        $migrated.import -contains './custom.toml' -and
        $migrated.import -notcontains './fnox.global.toml' -and
        $migrated.import -notcontains './providers.local.toml' -and
        $migrated.import -notcontains './backend.local.toml') 'Migration removes managed imports to prevent self-imports while retaining custom imports and caches'

    # Native CLI round trip, without vaults, keychain access or real secrets.
    # Classic key: released fnox (<= 1.51.0) cannot decrypt with post-quantum identities.
    $keyOutput = (& age-keygen -pq=false 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw 'Fixture age key generation failed.' }
    $env:FNOX_AGE_KEY = [regex]::Match($keyOutput, '(?m)^AGE-SECRET-KEY-1[A-Z0-9]+').Value
    $recipient = [regex]::Match($keyOutput, 'age1[a-z0-9]+').Value
    if (-not $env:FNOX_AGE_KEY -or -not $recipient) { throw 'Fixture age key parsing failed.' }
    @'
[secrets]
PROFILE_ONLY = { default = "profile-fixture" }
'@ | Set-Content -LiteralPath $profile -Encoding utf8NoBOM
    @"
import = ["./config.global.toml", "./config.local.toml"]
default_provider = "age"
[providers.age]
type = "age"
recipients = ["$recipient"]
[providers.source-age]
type = "age"
recipients = ["$recipient"]
"@ | Set-Content -LiteralPath (Join-Path $configDir 'config.toml') -Encoding utf8NoBOM
    Set-Content -LiteralPath (Join-Path $configDir 'backend.local.toml') -Value '' -Encoding utf8NoBOM
    Copy-Item -LiteralPath (Join-Path $repoRoot '.config/fnox/config.toml') -Destination (Join-Path $configDir 'config.global.toml')
    # Prevent test commands from starting the real user's daemon or audit log.
    & yq -p=toml -o=toml -i '.daemon.enabled = false | .audit.enabled = false' (Join-Path $configDir 'config.global.toml')
    if ($LASTEXITCODE -ne 0) { throw 'Failed to isolate fnox daemon/audit settings.' }
    $configPath = Join-Path $configDir 'config.toml'
    $personaPath = Join-Path $configDir 'config.local.toml'
    $canSymlink = $true
    try {
        New-Item -ItemType SymbolicLink -Path $personaPath -Target $profile -ErrorAction Stop | Out-Null
    } catch {
        if (-not $IsWindows -or $_.Exception.Message -notmatch 'privilege') { throw }
        $canSymlink = $false
        Write-Warning 'SKIP: file symlinks require Windows Developer Mode or elevation; native config tests still run.'
        Copy-Item -LiteralPath $profile -Destination $personaPath
    }

    Push-Location -LiteralPath $workDir
    try {
        $names = (& $fnoxExe --no-daemon list --sources 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $names -match 'PROFILE_ONLY') 'Global imports expose the selected store without a profile or project config' $names
        $loadedFiles = (& $fnoxExe --no-daemon config-files 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $loadedFiles -match 'config\.global\.toml' -and
            $loadedFiles -match 'config\.local\.toml') 'The machine root loads shared settings and the persona store as direct global imports' $loadedFiles
        $rootHash = (Get-FileHash -LiteralPath (Join-Path $configDir 'config.global.toml')).Hash
        $personaHash = (Get-FileHash -LiteralPath $profile).Hash
        $setOutput = 'fixture-value' | & $fnoxExe --no-daemon set --global SYNC_ME --provider source-age 2>&1
        Assert-Profile ($LASTEXITCODE -eq 0) "Native set --global succeeds ($($setOutput -join '; '))"
        $syncOutput = & $fnoxExe --no-daemon sync --global SYNC_ME --force 2>&1
        Assert-Profile ($LASTEXITCODE -eq 0) "Native sync --global succeeds ($($syncOutput -join '; '))"
        $entry = & yq -p=toml -o=json '.secrets.SYNC_ME' $configPath | ConvertFrom-Json
        Assert-Profile ($entry.provider -eq 'source-age' -and $entry.sync.provider -eq 'age' -and
            $entry.sync.value -and $entry.sync.value -ne 'fixture-value' -and
            (Get-FileHash -LiteralPath $profile).Hash -eq $personaHash) 'Native global set and sync persist ciphertext only in the machine-owned root'
        $resolved = (& $fnoxExe --no-daemon get SYNC_ME | Out-String).Trim()
        Assert-Profile ($LASTEXITCODE -eq 0 -and $resolved -eq 'fixture-value') 'Encrypted sync cache decrypts correctly'
        Assert-Profile (-not (Test-Path -LiteralPath (Join-Path $workDir 'fnox.toml')) -and
            (Get-FileHash -LiteralPath (Join-Path $configDir 'config.global.toml')).Hash -eq $rootHash) 'Global writes leave the project directory and shared config untouched'

        # Promote a reference manually, then prove sync caches only the root.
        & yq eval-all -p=toml -o=toml -i 'select(fileIndex == 0) as $persona | select(fileIndex == 1) as $machine | $persona | .secrets.IMPORTED = $machine.secrets.SYNC_ME | del(.secrets.IMPORTED.sync)' $profile $configPath
        if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare imported sync reference.' }
        if (-not $canSymlink) { Copy-Item -LiteralPath $profile -Destination $personaPath -Force }
        $personaHash = (Get-FileHash -LiteralPath $profile).Hash
        $syncOutput = & $fnoxExe --no-daemon sync --global IMPORTED --force 2>&1
        $syncExit = $LASTEXITCODE
        $imported = & yq -p=toml -o=json '.secrets.IMPORTED' $configPath | ConvertFrom-Json
        Assert-Profile ($syncExit -eq 0 -and $imported.provider -eq 'source-age' -and
            $imported.sync.provider -eq 'age' -and $imported.sync.value -and
            (Get-FileHash -LiteralPath $profile).Hash -eq $personaHash) 'Syncing a curated imported reference writes its encrypted cache only to config.toml' ($syncOutput -join "`n")

        $setOutput = $env:FNOX_AGE_KEY | & $fnoxExe --no-daemon set --global SOPS_AGE_KEY --provider age 2>&1
        Assert-Profile ($LASTEXITCODE -eq 0) 'A local SOPS key is persisted only as age ciphertext'
        $env:SOPS_AGE_KEY_CMD = 'fnox get SOPS_AGE_KEY'
        $plainFile = Join-Path $workDir 'fixture.yaml'
        $encryptedFile = Join-Path $workDir 'fixture.enc.yaml'
        Set-Content -LiteralPath $plainFile -Value 'fixture: on-demand-key' -Encoding utf8NoBOM
        $encrypted = & sops encrypt --age $recipient $plainFile 2>&1
        if ($LASTEXITCODE -ne 0) { throw 'Fixture SOPS encryption failed.' }
        Set-Content -LiteralPath $encryptedFile -Value $encrypted -Encoding utf8NoBOM
        $decrypted = (& sops decrypt $encryptedFile 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $decrypted -match 'fixture: on-demand-key') 'SOPS decrypts using SOPS_AGE_KEY_CMD and the native fnox key lookup'

        $miseConfig = Join-Path $env:MISE_CONFIG_DIR 'config.toml'
        @"
[settings]
experimental = true
[dotfiles]
$(ConvertTo-TomlString $configPath) = { content = "# machine seed", create_if_missing = true }
$(ConvertTo-TomlString $personaPath) = { content = "# persona seed", create_if_missing = true }
"@ | Set-Content -LiteralPath $miseConfig -Encoding utf8NoBOM
        $misePersonaConfig = Join-Path $env:MISE_CONFIG_DIR 'conf.d/persona/mise.local.toml'
        New-Item -ItemType Directory -Path (Split-Path -Parent $misePersonaConfig) -Force | Out-Null
        @"
[env]
_.path = $(ConvertTo-TomlValue -Value @($toolDirectories | ForEach-Object { Split-Path -Parent $_ } | Select-Object -Unique))
FNOX_CONFIG_DIR = $(ConvertTo-TomlString $configDir)
SOPS_AGE_KEY_CMD = "fnox get SOPS_AGE_KEY"
[settings.dotfiles]
windows_symlinks = true
[dotfiles]
$(ConvertTo-TomlString $personaPath) = { source = $(ConvertTo-TomlString $profile), mode = "symlink" }
"@ | Set-Content -LiteralPath $misePersonaConfig -Encoding utf8NoBOM
        $projectConfig = Join-Path $workDir 'mise.toml'
        "[secrets.fnox]`n" | Set-Content -LiteralPath $projectConfig -Encoding utf8NoBOM
        foreach ($config in @($miseConfig, $misePersonaConfig, $projectConfig)) {
            & mise trust --quiet $config
            if ($LASTEXITCODE -ne 0) { throw 'Failed to trust isolated mise configuration.' }
        }
        $plan = (& mise dot apply --dry-run --yes --force $personaPath 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $plan -match [regex]::Escape((Split-Path -Leaf $profile))) 'mise selects the persona symlink declaration over the base seed' $plan
        $miseEnvironment = (& mise env --json 2>$null) | ConvertFrom-Json
        Assert-Profile ($LASTEXITCODE -eq 0 -and -not $miseEnvironment.PSObject.Properties['FNOX_PROFILE'] -and
            $miseEnvironment.SOPS_AGE_KEY_CMD -eq 'fnox get SOPS_AGE_KEY') 'mise leaves FNOX_PROFILE unset and installs the always-on SOPS command'
        $grants = (& mise secrets ls 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $grants -match 'PROFILE_ONLY') 'Project mise secrets uses the selected store without a profile' $grants

        if ($canSymlink) {
            Remove-Item -LiteralPath $personaPath -Force
            $linkOutput = & mise dot apply --yes --force $personaPath 2>&1
            Assert-Profile ($LASTEXITCODE -eq 0 -and (Get-Item -LiteralPath $personaPath).LinkType -eq 'SymbolicLink') 'mise creates the declared persona file symlink'
            $setOutput = 'mise-fixture' | & $fnoxExe --no-daemon set --global MISE_LINK --provider source-age 2>&1
            Assert-Profile ($LASTEXITCODE -eq 0 -and (Get-Content -LiteralPath $profile -Raw) -notmatch 'MISE_LINK') 'Native writes do not update the mise-managed persona store'
            $syncOutput = & $fnoxExe --no-daemon sync --global MISE_LINK --force 2>&1
            $syncExit = $LASTEXITCODE
            $linkEntry = & yq -p=toml -o=json '.secrets.MISE_LINK' $configPath | ConvertFrom-Json
            Assert-Profile ($syncExit -eq 0 -and $linkEntry.sync.provider -eq 'age' -and
                (Get-Item -LiteralPath $personaPath).LinkType -eq 'SymbolicLink') 'Global sync keeps its cache in the root without replacing the persona link'
        }

        if ($canSymlink) {
            Assert-Profile ((Get-Item -LiteralPath $personaPath).LinkType -eq 'SymbolicLink') 'Native writes preserve the persona symlink'
            $savedProfile = Get-Content -LiteralPath $profile -Raw
            Assert-Profile ((Get-FileHash -LiteralPath $profile).Hash -eq $personaHash) 'Global writes leave the repository-side persona unchanged'
            Write-GeneratedFile -Path $personaPath -Content "# reset fixture`n"
            Assert-Profile (-not (Get-Item -LiteralPath $personaPath).LinkType -and
                (Get-Content -LiteralPath $profile -Raw) -eq $savedProfile) 'Reset unlinks the profile without changing its saved secrets'
        }

        # Two global stores must expose only the selected persona.
        $otherStore = Join-Path $testRoot 'other-persona.fnox.toml'
        "[secrets]`nOTHER_ONLY = { default = `"other-fixture`" }`n" | Set-Content -LiteralPath $otherStore -Encoding utf8NoBOM
        Copy-Item -LiteralPath $otherStore -Destination $personaPath -Force
        $names = (& $fnoxExe --no-daemon list --sources 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $names -match 'OTHER_ONLY' -and $names -notmatch 'PROFILE_ONLY') 'Switching the imported store changes the active persona without setting a profile' $names
        Copy-Item -LiteralPath $profile -Destination $personaPath -Force
        $names = (& $fnoxExe --no-daemon list --sources 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $names -match 'PROFILE_ONLY' -and $names -notmatch 'OTHER_ONLY') 'Switching back restores the original persona without changing its store' $names

        # 1MCP: real SOPS + real fnox + daemon-free Compose config, never real
        # credentials, containers, home deployment, or environment files.
        $mcpFixture = Join-Path $testRoot '1mcp-fixture'
        New-Item -ItemType Directory -Path $mcpFixture -Force | Out-Null
        $mcpStore = Join-Path $mcpFixture 'fixture.fnox.toml'
        @"
[providers.fixture-age]
type = "age"
recipients = ["$recipient"]
[secrets]
UNUSED = { provider = "not-configured", value = "must-not-resolve" }
"@ | Set-Content -LiteralPath $mcpStore -Encoding utf8NoBOM
        $setOutput = 'fixture-token-not-a-credential' | & $fnoxExe --no-daemon --config $mcpStore set MCP_FIXTURE --provider fixture-age 2>&1
        Assert-Profile ($LASTEXITCODE -eq 0) '1MCP fixture input is stored as actual age ciphertext'
        $mcpSource = Join-Path $mcpFixture 'fixture.mcp.json'
        '{"mcpServers":{"fixture":{"type":"http","url":"https://example.invalid","headers":{"Authorization":"Bearer ${MCP_FIXTURE}","X-Key":"$MCP_FIXTURE"}}}}' |
            Set-Content -LiteralPath $mcpSource -Encoding utf8NoBOM
        & sops encrypt --age $recipient -i $mcpSource
        if ($LASTEXITCODE -ne 0) { throw '1MCP fixture inventory encryption failed.' }
        $readArgs = @{ Path = $mcpSource; AgeKey = $env:FNOX_AGE_KEY; Name = 'neo'; PersonaRecipients = @($recipient); AdminRecipient = $recipient; FnoxPath = $mcpStore }
        $mcpPlan = Read-OneMcpPersona @readArgs
        Assert-Profile ($mcpPlan.RequiredEnv.Count -eq 1 -and $mcpPlan.RequiredEnv[0] -eq 'MCP_FIXTURE' -and
            $mcpPlan.Json.Contains('${MCP_FIXTURE}')) 'Both interpolation forms select one explicit persona fnox input without expanding its value'
        $mcpRuntime = Join-Path $mcpFixture 'runtime'
        Write-OneMcpDeployment -Directory $mcpRuntime -Name neo -Plan $mcpPlan `
            -FnoxPersonaPath $mcpStore -FnoxProvidersPath (Join-Path $configDir 'backend.local.toml') `
            -FnoxGlobalPath (Join-Path $configDir 'config.global.toml')
        $rendered = Get-Content -LiteralPath (Join-Path $mcpRuntime 'compose.yaml') -Raw
        Assert-Profile ($rendered.Contains('${MCP_FIXTURE:?') -and -not $rendered.Contains('fixture-token-not-a-credential') -and
            -not $rendered.Contains('docker.sock') -and -not $rendered.Contains('/usr/src/app/config')) 'Compose contains only explicit variable references and the single config bind mount'
        $unmanagedDirectory = Join-Path $mcpFixture 'unmanaged'
        New-Item -ItemType Directory -Path $unmanagedDirectory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $unmanagedDirectory 'mcp.json') -Value 'user-owned'
        $rejected = $false
        try { Assert-OneMcpDeploymentManaged -Directory $unmanagedDirectory } catch { $rejected = $true }
        Assert-Profile ($rejected -and (Get-Content -LiteralPath (Join-Path $unmanagedDirectory 'mcp.json') -Raw).Trim() -eq 'user-owned') 'Unmanaged pre-existing 1MCP configuration is not overwritten'
        foreach ($case in @('missing-source', 'missing-secret', 'wrong-recipient', 'corrupt-ciphertext', 'invalid-schema')) {
            $savedSource = Get-Content -LiteralPath $mcpSource -Raw
            $caseArgs = $readArgs.Clone()
            switch ($case) {
                'missing-source' { $caseArgs.Path = Join-Path $mcpFixture 'absent.json' }
                'missing-secret' { $caseArgs.FnoxPath = Join-Path $testRoot 'empty.toml' }
                'wrong-recipient' { $caseArgs.AdminRecipient = $pqRecipient; $caseArgs.PersonaRecipients = @($pqRecipient) }
                'corrupt-ciphertext' {
                    $broken = $savedSource | ConvertFrom-Json
                    $broken.mcpServers.fixture.url = 'tampered'
                    $broken | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $mcpSource -Encoding utf8NoBOM
                }
                'invalid-schema' {
                    '{"wrong":"schema"}' | Set-Content -LiteralPath $mcpSource -Encoding utf8NoBOM
                    & sops encrypt --age $recipient -i $mcpSource
                    if ($LASTEXITCODE -ne 0) { throw 'Invalid schema fixture encryption failed.' }
                }
            }
            $rejected = $false
            try { $null = Read-OneMcpPersona @caseArgs } catch { $rejected = $true }
            Set-Content -LiteralPath $mcpSource -Value $savedSource -Encoding utf8NoBOM
            Assert-Profile $rejected "1MCP fails closed for $case"
        }
        if (Get-Command docker -CommandType Application -ErrorAction SilentlyContinue) {
            $env:MCP_FIXTURE = 'stale-parent-must-not-win'
            $env:FNOX_PROFILE = 'wrong-profile'
            try {
                $composeResult = & pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/scripts/1mcp-compose.ps1') `
                    -RuntimeDirectory $mcpRuntime --project-directory $mcpRuntime --project-name dotfiles-1mcp `
                    --file (Join-Path $mcpRuntime 'compose.yaml') config --format json 2>&1
                $composeExit = $LASTEXITCODE
                if ($composeExit -ne 0) { throw "1MCP fnox/Compose fixture failed (exit $composeExit); captured output withheld." }
                $model = ($composeResult -join "`n") | ConvertFrom-Json
                Assert-Profile ($model.services.'1mcp'.environment.MCP_FIXTURE -eq 'fixture-token-not-a-credential' -and
                    -not $model.services.'1mcp'.environment.PSObject.Properties['UNUSED']) 'Real fnox injects the age-backed input into Compose; stale parent, wrong profile and unrelated providers cannot win'
                $savedStore = Get-Content -LiteralPath $mcpStore -Raw
                try {
                    & yq -p=toml -o=toml -i '.secrets.MCP_FIXTURE.provider = "not-configured"' $mcpStore
                    if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare unresolved input fixture.' }
                    $failureOutput = & pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/scripts/1mcp-compose.ps1') `
                        -RuntimeDirectory $mcpRuntime --project-directory $mcpRuntime --project-name dotfiles-1mcp `
                        --file (Join-Path $mcpRuntime 'compose.yaml') config --quiet 2>&1
                    Assert-Profile ($LASTEXITCODE -ne 0 -and
                        ($failureOutput -join "`n") -notmatch 'fixture-token-not-a-credential|stale-parent-must-not-win') 'Unresolvable runtime inputs fail instead of reusing inherited credentials or printing them'
                } finally {
                    Set-Content -LiteralPath $mcpStore -Value $savedStore -Encoding utf8NoBOM
                }
            } finally {
                Remove-Item Env:\MCP_FIXTURE, Env:\FNOX_PROFILE -ErrorAction SilentlyContinue
            }
        } else {
            Write-Warning 'SKIP: Docker Compose is unavailable; real fnox-to-Compose injection check not run.'
        }

        # Exercise the actual apply task, including generation on unprivileged Windows.
        $applyHome = Join-Path $testRoot 'apply-home'
        $applyRepo = Join-Path $applyHome 'dotfiles'
        $env:PERSONA = 'neo'
        $env:PERSONA_HOME = $applyHome
        $env:PERSONA_DOTFILES_DIR = $applyRepo
        $env:PERSONA_ADMIN_AGE_KEY = $recipient
        $env:PERSONA_SKIP_KEYCHAIN = '1'
        $env:PERSONA_NONINTERACTIVE = '1'
        $env:PERSONA_KEYCHAIN_TOUCH_ID = '0'
        $env:MISE_CONFIG_DIR = Join-Path $applyHome '.config/mise'
        $env:FNOX_CONFIG_DIR = Join-Path $applyHome '.config/fnox'
        Remove-Item Env:\FNOX_PROFILE -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Path $env:MISE_CONFIG_DIR, $env:FNOX_CONFIG_DIR, (Join-Path $applyRepo 'personas'), (Join-Path $applyRepo '.config/fnox/backends') -Force | Out-Null
        $applyScripts = Join-Path $env:MISE_CONFIG_DIR 'scripts'
        New-Item -ItemType Directory -Path $applyScripts -Force | Out-Null
        foreach ($script in @('helpers.ps1', '1mcp-compose.ps1')) {
            Copy-Item -LiteralPath (Join-Path $repoRoot ".config/mise/scripts/$script") -Destination $applyScripts
        }
        $applyMiseConfig = Join-Path $env:MISE_CONFIG_DIR 'config.toml'
        @"
[settings]
experimental = true
[env]
_.path = $(ConvertTo-TomlValue -Value @($toolDirectories | ForEach-Object { Split-Path -Parent $_ } | Select-Object -Unique))
[dotfiles]
$(ConvertTo-TomlString ((Join-Path $env:FNOX_CONFIG_DIR 'config.toml').Replace('\', '/'))) = { content = "# machine seed", create_if_missing = true }
$(ConvertTo-TomlString ((Join-Path $env:FNOX_CONFIG_DIR 'config.local.toml').Replace('\', '/'))) = { content = "# persona seed", create_if_missing = true }
$(ConvertTo-TomlString ((Join-Path $env:FNOX_CONFIG_DIR 'config.global.toml').Replace('\', '/'))) = { source = $(ConvertTo-TomlString (Join-Path $applyRepo '.config/fnox/config.toml')) }
$(ConvertTo-TomlString ((Join-Path $env:FNOX_CONFIG_DIR 'backend.local.toml').Replace('\', '/'))) = { source = $(ConvertTo-TomlString (Join-Path $applyRepo '.config/fnox/backends/local.toml')), mode = "symlink" }
"@ | Set-Content -LiteralPath $applyMiseConfig -Encoding utf8NoBOM
        & mise trust --quiet $applyMiseConfig
        if ($LASTEXITCODE -ne 0) { throw 'Failed to trust the apply fixture.' }
        $applyFnoxConfig = Join-Path $env:FNOX_CONFIG_DIR 'config.toml'
        $oldPersonaConfig = Join-Path $env:MISE_CONFIG_DIR 'conf.d/persona.local.toml'
        New-Item -ItemType Directory -Path (Split-Path -Parent $oldPersonaConfig) -Force | Out-Null
        Set-Content -LiteralPath $oldPersonaConfig -Value '# Generated by mise persona:apply (old fixture)' -Encoding utf8NoBOM
        Copy-Item -LiteralPath (Join-Path $repoRoot '.config/fnox/config.toml') -Destination (Join-Path $applyRepo '.config/fnox/config.toml')
        Copy-Item -LiteralPath (Join-Path $repoRoot '.config/fnox/backends/local.toml') -Destination (Join-Path $applyRepo '.config/fnox/backends/local.toml')
        & yq -p=toml -o=toml -i '.daemon.enabled = false | .audit.enabled = false' (Join-Path $applyRepo '.config/fnox/config.toml')
        if ($LASTEXITCODE -ne 0) { throw 'Failed to isolate the apply fixture daemon and audit.' }
        Copy-Item -LiteralPath (Join-Path $applyRepo '.config/fnox/config.toml') -Destination (Join-Path $env:FNOX_CONFIG_DIR 'config.global.toml')
        Set-Content -LiteralPath (Join-Path $env:FNOX_CONFIG_DIR 'config.local.toml') -Value '# initial persona seed'
        $env:FNOX_AGE_KEY | Set-Content -LiteralPath (Join-Path $env:FNOX_CONFIG_DIR 'age.txt') -Encoding utf8NoBOM
        $store = Join-Path $applyRepo 'personas/neo.fnox.toml'
        Set-Content -LiteralPath $store -Value "import = [`"./custom.toml`", `"./config.global.toml`", `"./config.local.toml`"]`n[secrets]`nCURATED = { provider = `"age`", value = `"fixture-ciphertext`" }`n" -Encoding utf8NoBOM
        Set-Content -LiteralPath (Join-Path $env:FNOX_CONFIG_DIR 'custom.toml') -Value '# Custom import fixture'

        foreach ($backend in @('1password', 'bitwarden', 'gopass', 'local')) {
            $provider = switch ($backend) { '1password' { 'op' } 'local' { 'age' } default { $backend } }
            Copy-Item -LiteralPath (Join-Path $repoRoot ".config/fnox/backends/$backend.toml") -Destination (Join-Path $applyRepo ".config/fnox/backends/$backend.toml") -Force
            @"
persona: neo
secret_backend: $backend
secret_key: age/fixture
age:
  public_keys: [$recipient]
backend:
  client: rbw
git:
  name: Fixture
  email: fixture@example.test
ssh:
  keys:
    - public_key: ssh-ed25519 fixture
fnox:
  secrets:
    SOPS_AGE_KEY_FILE:
      provider: obsolete
      value: obsolete
      as_file: true
"@ | Set-Content -LiteralPath $plainFile -Encoding utf8NoBOM
            $encrypted = & sops encrypt --age $recipient $plainFile 2>&1
            if ($LASTEXITCODE -ne 0) { throw 'Apply fixture encryption failed.' }
            Set-Content -LiteralPath (Join-Path $applyRepo 'personas/neo.yaml') -Value $encrypted -Encoding utf8NoBOM
            $mcpSource = Join-Path $applyRepo 'personas/neo.mcp.json'
            '{"mcpServers":{"fixture":{"type":"http","url":"https://example.invalid/neo"}}}' |
                Set-Content -LiteralPath $mcpSource -Encoding utf8NoBOM
            & sops encrypt --age $recipient -i $mcpSource
            if ($LASTEXITCODE -ne 0) { throw '1MCP fixture encryption failed.' }
            $applyOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
            $applyExit = $LASTEXITCODE
            if ($IsWindows) {
                Assert-Profile ($applyExit -eq 0 -and $applyOutput -match 'administrator PowerShell window run: mise dot apply --yes --force') "Actual $backend apply defers linking to an administrator's mise dot apply" $applyOutput
            } elseif ($canSymlink) {
                Assert-Profile ($applyExit -eq 0) "Actual $backend persona apply succeeds" $applyOutput
            } else {
                Assert-Profile ($applyExit -ne 0 -and $applyOutput -match 'mise did not create a symbolic link|mise failed to apply the fnox persona links') "Actual $backend apply reports the unavailable symlink capability explicitly" $applyOutput
            }
            Assert-Profile (-not (Test-Path -LiteralPath $oldPersonaConfig)) 'Apply removes the obsolete generated low-precedence persona fragment'
            $mcpDirectory = Join-Path $applyHome '.config/1mcp'
            $mcp = Get-Content -LiteralPath (Join-Path $mcpDirectory 'mcp.json') -Raw | ConvertFrom-Json
            $compose = Get-Content -LiteralPath (Join-Path $mcpDirectory 'compose.yaml') -Raw | ConvertFrom-Json
            $service = $compose.services.'1mcp'
            Assert-Profile ($mcp.mcpServers.fixture.url -eq 'https://example.invalid/neo' -and
                $service.image -eq 'ghcr.io/1mcp-app/agent:latest' -and
                $service.environment.ONE_MCP_PRODUCT_TELEMETRY -eq 'false' -and
                $service.environment.ONE_MCP_CONFIG -eq '/config/mcp.json' -and
                $service.environment.ONE_MCP_ENABLE_LAZY_LOADING -eq 'true' -and
                $service.environment.ONE_MCP_ENABLE_ASYNC_LOADING -eq 'true' -and
                $service.environment.ONE_MCP_ENABLE_AUTH -eq 'true' -and
                -not $service.environment.ONE_MCP_ALLOW_UNAUTHENTICATED_NETWORK -and
                $service.command -notcontains '--allow-unauthenticated-network' -and
                $service.ports[0] -eq '127.0.0.1:3050:3050' -and
                $service.volumes.Count -eq 1 -and $service.volumes[0] -eq "$($mcpDirectory.Replace('\', '/')):/config" -and
                $service.networks[0] -eq 'persona') "Actual $backend apply renders the selected inventory and isolated 1MCP service"
            $mcpDeclaration = & yq -p=toml -o=json '.bootstrap.compose."1mcp"' (Join-Path $env:MISE_CONFIG_DIR 'conf.d/persona/mise.local.toml') | ConvertFrom-Json
            Assert-Profile ($mcpDeclaration.state -eq 'running' -and $mcpDeclaration.wait -eq $true -and
                $mcpDeclaration.engine_command[0] -eq 'docker' -and
                $mcpDeclaration.command -contains '-RuntimeDirectory') 'Persona declares a fnox-wrapped mise bootstrap Compose project'
            if (Get-Command docker -CommandType Application -ErrorAction SilentlyContinue) {
                $frontend = $mcpDeclaration.command[0]
                $frontendArgs = @($mcpDeclaration.command | Select-Object -Skip 1) +
                    @('--project-directory', $mcpDirectory, '--project-name', 'dotfiles-1mcp',
                        '--file', (Join-Path $mcpDirectory 'compose.yaml'), 'config', '--quiet')
                $modelOutput = & $frontend @frontendArgs 2>&1
                Assert-Profile ($LASTEXITCODE -eq 0) "Generated $backend bootstrap command runs real fnox/Compose without resolving unused vault secrets" ($modelOutput -join "`n")
            }
            $store = Join-Path $applyRepo 'personas/neo.fnox.toml'
            $generated = & yq -p=toml -o=json '.' (Join-Path $env:FNOX_CONFIG_DIR 'providers.local.toml') | ConvertFrom-Json
            Assert-Profile ($generated.default_provider -eq 'age' -and $generated.providers.$provider.type -and
                (-not $generated.PSObject.Properties['secrets'] -or -not $generated.secrets.PSObject.Properties['SOPS_AGE_KEY_FILE'])) "Actual $backend apply generates valid providers and drops obsolete SOPS overrides"
            $combined = & yq -p=toml -o=json '.' $applyFnoxConfig | ConvertFrom-Json
            Assert-Profile ($combined.default_provider -eq 'age' -and $combined.providers.age.recipients.neo -eq $recipient -and
                $combined.providers.$provider.type -and -not (Get-Item -LiteralPath $applyFnoxConfig).LinkType) "Actual $backend apply generates machine-owned config.toml with backend and persona age configuration"
            $personaImports = @(& yq -p=toml -o=json '.import' $store | ConvertFrom-Json)
            Assert-Profile ($combined.import -contains './config.global.toml' -and $combined.import -contains './config.local.toml' -and
                $combined.import -contains './custom.toml' -and @($personaImports).Count -eq 1 -and
                $personaImports[0] -eq './custom.toml') 'The machine root imports all layers directly without a managed self-import in the persona'
            if ($backend -eq '1password') {
                Assert-Profile ($combined.providers.op.vault -eq 'Development') 'Combined local config retains backend defaults'
            }
            if ($backend -eq 'bitwarden') {
                Assert-Profile ($combined.providers.bitwarden.backend -eq 'rbw') 'Persona provider overrides take precedence over backend defaults'
            }
            if ($backend -ne 'local') {
                $sopsEntry = & yq -p=toml -o=json '.secrets.SOPS_AGE_KEY' $applyFnoxConfig | ConvertFrom-Json
                Assert-Profile ($sopsEntry.provider -eq $provider -and $sopsEntry.value -eq 'age/fixture' -and
                    -not $sopsEntry.PSObject.Properties['as_file']) "Actual $backend apply maps secret_backend/secret_key into the machine root"
                Assert-Profile ($combined.secrets.SOPS_AGE_KEY.provider -eq $provider -and
                    $combined.secrets.SOPS_AGE_KEY.value -eq 'age/fixture' -and
                    -not $combined.secrets.SOPS_AGE_KEY.PSObject.Properties['as_file']) "Combined local config includes the $backend SOPS key reference"
                Assert-Profile (-not $combined.secrets.SOPS_AGE_KEY.PSObject.Properties['sync']) 'Changing the managed key source removes its former sync cache'
                & yq -p=toml -o=toml -i '.secrets.SOPS_AGE_KEY.sync = {"provider": "age", "value": "fixture-key-cache"}' $applyFnoxConfig
                if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare managed SOPS cache preservation fixture.' }
                $cacheReapply = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
                $cacheReapplyExit = $LASTEXITCODE
                $cachedKey = & yq -p=toml -o=json '.secrets.SOPS_AGE_KEY' $applyFnoxConfig | ConvertFrom-Json
                Assert-Profile ($cacheReapplyExit -eq 0 -and $cachedKey.sync.value -eq 'fixture-key-cache') 'Reapplying an unchanged SOPS key source preserves its machine-local cache' $cacheReapply
            } else {
                $sopsEntry = & yq -p=toml -o=json '.secrets.SOPS_AGE_KEY' $applyFnoxConfig | ConvertFrom-Json
                Assert-Profile ($sopsEntry.provider -eq 'age' -and $sopsEntry.value -and
                    $sopsEntry.value -notmatch 'AGE-SECRET-KEY-' -and
                    $combined.secrets.SOPS_AGE_KEY.value -eq $sopsEntry.value -and
                    (Get-Content -LiteralPath $store -Raw) -notmatch 'SOPS_AGE_KEY') 'Local apply stores encrypted SOPS key material only in the machine root'
                $resolvedKey = (& $fnoxExe --no-daemon get SOPS_AGE_KEY 2>&1 | Out-String).Trim()
                Assert-Profile ($LASTEXITCODE -eq 0 -and $resolvedKey -eq $env:FNOX_AGE_KEY) 'The generated local SOPS key decrypts using the independent fixture identity'
            }
            foreach ($path in @($applyFnoxConfig, (Join-Path $env:FNOX_CONFIG_DIR 'providers.local.toml'), $store)) {
                $schemaCount = [regex]::Matches((Get-Content -LiteralPath $path -Raw), '(?m)^#:schema https://fnox\.jdx\.dev/schema\.json\r?$').Count
                Assert-Profile ($schemaCount -eq 1) "Generated $backend $([IO.Path]::GetFileName($path)) includes the fnox schema exactly once"
            }
            $declarations = & yq -p=toml -o=json '.' (Join-Path $env:MISE_CONFIG_DIR 'conf.d/persona/mise.local.toml') | ConvertFrom-Json
            $target = $env:FNOX_CONFIG_DIR.Replace('\', '/')
            Assert-Profile (-not $declarations.env.PSObject.Properties['FNOX_PROFILE'] -and
                $declarations.dotfiles."$target/config.local.toml".source -eq $store -and
                $declarations.dotfiles."$target/config.global.toml".source -eq (Join-Path $applyRepo '.config/fnox/config.toml') -and
                $declarations.dotfiles."$target/backend.local.toml".source -eq (Join-Path $applyRepo ".config/fnox/backends/$backend.toml")) "Actual $backend apply delegates all three links to mise without selecting a profile"
            $backendPlan = (& mise dot apply --dry-run --yes "$target/backend.local.toml" 2>&1) -join "`n"
            $planExit = $LASTEXITCODE
            $loadedMise = (& mise config ls 2>&1) -join "`n"
            Assert-Profile ($planExit -eq 0 -and $backendPlan -match [regex]::Escape("$backend.toml")) "mise plans the selected $backend backend link over the base declaration" "$backendPlan`n$loadedMise"
            $personaPlan = (& mise dot apply --dry-run --yes --force "$target/config.local.toml" 2>&1) -join "`n"
            Assert-Profile ($LASTEXITCODE -eq 0 -and $personaPlan -match [regex]::Escape('neo.fnox.toml')) "mise plans the selected persona store for $backend" $personaPlan
        }
        $storeHash = (Get-FileHash -LiteralPath $store).Hash
        $setOutput = 'machine-fixture' | & $fnoxExe --no-daemon set --global MACHINE_ONLY --provider age 2>&1
        Assert-Profile ($LASTEXITCODE -eq 0) 'Native global save succeeds against the actual generated root' ($setOutput -join "`n")
        $syncOutput = & $fnoxExe --no-daemon sync --global MACHINE_ONLY --force 2>&1
        Assert-Profile ($LASTEXITCODE -eq 0) 'Native global sync succeeds against the actual generated root' ($syncOutput -join "`n")
        $savedMachine = & yq -p=toml -o=json '.secrets.MACHINE_ONLY' $applyFnoxConfig | ConvertFrom-Json
        $applyOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
        $applyExit = $LASTEXITCODE
        $reapplied = & yq -p=toml -o=json '.secrets.MACHINE_ONLY' $applyFnoxConfig | ConvertFrom-Json
        Assert-Profile ($applyExit -eq 0 -and $reapplied.value -eq $savedMachine.value -and
            $reapplied.sync.value -eq $savedMachine.sync.value -and
            (Get-FileHash -LiteralPath $store).Hash -eq $storeHash) 'Reapplying the same persona retains native saves and sync caches without promoting them to the repository' $applyOutput
        $statusOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/status.ps1') 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -eq 0 -and $statusOutput -match 'config\.toml\s+machine-local file') 'Persona status identifies the root as a machine-local write target' $statusOutput

        # A regular legacy root is backed up, never merged into a repository file.
        Write-GeneratedFile -Path $applyFnoxConfig -Content "[secrets]`nLEGACY_ONLY = { provider = `"age`", value = `"fixture-ciphertext`" }`n"
        $applyOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
        $backups = @(Get-ChildItem -LiteralPath $env:FNOX_CONFIG_DIR -Filter 'config.toml.persona-backup-*' -File)
        $legacyBackup = @($backups | Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -match 'LEGACY_ONLY' })
        Assert-Profile ($LASTEXITCODE -eq 0 -and $legacyBackup.Count -eq 1 -and
            (Get-FileHash -LiteralPath $store).Hash -eq $storeHash) 'Legacy machine secrets are backed up rather than copied to the repository' $applyOutput

        if ($canSymlink) {
            # Migrate the former write-through layout without writing through it.
            $legacyPersona = "import = [`"./config.global.toml`", `"./config.local.toml`"]`n[secrets]`nCURATED = { provider = `"age`", value = `"fixture-ciphertext`" }`n"
            Set-Content -LiteralPath $store -Value $legacyPersona -Encoding utf8NoBOM
            Remove-Item -LiteralPath $applyFnoxConfig -Force
            New-Item -ItemType SymbolicLink -Path $applyFnoxConfig -Target $store | Out-Null
            $applyOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
            $legacyRoot = & yq -p=toml -o=json '.' $applyFnoxConfig | ConvertFrom-Json
            $curated = & yq -p=toml -o=json '.' $store | ConvertFrom-Json
            Assert-Profile ($LASTEXITCODE -eq 0 -and -not (Get-Item -LiteralPath $applyFnoxConfig).LinkType -and
                $legacyRoot.secrets.CURATED.value -eq 'fixture-ciphertext' -and
                $curated.secrets.CURATED.value -eq 'fixture-ciphertext' -and
                -not $curated.PSObject.Properties['import']) 'Migration safely detaches the old global persona link and removes managed self-imports' $applyOutput
        }

        & yq -p=toml -o=toml -i '.secrets.NO_LEAK = {"provider": "age", "value": "previous-persona-ciphertext"}' $applyFnoxConfig
        if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare the persona-switch fixture.' }
        $oldStoreHash = (Get-FileHash -LiteralPath $store).Hash
        $env:PERSONA = 'trinity'
        @"
persona: trinity
secret_backend: local
age:
  public_keys: [$recipient]
git:
  name: Fixture
  email: fixture@example.test
ssh:
  keys:
    - public_key: ssh-ed25519 fixture
"@ | Set-Content -LiteralPath $plainFile -Encoding utf8NoBOM
        $encrypted = & sops encrypt --age $recipient $plainFile 2>&1
        if ($LASTEXITCODE -ne 0) { throw 'Persona-switch fixture encryption failed.' }
        Set-Content -LiteralPath (Join-Path $applyRepo 'personas/trinity.yaml') -Value $encrypted -Encoding utf8NoBOM
        $mcpSource = Join-Path $applyRepo 'personas/trinity.mcp.json'
        '{"mcpServers":{"fixture":{"type":"http","url":"https://example.invalid/trinity"}}}' |
            Set-Content -LiteralPath $mcpSource -Encoding utf8NoBOM
        & sops encrypt --age $recipient -i $mcpSource
        if ($LASTEXITCODE -ne 0) { throw '1MCP switch fixture encryption failed.' }
        $switchOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
        $switchExit = $LASTEXITCODE
        $newStore = Join-Path $applyRepo 'personas/trinity.fnox.toml'
        $selectedMcp = Get-Content -LiteralPath (Join-Path $applyHome '.config/1mcp/mcp.json') -Raw | ConvertFrom-Json
        Assert-Profile ($selectedMcp.mcpServers.fixture.url -eq 'https://example.invalid/trinity') 'Persona switching replaces the active inventory, not a fallback or stale copy'
        $newSecrets = & yq -p=toml -o=json '.secrets' $applyFnoxConfig | ConvertFrom-Json
        Assert-Profile (((($IsWindows -or $canSymlink) -and $switchExit -eq 0) -or
                (-not $IsWindows -and -not $canSymlink -and $switchExit -ne 0 -and $switchOutput -match 'mise failed to apply the fnox persona links')) -and
            -not $newSecrets.PSObject.Properties['NO_LEAK'] -and
            (Get-FileHash -LiteralPath $store).Hash -eq $oldStoreHash) 'Switching personas does not migrate secrets from the previous generated or copied configuration' $switchOutput
        $storeHash = (Get-FileHash -LiteralPath $store).Hash
        & yq -p=toml -o=toml -i '.secrets.RESET_ONLY = {"provider": "age", "value": "reset-fixture"}' $applyFnoxConfig
        if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare reset preservation fixture.' }
        $resetOutput = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/reset.ps1') 2>&1) -join "`n"
        $resetExit = $LASTEXITCODE
        if ($IsWindows) {
            Assert-Profile ($resetExit -eq 0 -and $resetOutput -match 'mise dot apply --yes --force' -and
                (Get-FileHash -LiteralPath $store).Hash -eq $storeHash) 'Reset defers Windows link restoration and preserves the persona store' $resetOutput
        } elseif ($canSymlink) {
            Assert-Profile ($resetExit -eq 0 -and (Get-FileHash -LiteralPath $store).Hash -eq $storeHash -and
                -not (Get-Item -LiteralPath $applyFnoxConfig).LinkType) 'Reset restores a machine-owned base config without writing through the persona store' $resetOutput
        } else {
            Assert-Profile ($resetExit -ne 0 -and $resetOutput -match 'mise failed to restore the base fnox configuration' -and
                (Get-FileHash -LiteralPath $store).Hash -eq $storeHash) 'Reset reports unavailable symlinks and preserves the persona store' $resetOutput
        }
        $resetBackups = @(Get-ChildItem -LiteralPath $env:FNOX_CONFIG_DIR -Filter 'config.toml.persona-backup-*' -File |
            Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -match 'RESET_ONLY' })
        Assert-Profile ($resetBackups.Count -eq 1) 'Reset retains machine-local secret entries in a local backup'
        Assert-Profile (-not (Test-Path -LiteralPath (Join-Path $applyHome '.config/1mcp/mcp.json')) -and
            -not (Test-Path -LiteralPath (Join-Path $applyHome '.config/1mcp/persona.json'))) 'Reset removes the decrypted active 1MCP inventory and deployment selection'
        foreach ($name in @('config.toml', 'config.local.toml', 'providers.local.toml', 'backend.local.toml')) {
            $schemaCount = [regex]::Matches((Get-Content -LiteralPath (Join-Path $env:FNOX_CONFIG_DIR $name) -Raw), '(?m)^#:schema https://fnox\.jdx\.dev/schema\.json\r?$').Count
            Assert-Profile ($schemaCount -eq 1) "Reset $name includes the fnox schema exactly once"
        }
        $personaConfig = Join-Path $env:MISE_CONFIG_DIR 'conf.d/persona/mise.local.toml'
        Set-Content -LiteralPath $personaConfig -Value '# user-owned fixture' -Encoding utf8NoBOM
        $blockedApply = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') 2>&1) -join "`n"
        Assert-Profile ($LASTEXITCODE -ne 0 -and $blockedApply -match 'Cannot replace an unmanaged persona config' -and
            (Get-Content -LiteralPath $personaConfig -Raw).Trim() -eq '# user-owned fixture') 'Apply refuses to overwrite an unmanaged persona fragment'
        $preservingReset = (& pwsh -NoProfile -File (Join-Path $repoRoot '.config/mise/tasks/persona/reset.ps1') 2>&1) -join "`n"
        Assert-Profile ((Test-Path -LiteralPath $personaConfig) -and $preservingReset -match 'Leaving unmanaged persona config in place') 'Reset preserves an unmanaged persona fragment'
    } finally {
        Pop-Location
    }
    Write-Output 'All available fnox persona checks passed.'
} finally {
    foreach ($entry in $savedEnv.GetEnumerator()) {
        if ($null -eq $entry.Value) {
            Remove-Item -LiteralPath "Env:\$($entry.Key)" -ErrorAction SilentlyContinue
        } else {
            [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value)
        }
    }
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}
