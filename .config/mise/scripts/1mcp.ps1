# The 1MCP hub: one native `1mcp serve --background` runtime per machine that
# fronts every MCP server this user configures. Dot-source after helpers.ps1.
#
# What it serves is rendered from three layers, later ones replacing whole
# server definitions of the same name:
#   1. mcp/1mcp/base.mcp.json           shared, plaintext, no secrets
#   2. personas/<name>.mcp.json         per persona, plaintext, no secrets (optional)
#   3. <config dir>/local.<name>.mcp.json  this machine only, never in the repo
# Layer 3 is filled in automatically: edits made to the running hub (`1mcp mcp
# add`, the management tools agents see) land in the deployed mcp.json, and the
# next apply moves whatever differs from layers 1 + 2 into the local file
# before rendering again.

# PERSONA_1MCP_PORT moves the listener for tests; clients expect 3050.
$script:OneMcpPort = if ($env:PERSONA_1MCP_PORT) { [int]$env:PERSONA_1MCP_PORT } else { 3050 }
$script:OneMcpHost = '127.0.0.1'
$script:OneMcpInternalTools = 'discovery,management'
$script:OneMcpAdminSecret = 'HUB_ADMIN_PASSWORD'
$script:OneMcpSections = @('mcpServers', 'mcpTemplates')
$script:OneMcpStateFile = 'dotfiles-state.json'
$script:OneMcpRenderedFile = 'rendered.mcp.json'
# A reference to one of these would configure 1MCP or the tools around it.
$script:OneMcpReservedInput = '^(ONE_MCP_|FNOX_|SOPS_|MISE_|DOCKER_)'

function Get-OneMcpConfigDirectory {
    <#
    .SYNOPSIS
        The directory 1MCP reads by default, so its CLI and hooks need no flag.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$HomeDir)

    if ($IsWindows -and $env:APPDATA -and $HomeDir -eq $HOME) { return (Join-Path $env:APPDATA '1mcp') }
    return (Join-Path $HomeDir '.config/1mcp')
}

function Get-OneMcpExecutable {
    <#
    .SYNOPSIS
        Path of the 1mcp binary, or nothing when it is not installed.
    .NOTES
        Background mode relaunches the program it was started as. That only
        works for the standalone release binary (what mise installs), not for
        npm's `1mcp` launcher link.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:PERSONA_1MCP_EXECUTABLE) { return $env:PERSONA_1MCP_EXECUTABLE }
    $command = Get-Command 1mcp -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { return $null }
    if ((Split-Path -Leaf (Split-Path -Parent $command.Source)) -eq 'shims') {
        $path = & mise which 1mcp 2>$null
        if ($LASTEXITCODE -eq 0 -and $path) { return ([string]$path).Trim() }
        return $null
    }
    return $command.Source
}

function ConvertTo-OneMcpCanonical {
    <#
    .SYNOPSIS
        Copy a JSON value with object keys sorted, so two definitions compare equal whatever order they were written in.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary], [object[]], [object])]
    param([Parameter(Mandatory)][AllowNull()]$Value)

    if ($Value -is [System.Collections.IDictionary]) {
        $sorted = [ordered]@{}
        foreach ($key in ($Value.Keys | Sort-Object { [string]$_ })) {
            $sorted[[string]$key] = ConvertTo-OneMcpCanonical -Value $Value[$key]
        }
        return $sorted
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        return , @($Value | ForEach-Object { ConvertTo-OneMcpCanonical -Value $_ })
    }
    return $Value
}

function Get-OneMcpServerFingerprint {
    <#
    .SYNOPSIS
        A comparable form of one server definition. `"disabled": false` is what 1MCP writes for an enabled server, so it counts as absent.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Server)

    $copy = [ordered]@{}
    foreach ($key in $Server.Keys) {
        if ($key -eq 'disabled' -and $Server[$key] -eq $false) { continue }
        $copy[$key] = $Server[$key]
    }
    return (ConvertTo-OneMcpCanonical -Value $copy | ConvertTo-Json -Depth 50 -Compress)
}

function Read-OneMcpJsonFile {
    <#
    .SYNOPSIS
        Read a JSON inventory file as nested ordered dictionaries, or nothing when the file is absent.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $text = Get-Content -LiteralPath $Path -Raw
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    try {
        $value = $text | ConvertFrom-Json -AsHashtable
    } catch {
        throw "Not valid JSON: $Path"
    }
    if ($value -isnot [System.Collections.IDictionary]) { throw "Expected a JSON object in $Path" }
    return $value
}

