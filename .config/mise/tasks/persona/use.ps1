#!/usr/bin/env pwsh
#MISE raw=true
#MISE description="Apply a named persona to this machine"

[CmdletBinding()]
param([string]$Name)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Name)) {
    $Name = $env:PERSONA
}
if ([string]::IsNullOrWhiteSpace($Name)) {
    $Name = [string](& mise vars persona)
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
if ([string]::IsNullOrWhiteSpace($Name)) {
    throw 'Specify a persona name, set PERSONA, or save one with mise vars persona=<name>.'
}

$env:PERSONA = $Name.Trim()
if ($env:PERSONA -notmatch '^[a-z0-9][a-z0-9-]*$') {
    throw "Invalid persona name '$env:PERSONA'. Use lowercase letters, digits, and hyphens."
}
& mise vars "persona=$env:PERSONA" | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Could not save the persona mise variable for '$env:PERSONA'."
}
& (Join-Path $PSScriptRoot 'apply.ps1')
