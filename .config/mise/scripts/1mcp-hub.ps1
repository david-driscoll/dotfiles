#!/usr/bin/env pwsh
# Starts the 1MCP hub if it is not already running. The `1mcp-hub` user service
# in config.toml runs this at login; it exits as soon as 1MCP's own supervisor
# has taken over. Does nothing until a persona has rendered the hub's config.
#
# Run it through `mise exec` from the home directory: the environment this
# process has is the one every stdio backend inherits, so it must carry the
# mise tool paths (npx, gh, dotnet, ...).

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'helpers.ps1')
. (Join-Path $PSScriptRoot '1mcp.ps1')

$directory = Get-OneMcpConfigDirectory -HomeDir $HOME
if (-not (Test-Path -LiteralPath (Join-Path $directory 'dotfiles-state.json') -PathType Leaf)) {
    Write-Output '[1mcp] No persona has set up the hub on this machine; nothing to start.'
    exit 0
}
$executable = Get-OneMcpExecutable
if (-not $executable) { throw 'The 1mcp binary is not installed; run mise install.' }
Start-OneMcpHub -Executable $executable -Directory $directory -OnlyIfStopped