function Assert-OneMcpInventory {
    <#
    .SYNOPSIS
        Reject an inventory layer whose servers are not objects with a transport 1MCP knows.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Inventory,
        [Parameter(Mandatory)][string]$Source
    )

    foreach ($section in $script:OneMcpSections) {
        if (-not $Inventory.Contains($section)) { continue }
        if ($Inventory[$section] -isnot [System.Collections.IDictionary]) { throw "$section must be an object in $Source" }
        foreach ($name in $Inventory[$section].Keys) {
            $server = $Inventory[$section][$name]
            if ($server -isnot [System.Collections.IDictionary]) { throw "Server '$name' must be an object in $Source" }
            if ($server.Contains('type') -and $server.type -notin @('stdio', 'http', 'sse', 'streamableHttp')) {
                throw "Server '$name' has an unsupported type in $Source"
            }
            if (-not $server.Contains('command') -and -not $server.Contains('url')) {
                throw "Server '$name' needs a command or a url in $Source"
            }
        }
    }
}

function Merge-OneMcpInventory {
    <#
    .SYNOPSIS
        Layer inventories. A later layer replaces a whole server of the same name and adds keys to serverDefaults.
    .OUTPUTS
        An ordered dictionary in mcp.json shape.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][AllowNull()][System.Collections.IDictionary[]]$Layer)

    $merged = [ordered]@{}
    foreach ($inventory in $Layer) {
        if ($null -eq $inventory) { continue }
        foreach ($key in $inventory.Keys) {
            if ($key -eq 'sops') { continue }
            $isMap = $key -in $script:OneMcpSections -or $key -eq 'serverDefaults'
            if ($isMap -and $merged.Contains($key)) {
                foreach ($name in $inventory[$key].Keys) { $merged[$key][$name] = $inventory[$key][$name] }
            } elseif ($isMap) {
                $copy = [ordered]@{}
                foreach ($name in $inventory[$key].Keys) { $copy[$name] = $inventory[$key][$name] }
                $merged[$key] = $copy
            } else {
                $merged[$key] = $inventory[$key]
            }
        }
    }
    if (-not $merged.Contains('mcpServers')) { $merged['mcpServers'] = [ordered]@{} }
    return $merged
}

function Get-OneMcpDrift {
    <#
    .SYNOPSIS
        Work out what was changed on the running hub since the last apply.
    .DESCRIPTION
        Compares the deployed mcp.json with the repo layers as they were last
        rendered. A server that is new or different belongs to this machine and
        goes in Local. A repo server that was deleted is only reported: the
        next render brings it back, and `1mcp mcp disable` is the way to turn
        one off for good.
    .OUTPUTS
        An object with Local (mcp.json-shaped dictionary) and Removed (names).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][System.Collections.IDictionary]$Deployed,
        [Parameter(Mandatory)][AllowNull()][System.Collections.IDictionary]$Rendered
    )

    $local = [ordered]@{}
    $removed = [System.Collections.Generic.List[string]]::new()
    foreach ($section in $script:OneMcpSections) {
        $local[$section] = [ordered]@{}
        $live = if ($Deployed -and $Deployed.Contains($section)) { $Deployed[$section] } else { @{} }
        $repo = if ($Rendered -and $Rendered.Contains($section)) { $Rendered[$section] } else { @{} }
        foreach ($name in $live.Keys) {
            if ($live[$name] -isnot [System.Collections.IDictionary]) { continue }
            if (-not $repo.Contains($name) -or
                (Get-OneMcpServerFingerprint -Server $live[$name]) -ne (Get-OneMcpServerFingerprint -Server $repo[$name])) {
                $local[$section][$name] = $live[$name]
            }
        }
        foreach ($name in $repo.Keys) {
            if (-not $live.Contains($name)) { $removed.Add($name) }
        }
    }
    return [pscustomobject]@{ Local = $local; Removed = @($removed) }
}

function Read-OneMcpDeployedInventory {
    <#
    .SYNOPSIS
        Read the deployed mcp.json as the user left it: the `disabled` flag an apply added for a missing input is taken off again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter()][AllowNull()][System.Collections.IDictionary]$State
    )

    $deployed = Read-OneMcpJsonFile -Path (Join-Path $Directory 'mcp.json')
    if (-not $deployed -or -not $State -or -not $State.Contains('autoDisabled')) { return $deployed }
    foreach ($section in $script:OneMcpSections) {
        if (-not $deployed.Contains($section)) { continue }
        foreach ($name in @($State['autoDisabled'])) {
            $server = $deployed[$section][$name]
            if ($server -is [System.Collections.IDictionary] -and $server['disabled'] -eq $true) { $server.Remove('disabled') }
        }
    }
    return $deployed
}

