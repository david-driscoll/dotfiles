#!/usr/bin/env pwsh
#MISE description="Re-render the 1MCP hub for the active persona (keeping live edits) and restart it"

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')
. (Join-Path $PSScriptRoot '../../scripts/1mcp.ps1')

$name = if ($env:PERSONA) { $env:PERSONA.Trim() } else { ([string](& mise vars persona)).Trim() }
if ([string]::IsNullOrWhiteSpace($name)) { throw 'No persona selected: save one with mise vars persona=<name> and run mise bootstrap.' }
if ($name -notmatch '^[a-z0-9][a-z0-9-]*$') { throw "Invalid persona name '$name'." }

$dotfilesDir = if ($env:PERSONA_DOTFILES_DIR) { $env:PERSONA_DOTFILES_DIR } else { Join-Path $HOME 'dotfiles' }
$overlayPath = Join-Path $dotfilesDir "personas/$name.mcp.json"
$overlay = $null
if (Test-Path -LiteralPath $overlayPath -PathType Leaf) {
    $personaPath = Join-Path $dotfilesDir "personas/$name.yaml"
    $ageKey = (& (Get-FnoxExecutable) --no-daemon get SOPS_AGE_KEY | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($ageKey)) {
        throw 'fnox could not retrieve SOPS_AGE_KEY; apply the persona first (mise bootstrap).'
    }
    $keysJson = (Invoke-SopsDecrypt -Path $personaPath -AgeKey $ageKey) | & yq -o=json '.age.public_keys // []' -
    if ($LASTEXITCODE -ne 0) { throw "Failed to parse $personaPath." }
    $overlay = Read-OneMcpOverlay -Path $overlayPath -Name $name -AgeKey $ageKey `
        -AdminRecipient @(Get-AdminAgeRecipients -DotfilesDir $dotfilesDir) `
        -PersonaRecipient @(($keysJson | ConvertFrom-Json) | Where-Object { $_ })
}
Update-OneMcpHub -HomeDir $HOME -DotfilesDir $dotfilesDir -Name $name -Overlay $overlay
