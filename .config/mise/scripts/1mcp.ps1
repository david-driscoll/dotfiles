# Persona-owned 1MCP deployment helpers. No secret values are rendered into Compose.

function Assert-OneMcpDeploymentManaged {
    param([string]$Directory)
    $marker = Join-Path $Directory 'persona.json'
    if (Test-Path -LiteralPath $marker) {
        $state = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
        if ($state.managedBy -ne 'dotfiles-persona') { throw "Unmanaged 1MCP deployment: $Directory" }
    } else {
        foreach ($name in @('mcp.json', 'compose.yaml', 'fnox.toml')) {
            if (Test-Path -LiteralPath (Join-Path $Directory $name)) {
                throw "Cannot replace unmanaged 1MCP file $name in $Directory; preserve it before applying a persona."
            }
        }
    }
}

function Read-OneMcpPersona {
    param(
        [string]$Path, [string]$AgeKey, [string]$Name,
        [string[]]$PersonaRecipients, [string]$AdminRecipient, [string]$FnoxPath
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Missing encrypted 1MCP inventory: $Path (no fallback inventory is allowed)."
    }
    $encrypted = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $recipients = @($encrypted.sops.age | ForEach-Object { $_.recipient } | Select-Object -Unique)
    $allowed = @($AdminRecipient) + $PersonaRecipients
    if ($Name -eq 'neo') { $allowed = @($AdminRecipient) }
    if ($recipients -notcontains $AdminRecipient -or
        @($recipients | Where-Object { $_ -notin $allowed }).Count -gt 0 -or
        ($Name -ne 'neo' -and @($recipients | Where-Object { $_ -in $PersonaRecipients }).Count -eq 0)) {
        throw "Recipient policy violation in 1MCP inventory $Path."
    }
    $json = Invoke-SopsDecrypt -Path $Path -AgeKey $AgeKey
    $inventory = $json | ConvertFrom-Json -AsHashtable
    if ($inventory.mcpServers -isnot [System.Collections.IDictionary]) {
        throw "1MCP inventory must contain an mcpServers mapping: $Path"
    }
    $required = @(
        foreach ($server in $inventory.mcpServers.Values) {
            if ($server -isnot [System.Collections.IDictionary] -or $server.type -notin @('stdio', 'http', 'sse', 'streamableHttp')) {
                throw "Every 1MCP backend must declare a supported type: $Path"
            }
            if ($server.disabled -eq $true) { continue }
            # 1MCP substitutes both $NAME and ${NAME}; reserve all such inputs
            # for this persona's fnox store, never arbitrary host environment.
            foreach ($match in [regex]::Matches(($server | ConvertTo-Json -Depth 100 -Compress), '\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))')) {
                if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
            }
        }
        if ($inventory.serverDefaults) {
            foreach ($match in [regex]::Matches(($inventory.serverDefaults | ConvertTo-Json -Depth 100 -Compress), '\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))')) {
                if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
            }
        }
    ) | Sort-Object -Unique
    if ($required.Count -gt 0) {
        if (-not (Test-Path -LiteralPath $FnoxPath -PathType Leaf)) { throw "Missing persona fnox store: $FnoxPath" }
        # Inspect only metadata, never resolved values or encrypted payloads.
        $metadata = & yq -p=toml -o=json '.secrets // {} | with_entries(.value = {"provider": .value.provider, "env": .value.env, "as_file": .value.as_file})' $FnoxPath
        if ($LASTEXITCODE -ne 0) { throw "Cannot inspect persona fnox metadata: $FnoxPath" }
        $secrets = ($metadata -join "`n") | ConvertFrom-Json -AsHashtable
        foreach ($key in $required) {
            if ($key -match '^(ONE_MCP_|COMPOSE_|DOCKER_|FNOX_|SOPS_)' -or
                -not $secrets.ContainsKey($key) -or -not $secrets[$key].provider -or
                $secrets[$key].env -notin @($null, $true, 'exec') -or $secrets[$key].as_file -eq $true) {
                throw "1MCP input $key must be an exec-enabled, non-file provider secret in $FnoxPath."
            }
        }
    }
    [pscustomobject]@{ Json = $json; RequiredEnv = @($required) }
}

