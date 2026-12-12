#!/usr/bin/env pwsh
#MISE description="Re-render the 1MCP hub for the active persona (keeping live edits) and restart it"

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')
. (Join-Path $PSScriptRoot '../../scripts/1mcp.ps1')

$name = if ($env:PERSONA) { $env:PERSONA.Trim() } else { ([string](& mise vars persona)).Trim() }
if ([string]::IsNullOrWhiteSpace($name)) { throw 'No persona selected: save one with mise vars persona=<name> and run mise bootstrap.' }
if ($name -notmatch '^[a-z0-9][a-z0-9-]*$') { throw "Invalid persona name '$name'." }

$dotfilesDir = if ($env:PERSONA_DOTFILES_DIR) { $env:PERSONA_DOTFILES_DIR } else { Join-Path $HOME 'dotfiles' }
$overlay = Read-OneMcpOverlay -Path (Join-Path $dotfilesDir "personas/$name.mcp.json")
Update-OneMcpHub -HomeDir $HOME -DotfilesDir $dotfilesDir -Name $name -Overlay $overlay