function Get-OneMcpRequiredInput {
    <#
    .SYNOPSIS
        Names of the `$NAME` / `${NAME}` inputs a server definition (or serverDefaults) refers to.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][AllowNull()][System.Collections.IDictionary]$Definition)

    if ($null -eq $Definition) { return [string[]]@() }
    $json = $Definition | ConvertTo-Json -Depth 50 -Compress
    $names = foreach ($match in [regex]::Matches($json, '\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))')) {
        if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
    }
    return [string[]]@($names | Sort-Object -Unique)
}

function Expand-OneMcpPrivateOrigin {
    <#
    .SYNOPSIS
        Write resolved inputs into each server's oauth.privateNetworkOrigins.
    .DESCRIPTION
        1MCP substitutes `${NAME}` from .env in a server's url, env and
        headers, but compares oauth.privateNetworkOrigins as written, so a
        reference there never matches the origin it is meant to allow. Apply
        fills those entries in itself. The value then sits in the deployed
        mcp.json and the rendered copy, both private to the user, and never in
        a committed inventory. A reference that is not resolved is left alone;
        its server is written disabled anyway.
    .OUTPUTS
        None. The inventory is updated; a changed server is replaced by a copy.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Inventory,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Value
    )

    $pattern = '\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))'
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $inputName = if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
        if ($Value.Contains($inputName)) { [string]$Value[$inputName] } else { $match.Value }
    }
    foreach ($section in $script:OneMcpSections) {
        if (-not $Inventory.Contains($section)) { continue }
        foreach ($serverName in @($Inventory[$section].Keys)) {
            $server = $Inventory[$section][$serverName]
            if ($server -isnot [System.Collections.IDictionary] -or -not $server.Contains('oauth')) { continue }
            $oauth = $server['oauth']
            if ($oauth -isnot [System.Collections.IDictionary] -or -not $oauth.Contains('privateNetworkOrigins')) { continue }
            $origins = @($oauth['privateNetworkOrigins'])
            $expanded = @(foreach ($origin in $origins) { [regex]::Replace([string]$origin, $pattern, $evaluator) })
            if (($expanded -join "`n") -ceq ($origins -join "`n")) { continue }
            $oauthCopy = [ordered]@{}
            foreach ($key in $oauth.Keys) { $oauthCopy[$key] = $oauth[$key] }
            $oauthCopy['privateNetworkOrigins'] = $expanded
            $serverCopy = [ordered]@{}
            foreach ($key in $server.Keys) { $serverCopy[$key] = $server[$key] }
            $serverCopy['oauth'] = $oauthCopy
            $Inventory[$section][$serverName] = $serverCopy
        }
    }
}

function Assert-OneMcpNoLiteralSecret {
    <#
    .SYNOPSIS
        Refuse a committed inventory that holds a credential itself instead of a `${NAME}` reference.
    .DESCRIPTION
        Committed inventories are plaintext. A secret belongs in fnox, and the
        inventory refers to it as `${NAME}`; apply resolves that into the .env
        file. This catches the obvious slip: an env or header entry whose name
        says credential (token, secret, password, key, authorization, cookie)
        with a literal value, and a URL carrying credentials.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Inventory,
        [Parameter(Mandatory)][string]$Source
    )

    foreach ($section in $script:OneMcpSections) {
        if (-not $Inventory.Contains($section)) { continue }
        foreach ($name in $Inventory[$section].Keys) {
            $server = $Inventory[$section][$name]
            foreach ($map in 'env', 'headers') {
                if (-not $server.Contains($map) -or $server[$map] -isnot [System.Collections.IDictionary]) { continue }
                foreach ($key in $server[$map].Keys) {
                    $value = [string]$server[$map][$key]
                    if ($key -match '(?i)token|secret|password|passwd|authorization|cookie|credential|(^|[_-])key$' -and
                        $value -and $value -notmatch '\$\{?[A-Za-z_]') {
                        throw "Server '$name' in $Source sets $map '$key' to a literal value. Store it in fnox and write `${NAME} instead."
                    }
                }
            }
            if ($server.Contains('url') -and [string]$server['url'] -match '(?i)://[^/@\s]+:[^/@\s]+@|[?&](token|key|api_key|apikey|secret|password|access_token)=(?!\$)') {
                throw "Server '$name' in $Source has a credential in its URL. Store it in fnox and write `${NAME} instead."
            }
        }
    }
}