function Stop-OneMcpContainer {
    # Do not resolve secrets merely to stop the previous persona. Only remove
    # our explicitly labelled container, never unrelated Docker projects.
    $ids = @(& docker container ls --all --filter 'name=^/dotfiles-1mcp$' --filter 'label=io.dotfiles.managed=1mcp' --format '{{.ID}}')
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect the previous 1MCP container; persona transition stopped.' }
    foreach ($id in $ids | Where-Object { $_ }) {
        & docker container rm --force $id | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Cannot remove the previous persona 1MCP container.' }
    }
}

function Write-OneMcpDeployment {
    param(
        [string]$Directory, [string]$Name, [object]$Plan,
        [string]$FnoxPersonaPath, [string]$FnoxProvidersPath, [string]$FnoxGlobalPath
    )
    Assert-OneMcpDeploymentManaged -Directory $Directory
    New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    if (-not $IsWindows) {
        & chmod 700 $Directory
        if ($LASTEXITCODE -ne 0) { throw 'Cannot protect the 1MCP config directory.' }
    }
    Write-GeneratedFile -Path (Join-Path $Directory 'mcp.json') -Content $Plan.Json
    $environment = [ordered]@{
        ONE_MCP_PRODUCT_TELEMETRY = 'false'
        ONE_MCP_CONFIG = '/config/mcp.json'
        ONE_MCP_CONFIG_DIR = '/config'
        ONE_MCP_HOST = '0.0.0.0'
        ONE_MCP_PORT = '3050'
        ONE_MCP_EXTERNAL_URL = 'http://127.0.0.1:3050'
        ONE_MCP_ENABLE_ENV_SUBSTITUTION = 'true'
        ONE_MCP_ENABLE_LAZY_LOADING = 'true'
        ONE_MCP_ENABLE_ASYNC_LOADING = 'true'
        ONE_MCP_ENABLE_AUTH = 'true'
    }
    foreach ($key in $Plan.RequiredEnv) { $environment[$key] = '${' + $key + ':?Resolve this input with the persona fnox store}' }
    $compose = [ordered]@{
        services = @{
            '1mcp' = [ordered]@{
                image = 'ghcr.io/1mcp-app/agent:latest'
                command = @('node', 'index.js', 'serve')
                container_name = 'dotfiles-1mcp'
                restart = 'unless-stopped'
                environment = $environment
                ports = @('127.0.0.1:3050:3050')
                volumes = @("$($Directory.Replace('\', '/')):/config")
                labels = @{ 'io.dotfiles.managed' = '1mcp'; 'io.dotfiles.persona' = $Name }
                networks = @('persona')
            }
        }
        networks = @{ persona = @{ driver = 'bridge' } }
    }
    # JSON is a YAML subset accepted by Compose; avoid hand-escaping paths,
    # names, and interpolation expressions in generated YAML.
    Write-GeneratedFile -Path (Join-Path $Directory 'compose.yaml') -Content ($compose | ConvertTo-Json -Depth 20)
    $imports = @($FnoxGlobalPath, $FnoxProvidersPath, $FnoxPersonaPath) |
        ForEach-Object { ConvertTo-TomlString -Value $_ }
    Write-GeneratedFile -Path (Join-Path $Directory 'fnox.toml') -Content ("#:schema https://fnox.jdx.dev/schema.json`nimport = [$($imports -join ', ')]`n")
    Write-GeneratedFile -Path (Join-Path $Directory 'persona.json') -Content (@{
        managedBy = 'dotfiles-persona'; persona = $Name; requiredEnv = @($Plan.RequiredEnv)
    } | ConvertTo-Json)
    if (-not $IsWindows) {
        & chmod 600 (Join-Path $Directory 'mcp.json') (Join-Path $Directory 'compose.yaml') (Join-Path $Directory 'fnox.toml') (Join-Path $Directory 'persona.json')
        if ($LASTEXITCODE -ne 0) { throw 'Cannot protect the generated 1MCP files.' }
    }
}
