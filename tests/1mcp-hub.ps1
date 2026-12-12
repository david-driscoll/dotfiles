#!/usr/bin/env pwsh
# Exercises .config/mise/scripts/1mcp.ps1 in a throwaway directory: layering,
# keeping live edits, input resolution, the .env file, and the recipient policy
# of an encrypted persona inventory (real sops and age, throwaway keys).
#
# With the 1mcp binary installed it also starts a real hub on a spare port from
# the repository's own base inventory (every backend disabled) and stops it again; without it that part
# is skipped. Nothing outside the throwaway directory is written.

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "onemcp-hub-$([Guid]::NewGuid().ToString('N'))"
$dotfiles = Join-Path $testRoot 'dotfiles'
$hubDir = Join-Path $testRoot 'hub'

function Assert-That {
    param([bool]$Condition, [string]$Message, [string]$Detail)
    if (-not $Condition) { throw "FAILED: $Message`n$Detail" }
    Write-Output "ok - $Message"
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern, [string]$Message)
    $thrown = $null
    try { & $Action | Out-Null } catch { $thrown = $_.Exception.Message }
    Assert-That ($thrown -and $thrown -match $Pattern) $Message -Detail "Threw: $thrown"
}

function Get-ThrowawayAgeKey {
    $text = (& age-keygen -pq=false 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "age-keygen failed: $text" }
    return [pscustomobject]@{
        PublicKey = [regex]::Match($text, '(?m)^#\s*public key:\s*(age1[a-z0-9]+)\s*$').Groups[1].Value
        SecretKey = [regex]::Match($text, '(?m)^(AGE-SECRET-KEY-1[A-Z0-9]+)\s*$').Groups[1].Value
    }
}

function Read-Json {
    param([string]$Path)
    return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable)
}

. (Join-Path $repoRoot '.config/mise/scripts/helpers.ps1')
. (Join-Path $repoRoot '.config/mise/scripts/1mcp.ps1')