function Read-OneMcpOverlay {
    <#
    .SYNOPSIS
        Read a persona's own MCP servers (personas/<name>.mcp.json), if it has any.
    .DESCRIPTION
        The file is optional and plaintext: it names servers and refers to
        secrets as `${NAME}`, never holding one.
    .OUTPUTS
        The overlay as an ordered dictionary, or nothing when there is no file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $overlay = Read-OneMcpJsonFile -Path $Path
    if (-not $overlay) { return $null }
    if ($overlay.Contains('sops')) {
        throw "$Path is SOPS-encrypted. Persona MCP inventories are plaintext now: decrypt it in place (sops decrypt -i) and keep secrets in fnox as `${NAME} references."
    }
    Assert-OneMcpInventory -Inventory $overlay -Source $Path
    Assert-OneMcpNoLiteralSecret -Inventory $overlay -Source $Path
    return $overlay
}

function ConvertTo-OneMcpDotEnv {
    <#
    .SYNOPSIS
        Render resolved inputs as the .env file 1MCP reads beside mcp.json.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Value)

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Generated by the dotfiles 1MCP hub scripts. Secrets: never copy or commit this file.')
    foreach ($name in ($Value.Keys | Sort-Object)) {
        $text = [string]$Value[$name]
        if ($text -match "[`r`n]") { throw "1MCP input $name spans several lines, which a .env file cannot hold." }
        if ($text.Contains("'")) {
            $escaped = $text.Replace('\', '\\').Replace('"', '\"').Replace('$', '\$')
            $lines.Add("$name=`"$escaped`"")
        } else {
            $lines.Add("$name='$text'")
        }
    }
    return (($lines -join "`n") + "`n")
}

function Protect-OneMcpPath {
    <#
    .SYNOPSIS
        Make a generated file or directory readable by this user only (Unix; Windows relies on the profile's ACLs).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter()][switch]$Directory
    )

    if ($IsWindows -or -not (Test-Path -LiteralPath $Path)) { return }
    & chmod $(if ($Directory.IsPresent) { '700' } else { '600' }) $Path
    if ($LASTEXITCODE -ne 0) { throw "Cannot protect $Path" }
}

function Publish-OneMcpInventory {
    <#
    .SYNOPSIS
        Render the hub's config directory for one persona.
    .DESCRIPTION
        Moves live edits into the machine-local layer, merges the three layers,
        resolves the inputs the result refers to, and writes mcp.json, .env,
        config.toml and the state files. A server whose input cannot be
        resolved is written disabled, with a warning, so that a locked vault
        costs that one server and not the whole apply. Nothing is started here.
    .PARAMETER SecretResolver
        Called with an input name; returns its value, or nothing when it cannot be resolved.
    .OUTPUTS
        An object describing what was rendered.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$DotfilesDir,
        [Parameter(Mandatory)][string]$Name,
        [Parameter()][AllowNull()][System.Collections.IDictionary]$Overlay,
        [Parameter(Mandatory)][scriptblock]$SecretResolver
    )

    $sourceDir = Join-Path $DotfilesDir 'mcp/1mcp'
    $basePath = Join-Path $sourceDir 'base.mcp.json'
    $base = Read-OneMcpJsonFile -Path $basePath
    if (-not $base) { throw "Shared 1MCP inventory not found: $basePath" }
    Assert-OneMcpInventory -Inventory $base -Source $basePath
    Assert-OneMcpNoLiteralSecret -Inventory $base -Source $basePath
    if ($Overlay) {
        Assert-OneMcpInventory -Inventory $Overlay -Source "personas/$Name.mcp.json"
        Assert-OneMcpNoLiteralSecret -Inventory $Overlay -Source "personas/$Name.mcp.json"
    }

    New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    Protect-OneMcpPath -Path $Directory -Directory
    $statePath = Join-Path $Directory $script:OneMcpStateFile
    $renderedPath = Join-Path $Directory $script:OneMcpRenderedFile
    $state = Read-OneMcpJsonFile -Path $statePath
    if ($state -and $state.managedBy -ne 'dotfiles-1mcp') { throw "Unrecognised state file: $statePath" }

    # Live edits belong to the persona that was active when they were made.
    $deployed = Read-OneMcpDeployedInventory -Directory $Directory -State $state
    $previousName = if ($state) { [string]$state.persona } else { $Name }
    $removed = @()
    if ($deployed) {
        # With no state file the directory was set up by hand: keep all of it.
        $previousRender = if ($state) { Read-OneMcpJsonFile -Path $renderedPath } else { $null }
        $drift = Get-OneMcpDrift -Deployed $deployed -Rendered $previousRender
        $removed = @($drift.Removed)
        $previousLocalPath = Join-Path $Directory "local.$previousName.mcp.json"
        $content = ($drift.Local | ConvertTo-Json -Depth 50) + "`n"
        Write-GeneratedFile -Path $previousLocalPath -Content $content
        Protect-OneMcpPath -Path $previousLocalPath
    }

    $localPath = Join-Path $Directory "local.$Name.mcp.json"
    $local = Read-OneMcpJsonFile -Path $localPath
    if ($local) { Assert-OneMcpInventory -Inventory $local -Source $localPath }
    $repoLayers = Merge-OneMcpInventory -Layer @($base, $Overlay)
    $inventory = Merge-OneMcpInventory -Layer @($repoLayers, $local)

    # Resolve inputs. serverDefaults reach every server, so theirs are required by all.
    $resolved = [ordered]@{}
    $unresolved = [System.Collections.Generic.List[string]]::new()
    $resolve = {
        param([string]$InputName)
        if ($InputName -match $script:OneMcpReservedInput) { throw "1MCP input $InputName uses a reserved prefix." }
        if ($resolved.Contains($InputName)) { return $true }
        if ($unresolved.Contains($InputName)) { return $false }
        $value = & $SecretResolver $InputName
        if ([string]::IsNullOrEmpty([string]$value)) { $unresolved.Add($InputName); return $false }
        $resolved[$InputName] = [string]$value
        return $true
    }
    $defaults = if ($inventory.Contains('serverDefaults')) { $inventory['serverDefaults'] } else { $null }
    foreach ($inputName in (Get-OneMcpRequiredInput -Definition $defaults)) {
        if (-not (& $resolve $inputName)) { throw "1MCP serverDefaults need $inputName, which could not be resolved." }
    }
    $disabled = [System.Collections.Generic.List[string]]::new()
    $autoDisabled = [System.Collections.Generic.List[string]]::new()
    foreach ($section in $script:OneMcpSections) {
        if (-not $inventory.Contains($section)) { continue }
        foreach ($serverName in @($inventory[$section].Keys)) {
            $server = $inventory[$section][$serverName]
            if ($server.Contains('disabled') -and $server['disabled'] -eq $true) { continue }
            $missing = @(Get-OneMcpRequiredInput -Definition $server | Where-Object { -not (& $resolve $_) })
            if ($missing.Count -eq 0) { continue }
            # 1MCP would send the literal "${NAME}" to the backend.
            $copy = [ordered]@{}
            foreach ($key in $server.Keys) { $copy[$key] = $server[$key] }
            $copy['disabled'] = $true
            $inventory[$section][$serverName] = $copy
            $autoDisabled.Add($serverName)
            $disabled.Add("$serverName ($($missing -join ', '))")
        }
    }

    # The rendered copy gets the same values, or the next apply would read them as a live edit.
    Expand-OneMcpPrivateOrigin -Inventory $inventory -Value $resolved
    Expand-OneMcpPrivateOrigin -Inventory $repoLayers -Value $resolved

    $files = [ordered]@{
        'mcp.json'                  = ($inventory | ConvertTo-Json -Depth 50) + "`n"
        $script:OneMcpRenderedFile  = ($repoLayers | ConvertTo-Json -Depth 50) + "`n"
        '.env'                      = ConvertTo-OneMcpDotEnv -Value $resolved
        'config.toml'               = Get-Content -LiteralPath (Join-Path $sourceDir 'config.toml') -Raw
        $script:OneMcpStateFile     = ([ordered]@{
                managedBy    = 'dotfiles-1mcp'
                persona      = $Name
                inputs       = @($resolved.Keys)
                autoDisabled = @($autoDisabled)
            } | ConvertTo-Json) + "`n"
    }
    foreach ($file in $files.GetEnumerator()) {
        $path = Join-Path $Directory $file.Key
        Write-GeneratedFile -Path $path -Content $file.Value
        Protect-OneMcpPath -Path $path
    }

    $localNames = @(if ($local) { foreach ($section in $script:OneMcpSections) { if ($local.Contains($section)) { $local[$section].Keys } } })
    return [pscustomobject]@{
        Directory     = $Directory
        Persona       = $Name
        Servers       = @($inventory['mcpServers'].Keys)
        Templates     = @(if ($inventory.Contains('mcpTemplates')) { $inventory['mcpTemplates'].Keys })
        Local         = $localNames
        Removed       = $removed
        Disabled      = @($disabled)
        Inputs        = @($resolved.Keys)
    }
}

function Get-OneMcpStatus {
    <#
    .SYNOPSIS
        Describe the deployed inventory and what differs from the last render, without changing anything.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)

    $state = Read-OneMcpJsonFile -Path (Join-Path $Directory $script:OneMcpStateFile)
    $deployed = Read-OneMcpDeployedInventory -Directory $Directory -State $state
    if (-not $state -or -not $deployed) {
        return [pscustomobject]@{ Managed = $false; Persona = $null; Servers = @(); Templates = @(); Local = @(); Pending = @(); Removed = @() }
    }
    $rendered = Read-OneMcpJsonFile -Path (Join-Path $Directory $script:OneMcpRenderedFile)
    $drift = Get-OneMcpDrift -Deployed $deployed -Rendered $rendered
    $local = Read-OneMcpJsonFile -Path (Join-Path $Directory "local.$($state.persona).mcp.json")
    $kept = @(if ($local) { foreach ($section in $script:OneMcpSections) { if ($local.Contains($section)) { $local[$section].Keys } } })
    $live = @(foreach ($section in $script:OneMcpSections) { $drift.Local[$section].Keys })
    return [pscustomobject]@{
        Managed   = $true
        Persona   = [string]$state.persona
        Servers   = @($deployed['mcpServers'].Keys)
        Templates = @(if ($deployed.Contains('mcpTemplates')) { $deployed['mcpTemplates'].Keys })
        # Already in the machine-local layer.
        Local     = $kept
        # Changed on the running hub since the last apply; the next apply keeps them.
        Pending   = @($live | Where-Object { $_ -notin $kept })
        Removed   = @($drift.Removed)
    }
}

function Invoke-OneMcp {
    <#
    .SYNOPSIS
        Run the 1mcp CLI against the hub's config directory and return its exit code.
    .NOTES
        Settings go on the command line. An ONE_MCP_* variable in the caller's
        environment can make `serve --background` reject its own launch options.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter()][switch]$Quiet
    )

    $saved = @{}
    foreach ($entry in @(Get-ChildItem Env: | Where-Object { $_.Name -like 'ONE_MCP_*' })) {
        $saved[$entry.Name] = $entry.Value
        Remove-Item -LiteralPath "Env:$($entry.Name)"
    }
    $previousDoNotTrack = $env:DO_NOT_TRACK
    $env:DO_NOT_TRACK = 'true'
    try {
        if ($Quiet.IsPresent) {
            & $Executable @ArgumentList --config-dir $Directory *> $null
        } else {
            & $Executable @ArgumentList --config-dir $Directory 2>&1 |
                Where-Object { "$_" -notmatch 'DeprecationWarning|--trace-deprecation' } |
                ForEach-Object { Write-Information "$_" -InformationAction Continue }
        }
        return $LASTEXITCODE
    } finally {
        if ($null -ne $previousDoNotTrack) { $env:DO_NOT_TRACK = $previousDoNotTrack } else { Remove-Item Env:\DO_NOT_TRACK -ErrorAction SilentlyContinue }
        foreach ($name in $saved.Keys) { Set-Item -LiteralPath "Env:$name" -Value $saved[$name] }
    }
}

