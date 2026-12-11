#!/usr/bin/env pwsh

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\.config\mise\scripts\helpers.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) "persona-admin-$([guid]::NewGuid().ToString('N'))"
$previousAdminKey = [Environment]::GetEnvironmentVariable('PERSONA_ADMIN_AGE_KEY', 'Process')
function yq {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq '(.sops.key_groups // []) | length') { return $global:groupCount }
    if ($args[1] -like '*creation_rules*') { return ConvertTo-Json -InputObject $global:policyKeys -Compress }
    return ConvertTo-Json -InputObject $global:neoKeys -Compress
}

try {
    New-Item -ItemType Directory -Path (Join-Path $root 'personas') -Force | Out-Null
    New-Item -ItemType File -Path (Join-Path $root 'personas\neo.yaml') | Out-Null
    $global:groupCount = 0
    $global:neoKeys = @('age1neo', 'age1classic')
    $global:policyKeys = @('age1classic', 'age1neo')
    $env:PERSONA_ADMIN_AGE_KEY = 'age1other'
    $actual = @(Get-AdminAgeRecipients -DotfilesDir $root)
    if ($actual.Count -ne 2 -or 'age1neo' -notin $actual -or 'age1classic' -notin $actual) {
        throw 'Admin recipients did not come from neo.'
    }

    $global:neoKeys = @('age1neo', 'age1other')
    try {
        Get-AdminAgeRecipients -DotfilesDir $root | Out-Null
        throw 'Mismatched neo recipients were accepted.'
    } catch {
        if ($_.Exception.Message -notmatch 'Recipient policy violation') { throw }
    }

    $global:groupCount = 2
    try {
        Get-AdminAgeRecipients -DotfilesDir $root | Out-Null
        throw 'Multiple SOPS key groups were accepted.'
    } catch {
        if ($_.Exception.Message -notmatch 'Shamir') { throw }
    }
    Write-Output 'Admin recipient tests passed.'
} finally {
    [Environment]::SetEnvironmentVariable('PERSONA_ADMIN_AGE_KEY', $previousAdminKey, 'Process')
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
