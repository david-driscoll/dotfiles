#!/usr/bin/env pwsh
#MISE description="Create the 1MCP hub's first admin account from the HUB_ADMIN_PASSWORD fnox secret"

# The Admin Console (http://127.0.0.1:3050/admin) and `1mcp mcp restart` need an
# admin account even though the hub takes no inbound authentication.
# Store the password first, for example:
#   fnox set --global HUB_ADMIN_PASSWORD --provider keychain

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')
. (Join-Path $PSScriptRoot '../../scripts/1mcp.ps1')

$directory = Get-OneMcpConfigDirectory -HomeDir $HOME
$executable = Get-OneMcpExecutable
if (-not $executable) { throw 'The 1mcp binary is not installed; run mise install.' }
$state = Read-OneMcpJsonFile -Path (Join-Path $directory 'dotfiles-state.json')
if (-not $state) { throw 'The hub is not set up; apply a persona with mise bootstrap.' }

$password = (& (Get-FnoxExecutable) --no-daemon get HUB_ADMIN_PASSWORD 2>$null | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($password)) {
    throw 'fnox has no HUB_ADMIN_PASSWORD. Store one with: fnox set --global HUB_ADMIN_PASSWORD --provider keychain'
}
# 1MCP takes the password as an argument only; it is visible to this user's
# other processes for the moment the command runs.
$code = Invoke-OneMcp -Executable $executable -Directory $directory `
    -ArgumentList @('admin', 'bootstrap', '--username', [string]$state.persona, '--password', $password)
exit $code