function Sync-OneMcpPreset {
    <#
    .SYNOPSIS
        Replace the hub's presets with the ones declared in mcp/1mcp/presets.json.
    .DESCRIPTION
        1MCP parses the filter expressions itself (`1mcp preset create`), so the
        stored query always matches the installed version. Presets created by
        hand on the machine are not kept: declare them in the repo.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$DotfilesDir
    )

    $presets = Read-OneMcpJsonFile -Path (Join-Path $DotfilesDir 'mcp/1mcp/presets.json')
    if (-not $presets) { return }
    $presetFile = Join-Path $Directory 'presets.json'
    if (Test-Path -LiteralPath $presetFile) { Remove-Item -LiteralPath $presetFile -Force }
    foreach ($presetName in $presets.Keys) {
        if ($presetName -notmatch '^[A-Za-z0-9_-]+$') { throw "Invalid preset name '$presetName'." }
        $arguments = @('preset', 'create', $presetName, '--filter', [string]$presets[$presetName].filter)
        if ($presets[$presetName].description) { $arguments += @('--description', [string]$presets[$presetName].description) }
        $code = Invoke-OneMcp -Executable $Executable -Directory $Directory -ArgumentList $arguments -Quiet
        if ($code -ne 0) { throw "1MCP rejected preset '$presetName' (filter: $($presets[$presetName].filter))." }
    }
}