try {
    New-Item -ItemType Directory -Path (Join-Path $dotfiles 'mcp/1mcp'), (Join-Path $dotfiles 'personas') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot 'mcp/1mcp/config.toml') -Destination (Join-Path $dotfiles 'mcp/1mcp/config.toml')
    @{
        serverDefaults = @{ restartOnExit = $true }
        mcpServers     = [ordered]@{
            docs   = @{ type = 'http'; url = 'https://docs.example.test/mcp'; tags = @('docs') }
            search = @{ type = 'stdio'; command = 'npx'; args = @('-y', 'search@1.0.0'); tags = @('search') }
        }
        mcpTemplates   = @{ project = @{ type = 'stdio'; command = 'tool'; cwd = '{{project.path}}'; tags = @('project') } }
    } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $dotfiles 'mcp/1mcp/base.mcp.json')

    $overlay = [ordered]@{
        mcpServers = [ordered]@{
            keyed  = [ordered]@{ type = 'http'; url = 'https://keyed.example.test/mcp'; headers = [ordered]@{ 'X-Key' = '${KEYED_TOKEN}' }; tags = @('docs') }
            locked = [ordered]@{ type = 'http'; url = 'https://locked.example.test/mcp'; headers = [ordered]@{ 'X-Key' = '$LOCKED_TOKEN' } }
            search = [ordered]@{ type = 'stdio'; command = 'npx'; args = @('-y', 'search@2.0.0'); tags = @('search') }
        }
    }
    $secrets = @{ KEYED_TOKEN = "it's-a-`$ecret" }
    $resolver = { param($InputName) $secrets[$InputName] }.GetNewClosure()

    # --- first apply ---
    $result = Publish-OneMcpInventory -Directory $hubDir -DotfilesDir $dotfiles -Name 'alpha' -Overlay $overlay -SecretResolver $resolver
    $deployed = Read-Json (Join-Path $hubDir 'mcp.json')
    Assert-That (($deployed.mcpServers.Keys | Sort-Object) -join ',' -eq 'docs,keyed,locked,search') 'base and persona servers are merged'
    Assert-That ($deployed.mcpServers.search.args[1] -eq 'search@2.0.0') 'the persona layer replaces a base server of the same name'
    Assert-That ($deployed.mcpTemplates.project.cwd -eq '{{project.path}}') 'templates pass through untouched'
    Assert-That ($deployed.serverDefaults.restartOnExit -eq $true) 'serverDefaults are kept'
    Assert-That ($deployed.mcpServers.locked.disabled -eq $true -and -not $deployed.mcpServers.keyed.Contains('disabled')) 'only the server whose input is missing is disabled'
    Assert-That ($result.Disabled -join ';' -match 'locked \(LOCKED_TOKEN\)') 'the missing input is reported'
    $envText = Get-Content -LiteralPath (Join-Path $hubDir '.env') -Raw
    Assert-That ($envText -match '(?m)^KEYED_TOKEN="it''s-a-\\\$ecret"$' -and $envText -notmatch 'LOCKED_TOKEN') 'the .env file holds only resolved inputs, quoted' -Detail $envText
    Assert-That ((Get-Content -LiteralPath (Join-Path $hubDir 'mcp.json') -Raw) -notmatch 'ecret') 'no secret value is written into mcp.json'
    if (-not $IsWindows) {
        $modes = (& stat -f '%Lp' $hubDir (Join-Path $hubDir '.env') (Join-Path $hubDir 'mcp.json') 2>$null) -join ','
        if ($LASTEXITCODE -ne 0) { $modes = (& stat -c '%a' $hubDir (Join-Path $hubDir '.env') (Join-Path $hubDir 'mcp.json')) -join ',' }
        Assert-That ($modes -eq '700,600,600') 'the directory and its files are private to the user' -Detail $modes
    }
    Assert-That (-not (Get-OneMcpStatus -Directory $hubDir).Pending) 'a fresh render shows no pending edits'

    # --- live edits on the running hub, as `1mcp mcp add/disable/remove` write them ---
    $deployed.mcpServers['scratch'] = [ordered]@{ disabled = $false; type = 'http'; url = 'https://scratch.example.test/mcp' }
    $deployed.mcpServers.docs['disabled'] = $true
    $deployed.mcpServers.Remove('search')
    $deployed | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $hubDir 'mcp.json')
    $status = Get-OneMcpStatus -Directory $hubDir
    Assert-That ((($status.Pending | Sort-Object) -join ',') -eq 'docs,scratch' -and ($status.Removed -join ',') -eq 'search') 'status lists live edits and deletions' -Detail "$($status.Pending) / $($status.Removed)"

    # --- second apply keeps them, and the unlocked input enables its server ---
    $secrets['LOCKED_TOKEN'] = 'now-available'
    $result = Publish-OneMcpInventory -Directory $hubDir -DotfilesDir $dotfiles -Name 'alpha' -Overlay $overlay -SecretResolver $resolver
    $deployed = Read-Json (Join-Path $hubDir 'mcp.json')
    $local = Read-Json (Join-Path $hubDir 'local.alpha.mcp.json')
    Assert-That ((($local.mcpServers.Keys | Sort-Object) -join ',') -eq 'docs,scratch') 'live edits move to the machine-local layer' -Detail ($local | ConvertTo-Json -Depth 10)
    Assert-That ($deployed.mcpServers.scratch.url -eq 'https://scratch.example.test/mcp' -and $deployed.mcpServers.docs.disabled -eq $true) 'a re-apply keeps a live addition and a live disable'
    Assert-That ($deployed.mcpServers.Contains('search') -and ($result.Removed -join ',') -eq 'search') 'a deleted repo server is restored and reported'
    Assert-That (-not $deployed.mcpServers.locked.Contains('disabled') -and -not $local.mcpServers.Contains('locked')) 'an auto-disabled server is enabled once its input resolves, and is not mistaken for a live edit'

    # --- a repo change reaches untouched servers; a live-edited one stays the machine's ---
    $base = Read-Json (Join-Path $dotfiles 'mcp/1mcp/base.mcp.json')
    $base.mcpServers.docs.url = 'https://docs-v2.example.test/mcp'
    $base.mcpTemplates.project.command = 'tool2'
    $base | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $dotfiles 'mcp/1mcp/base.mcp.json')
    $null = Publish-OneMcpInventory -Directory $hubDir -DotfilesDir $dotfiles -Name 'alpha' -Overlay $overlay -SecretResolver $resolver
    $deployed = Read-Json (Join-Path $hubDir 'mcp.json')
    Assert-That ($deployed.mcpTemplates.project.command -eq 'tool2') 'a repo change reaches an untouched server'
    Assert-That ($deployed.mcpServers.docs.url -eq 'https://docs.example.test/mcp') 'a live-edited server keeps the machine''s version'

    # --- switching persona: no private servers, inputs or local edits carry over ---
    $null = Publish-OneMcpInventory -Directory $hubDir -DotfilesDir $dotfiles -Name 'beta' -Overlay $null -SecretResolver $resolver
    $deployed = Read-Json (Join-Path $hubDir 'mcp.json')
    Assert-That ((($deployed.mcpServers.Keys | Sort-Object) -join ',') -eq 'docs,search') 'another persona gets only the shared servers' -Detail ($deployed.mcpServers.Keys -join ',')
    Assert-That ((Get-Content -LiteralPath (Join-Path $hubDir '.env') -Raw) -notmatch 'TOKEN') 'the previous persona''s inputs leave the .env file'
    Assert-That (Test-Path -LiteralPath (Join-Path $hubDir 'local.alpha.mcp.json')) 'the previous persona''s local edits are kept for its return'
    $null = Publish-OneMcpInventory -Directory $hubDir -DotfilesDir $dotfiles -Name 'alpha' -Overlay $overlay -SecretResolver $resolver
    Assert-That ((Read-Json (Join-Path $hubDir 'mcp.json')).mcpServers.Contains('scratch')) 'returning to a persona restores its local edits'

    # --- a hand-made config directory is preserved, not overwritten ---
    $handDir = Join-Path $testRoot 'hand'
    New-Item -ItemType Directory -Path $handDir | Out-Null
    '{"mcpServers":{"mine":{"type":"http","url":"https://mine.example.test/mcp"}}}' | Set-Content -LiteralPath (Join-Path $handDir 'mcp.json')
    $null = Publish-OneMcpInventory -Directory $handDir -DotfilesDir $dotfiles -Name 'alpha' -Overlay $null -SecretResolver $resolver
    Assert-That ((Read-Json (Join-Path $handDir 'mcp.json')).mcpServers.Contains('mine')) 'servers in a pre-existing mcp.json are kept as local'

    # --- rejected inputs ---
    Assert-Throws { Publish-OneMcpInventory -Directory (Join-Path $testRoot 'bad1') -DotfilesDir $dotfiles -Name 'alpha' -SecretResolver $resolver `
            -Overlay @{ mcpServers = @{ bad = @{ type = 'http'; url = 'https://x.example.test'; headers = @{ k = '${ONE_MCP_PORT}' } } } } } 'reserved prefix' -Message 'an input that would configure 1MCP itself is refused'
    Assert-Throws { Publish-OneMcpInventory -Directory (Join-Path $testRoot 'bad2') -DotfilesDir $dotfiles -Name 'alpha' -SecretResolver $resolver `
            -Overlay @{ mcpServers = @{ bad = @{ type = 'carrier-pigeon'; url = 'https://x.example.test' } } } } 'unsupported type' -Message 'an unknown transport is refused'
    Assert-Throws { ConvertTo-OneMcpDotEnv -Value @{ A = "line1`nline2" } } 'several lines' -Message 'a multi-line input is refused'

    # --- encrypted persona inventory: recipient policy with real sops + age ---
    $admin = Get-ThrowawayAgeKey; $persona = Get-ThrowawayAgeKey; $stranger = Get-ThrowawayAgeKey
    $plain = '{"mcpServers":{"private":{"type":"http","url":"https://private.example.test/mcp","headers":{"X-Key":"${PRIVATE_KEY_REF}"}}}}'
    function Protect-TestInventory {
        param([string]$FileName, [string[]]$Recipient)
        $path = Join-Path $dotfiles "personas/$FileName"
        Set-Content -LiteralPath $path -Value $plain
        $null = & sops encrypt --config (Join-Path $testRoot 'no-sops.yaml') --age ($Recipient -join ',') -i $path 2>&1
        if ($LASTEXITCODE -ne 0) { throw "sops encrypt failed for $FileName" }
        return $path
    }
    Set-Content -LiteralPath (Join-Path $testRoot 'no-sops.yaml') -Value 'creation_rules: []'
    $good = Protect-TestInventory -FileName 'alpha.mcp.json' -Recipient @($admin.PublicKey, $persona.PublicKey)
    $read = Read-OneMcpOverlay -Path $good -Name 'alpha' -AgeKey $persona.SecretKey -AdminRecipient @($admin.PublicKey) -PersonaRecipient @($persona.PublicKey)
    Assert-That ($read.mcpServers.private.url -eq 'https://private.example.test/mcp' -and -not $read.Contains('sops')) 'an encrypted persona inventory is decrypted in memory'
    Assert-That ((Get-Content -LiteralPath $good -Raw) -notmatch 'private\.example\.test') 'the committed file holds no plaintext URL'
    Assert-That ($null -eq (Read-OneMcpOverlay -Path (Join-Path $dotfiles 'personas/none.mcp.json') -Name 'none' -AgeKey $persona.SecretKey -AdminRecipient @($admin.PublicKey))) 'a persona without an inventory file is fine'
    $leaky = Protect-TestInventory -FileName 'leaky.mcp.json' -Recipient @($admin.PublicKey, $persona.PublicKey, $stranger.PublicKey)
    Assert-Throws { Read-OneMcpOverlay -Path $leaky -Name 'leaky' -AgeKey $persona.SecretKey -AdminRecipient @($admin.PublicKey) -PersonaRecipient @($persona.PublicKey) } 'Recipient policy violation' -Message 'an extra recipient is refused'
    $noAdmin = Protect-TestInventory -FileName 'solo.mcp.json' -Recipient @($persona.PublicKey)
    Assert-Throws { Read-OneMcpOverlay -Path $noAdmin -Name 'solo' -AgeKey $persona.SecretKey -AdminRecipient @($admin.PublicKey) -PersonaRecipient @($persona.PublicKey) } 'Recipient policy violation' -Message 'an inventory the admin cannot read is refused'
    $neoShared = Protect-TestInventory -FileName 'neo.mcp.json' -Recipient @($admin.PublicKey, $persona.PublicKey)
    Assert-Throws { Read-OneMcpOverlay -Path $neoShared -Name 'neo' -AgeKey $admin.SecretKey -AdminRecipient @($admin.PublicKey) -PersonaRecipient @($persona.PublicKey) } 'Recipient policy violation' -Message 'neo''s inventory may only be readable by the admin keys'
    Set-Content -LiteralPath (Join-Path $dotfiles 'personas/plain.mcp.json') -Value $plain
    Assert-Throws { Read-OneMcpOverlay -Path (Join-Path $dotfiles 'personas/plain.mcp.json') -Name 'plain' -AgeKey $persona.SecretKey -AdminRecipient @($admin.PublicKey) } 'not SOPS' -Message 'a plaintext persona inventory is refused'

    # --- the repository's own files ---
    $repoBase = Read-OneMcpJsonFile -Path (Join-Path $repoRoot 'mcp/1mcp/base.mcp.json')
    Assert-OneMcpInventory -Inventory $repoBase -Source 'mcp/1mcp/base.mcp.json'
    $baseInputs = @(@($repoBase.serverDefaults) + $repoBase.mcpServers.Values + $repoBase.mcpTemplates.Values | ForEach-Object { Get-OneMcpRequiredInput -Definition $_ })
    Assert-That ($baseInputs.Count -eq 0) 'the shared inventory refers to no secret inputs' -Detail ($baseInputs -join ', ')
    $tags = @($repoBase.mcpServers.Values + $repoBase.mcpTemplates.Values | ForEach-Object { $_.tags } | Sort-Object -Unique)
    $repoPresets = Read-OneMcpJsonFile -Path (Join-Path $repoRoot 'mcp/1mcp/presets.json')
    $unknown = @($repoPresets.Values | ForEach-Object { [regex]::Matches($_.filter, '[a-z0-9-]+').Value } |
            Where-Object { $_ -notin @('and', 'or', 'not') -and $_ -notin $tags } | Sort-Object -Unique)
    Assert-That ($unknown.Count -eq 0) 'every preset filter uses tags that exist in the shared inventory' -Detail ($unknown -join ', ')
    $sleepy = @($repoBase.mcpTemplates.Keys | Where-Object { $repoBase.mcpTemplates[$_].Contains('sleep') })
    Assert-That ($sleepy.Count -eq 0) 'no template sets sleep (1MCP rejects it there)'

    # --- a real hub from the repository's own inventory ---
    $executable = Get-OneMcpExecutable
    if (-not $executable) {
        Write-Output 'skipped - live hub checks (the 1mcp binary is not installed)'
    } else {
        $liveDir = Join-Path $testRoot 'live'
        $env:PERSONA_1MCP_PORT = '3987'
        . (Join-Path $repoRoot '.config/mise/scripts/1mcp.ps1')
        try {
            $null = Publish-OneMcpInventory -Directory $liveDir -DotfilesDir $repoRoot -Name 'livetest' -Overlay $null -SecretResolver { $null }
            # Every definition goes through 1MCP's own validation at launch, but
            # disabled, so the test starts none of the real backends.
            $liveConfig = Read-Json (Join-Path $liveDir 'mcp.json')
            foreach ($section in 'mcpServers', 'mcpTemplates') {
                foreach ($serverName in @($liveConfig[$section].Keys)) { $liveConfig[$section][$serverName]['disabled'] = $true }
            }
            $liveConfig | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $liveDir 'mcp.json')
            Sync-OneMcpPreset -Executable $executable -Directory $liveDir -DotfilesDir $repoRoot
            $stored = (Read-Json (Join-Path $liveDir 'presets.json')).presets
            Assert-That ((($stored.Keys | Sort-Object) -join ',') -eq (($repoPresets.Keys | Sort-Object) -join ',')) '1MCP accepts every declared preset'
            Start-OneMcpHub -Executable $executable -Directory $liveDir
            $code = Invoke-OneMcp -Executable $executable -Directory $liveDir -ArgumentList @('serve', '--status') -Quiet
            Assert-That ($code -eq 0) '1MCP accepts the repository inventory and config.toml, starts in the background and reports ready' -Detail "serve --status exited $code"
            $health = Invoke-RestMethod -Uri 'http://127.0.0.1:3987/health' -TimeoutSec 10
            Assert-That ($health.version -and $health.configuration.authEnabled -eq $false) 'the hub answers on loopback without inbound authentication' -Detail ($health | ConvertTo-Json -Depth 5 -Compress)
            $vault = @{}
            $readVault = { param($SecretName) $vault[$SecretName] }.GetNewClosure()
            $writeVault = { param($SecretName, $Value) $vault[$SecretName] = $Value }.GetNewClosure()
            $outcome = Initialize-OneMcpAdmin -Executable $executable -Directory $liveDir -Name 'livetest' -SecretResolver $readVault -SecretWriter $writeVault
            $generated = [string]$vault['HUB_ADMIN_PASSWORD']
            Assert-That ($outcome -eq 'Created' -and $generated.Length -ge 40 -and @(Get-ChildItem -LiteralPath (Join-Path $liveDir 'admin') -File -Filter 'admin-state*').Count -gt 0) 'a missing admin password is generated, stored, and the account created' -Detail "outcome=$outcome"
            $outcome = Initialize-OneMcpAdmin -Executable $executable -Directory $liveDir -Name 'livetest' -SecretResolver $readVault -SecretWriter $writeVault
            Assert-That ($outcome -eq 'Exists' -and $vault['HUB_ADMIN_PASSWORD'] -ceq $generated) 'an existing admin account and its password are left alone'
            $vault.Clear()
            $outcome = Initialize-OneMcpAdmin -Executable $executable -Directory $liveDir -Name 'livetest' -SecretResolver $readVault -SecretWriter $writeVault
            Assert-That ($outcome -eq 'PasswordMissing' -and $vault.Count -eq 0) 'an account whose password is gone is reported, not given a new password'
            Assert-Throws { Initialize-OneMcpAdmin -Executable $executable -Directory (Join-Path $testRoot 'no-hub') -Name 'x' -SecretResolver { $null } -SecretWriter { } } 'did not keep' -Message 'no account is created when the password could not be stored'
            Start-OneMcpHub -Executable $executable -Directory $liveDir -OnlyIfStopped
            Start-OneMcpHub -Executable $executable -Directory $liveDir
            $code = Invoke-OneMcp -Executable $executable -Directory $liveDir -ArgumentList @('serve', '--status') -Quiet
            Assert-That ($code -in @(0, 4)) 'a second start replaces the running hub' -Detail "serve --status exited $code"
        } finally {
            Stop-OneMcpHub -Executable $executable -Directory $liveDir
            Remove-Item Env:\PERSONA_1MCP_PORT -ErrorAction SilentlyContinue
        }
        $code = Invoke-OneMcp -Executable $executable -Directory $liveDir -ArgumentList @('serve', '--status') -Quiet
        Assert-That ($code -eq 3) 'the hub stops cleanly' -Detail "serve --status exited $code"
    }

    Write-Output 'All 1MCP hub checks passed.'
} finally {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
