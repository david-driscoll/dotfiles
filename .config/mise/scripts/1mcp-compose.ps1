#!/usr/bin/env pwsh
# Compose frontend used by mise bootstrap. Never print resolved credentials.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$RuntimeDirectory,
    [string]$FnoxExecutable,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$ComposeArguments
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'helpers.ps1')
$state = Get-Content -LiteralPath (Join-Path $RuntimeDirectory 'persona.json') -Raw | ConvertFrom-Json
if ($state.managedBy -ne 'dotfiles-persona') { throw 'Refusing to run an unmanaged 1MCP deployment.' }
$config = Join-Path $RuntimeDirectory 'fnox.toml'
if (-not (Test-Path -LiteralPath $config -PathType Leaf)) { throw '1MCP persona fnox configuration is missing; reapply the persona.' }
$saved = @{}
$names = @('FNOX_CONFIG_DIR', 'FNOX_PROFILE', 'FNOX_NO_DEFAULTS', 'COMPOSE_DISABLE_ENV_FILE') + @($state.requiredEnv)
foreach ($key in $names) { $saved[$key] = [Environment]::GetEnvironmentVariable($key) }
try {
    # Isolate global fnox discovery and fix the profile: the caller's cwd,
    # project config, old persona variables and FNOX_PROFILE must not win.
    $env:FNOX_CONFIG_DIR = $RuntimeDirectory
    $env:FNOX_PROFILE = 'default'
    Remove-Item Env:\FNOX_NO_DEFAULTS -ErrorAction SilentlyContinue
    $env:COMPOSE_DISABLE_ENV_FILE = 'true'
    $selection = @()
    foreach ($key in $state.requiredEnv) {
        if ($key -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') { throw 'Invalid 1MCP environment input name.' }
        [Environment]::SetEnvironmentVariable($key, $null)
        $selection += @('--only', $key)
    }
    if ($selection.Count -eq 0) { $selection = @('--except', '*') }
    $fnox = if ($FnoxExecutable) { $FnoxExecutable } else { Get-FnoxExecutable }
    & $fnox --config $config --profile default --no-daemon --non-interactive --if-missing error exec @selection -- docker compose @ComposeArguments
    $result = $LASTEXITCODE
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
}
exit $result