function Start-OneMcpHub {
    <#
    .SYNOPSIS
        Make sure the hub is running with the rendered configuration.
    .DESCRIPTION
        Starts the supervised background runtime when none is running, and
        otherwise replaces it, letting in-flight tool calls drain first.
        Restarting is what picks up config.toml and a new persona's inputs.
    .PARAMETER OnlyIfStopped
        Leave a healthy runtime alone (what the login service wants).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter()][switch]$OnlyIfStopped
    )

    $launch = @('--port', "$script:OneMcpPort", '--host', $script:OneMcpHost, '--internal-tools', $script:OneMcpInternalTools)
    # serve --status: 0 ready, 3 not running, 4 not ready, 5 restarting, 6 crash loop, 7 orphaned.
    $status = Invoke-OneMcp -Executable $Executable -Directory $Directory -ArgumentList @('serve', '--status') -Quiet
    if ($status -eq 0 -and $OnlyIfStopped.IsPresent) { return }
    $action = if ($status -eq 3) { '--background' } else { '--restart' }
    if (-not $PSCmdlet.ShouldProcess($Directory, "1mcp serve $action")) { return }
    $code = Invoke-OneMcp -Executable $Executable -Directory $Directory -ArgumentList (@('serve', $action) + $launch)
    if ($code -ne 0) {
        throw "1MCP did not start (serve $action exited $code). Check: 1mcp serve --status; log: $(Join-Path $Directory 'logs/server.log')"
    }
}

function Stop-OneMcpHub {
    <#
    .SYNOPSIS
        Stop the background runtime if one is running.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string]$Directory
    )

    $status = Invoke-OneMcp -Executable $Executable -Directory $Directory -ArgumentList @('serve', '--status') -Quiet
    if ($status -eq 3) { return }
    if (-not $PSCmdlet.ShouldProcess($Directory, '1mcp serve --stop')) { return }
    $code = Invoke-OneMcp -Executable $Executable -Directory $Directory -ArgumentList @('serve', '--stop')
    if ($code -ne 0) { throw "1MCP did not stop (exit $code). Check: 1mcp serve --status" }
}

function Initialize-OneMcpAdmin {
    <#
    .SYNOPSIS
        Make sure the hub has its admin account, creating the password when there is none.
    .DESCRIPTION
        The Admin Console and `1mcp mcp restart` need an admin account even
        though the hub takes no inbound authentication. The account is named
        after the persona that created it. Its password is a random value kept
        only in fnox (HUB_ADMIN_PASSWORD); read it with `fnox get`.
        Needs a running hub. Does nothing once the account exists.
    .PARAMETER SecretResolver
        Called with a secret name; returns its value, or nothing.
    .PARAMETER SecretWriter
        Called with a secret name and a value to store.
    .OUTPUTS
        'Exists', 'Created', or 'PasswordMissing' (the account exists but fnox no longer has its password).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$SecretResolver,
        [Parameter(Mandatory)][scriptblock]$SecretWriter
    )

    $password = [string](& $SecretResolver $script:OneMcpAdminSecret)
    $adminDir = Join-Path $Directory 'admin'
    $hasAccount = (Test-Path -LiteralPath $adminDir) -and
        @(Get-ChildItem -LiteralPath $adminDir -File -Filter 'admin-state*' -ErrorAction SilentlyContinue).Count -gt 0
    if ($hasAccount) {
        if ([string]::IsNullOrEmpty($password)) { return 'PasswordMissing' }
        return 'Exists'
    }
    if ([string]::IsNullOrEmpty($password)) {
        $bytes = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
        $password = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        & $SecretWriter $script:OneMcpAdminSecret $password
        # Never create an account whose password was not kept.
        if ([string](& $SecretResolver $script:OneMcpAdminSecret) -cne $password) {
            throw "fnox did not keep $($script:OneMcpAdminSecret); the admin account was not created."
        }
    }
    # 1MCP takes the password as an argument only; it is visible to this
    # user's other processes for the moment the command runs.
    $code = Invoke-OneMcp -Executable $Executable -Directory $Directory -Quiet `
        -ArgumentList @('admin', 'bootstrap', '--username', $Name, '--password', $password)
    if ($code -ne 0) { throw "1mcp admin bootstrap exited $code." }
    return 'Created'
}

function Update-OneMcpAdmin {
    <#
    .SYNOPSIS
        Initialize-OneMcpAdmin with fnox as the secret store, reporting the outcome. A failure is a warning: the hub works without the account.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Executable,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Name
    )

    if (-not $PSCmdlet.ShouldProcess($Directory, "Set up the 1MCP admin account '$Name'")) { return }
    $fnox = Get-FnoxExecutable
    $read = {
        param([string]$SecretName)
        $value = & $fnox --no-daemon get $SecretName 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return (($value -join "`n").Trim())
    }.GetNewClosure()
    # Piped, so the value is never on a command line. Stored in the machine's
    # fnox config with its default provider.
    $write = {
        param([string]$SecretName, [string]$Value)
        $Value | & $fnox --no-daemon set --global $SecretName --description '1MCP hub admin password (generated by the dotfiles)' *> $null
        if ($LASTEXITCODE -ne 0) { throw "fnox could not store $SecretName." }
    }.GetNewClosure()
    try {
        $outcome = Initialize-OneMcpAdmin -Executable $Executable -Directory $Directory -Name $Name -SecretResolver $read -SecretWriter $write
    } catch {
        Write-Warning "[1mcp] No admin account was set up: $($_.Exception.Message) Retry with: mise run mcp:admin"
        return
    }
    switch ($outcome) {
        'Created' { Write-Output "[1mcp] Created admin account '$Name' for http://$($script:OneMcpHost):$($script:OneMcpPort)/admin. Password: fnox get $($script:OneMcpAdminSecret)" }
        'PasswordMissing' {
            Write-Warning "[1mcp] The hub has an admin account, but fnox has no $($script:OneMcpAdminSecret) for this persona. To start over: stop the hub, delete $(Join-Path $Directory 'admin'), and run mise run mcp:apply."
        }
    }
}

function Update-OneMcpHub {
    <#
    .SYNOPSIS
        Render the hub for a persona and (re)start it. The one entry point persona-apply.ps1 and `mise run mcp:apply` share.
    .DESCRIPTION
        Inputs are read with fnox from the machine's own configuration, which
        imports the selected persona's store. PERSONA_SKIP_1MCP_RUNTIME=1
        renders the files and leaves the runtime alone (tests, CI).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$HomeDir,
        [Parameter(Mandatory)][string]$DotfilesDir,
        [Parameter(Mandatory)][string]$Name,
        [Parameter()][AllowNull()][System.Collections.IDictionary]$Overlay
    )

    $directory = Get-OneMcpConfigDirectory -HomeDir $HomeDir
    if (-not $PSCmdlet.ShouldProcess($directory, "Render and restart the 1MCP hub for '$Name'")) { return }
    $fnox = Get-FnoxExecutable
    $resolver = {
        param([string]$InputName)
        $value = & $fnox --no-daemon get $InputName 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return (($value -join "`n").Trim())
    }.GetNewClosure()
    $result = Publish-OneMcpInventory -Directory $directory -DotfilesDir $DotfilesDir -Name $Name -Overlay $Overlay -SecretResolver $resolver

    Write-Output "[1mcp] Rendered $($result.Servers.Count) servers and $($result.Templates.Count) templates for '$Name' in $directory."
    if ($result.Local.Count -gt 0) { Write-Output "[1mcp] Kept from this machine (local.$Name.mcp.json): $($result.Local -join ', ')" }
    foreach ($entry in $result.Disabled) { Write-Warning "[1mcp] Disabled until its input can be read from fnox: $entry" }
    if ($result.Removed.Count -gt 0) {
        Write-Warning "[1mcp] Restored servers that were deleted on the running hub: $($result.Removed -join ', '). Use '1mcp mcp disable <name>' to turn one off for good."
    }

    if ($env:PERSONA_SKIP_1MCP_RUNTIME -eq '1') { return }
    $executable = Get-OneMcpExecutable
    if (-not $executable) {
        Write-Warning '[1mcp] The 1mcp binary is not installed yet (mise install); the hub was rendered but not started.'
        return
    }
    # The stored preference is what a background runtime obeys.
    $null = Invoke-OneMcp -Executable $executable -Directory $directory -ArgumentList @('telemetry', 'disable') -Quiet
    Sync-OneMcpPreset -Executable $executable -Directory $directory -DotfilesDir $DotfilesDir
    Start-OneMcpHub -Executable $executable -Directory $directory
    Update-OneMcpAdmin -Executable $executable -Directory $directory -Name $Name
    Write-Output "[1mcp] Hub running at http://$($script:OneMcpHost):$($script:OneMcpPort)/mcp"
}
