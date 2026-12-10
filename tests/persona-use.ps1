#!/usr/bin/env pwsh

$ErrorActionPreference = 'Stop'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "persona-use-$([Guid]::NewGuid().ToString('N'))"
$previousPersona = [Environment]::GetEnvironmentVariable('PERSONA', 'Process')

function mise {
    $global:LASTEXITCODE = 0
    if ($args.Count -eq 1 -and $args[0] -eq 'vars') { throw 'Expected a variable name.' }
    if ($args[1] -eq 'persona') { return 'saved' }
    if ($args[1] -like 'persona=*') {
        if ($global:simulateSaveFailure) { $global:LASTEXITCODE = 1; return }
        $global:savedPersona = $args[1].Substring(8)
        return
    }
    throw "Unexpected mise arguments: $args"
}

try {
    New-Item -ItemType Directory -Path $testRoot | Out-Null
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\.config\mise\tasks\persona\use.ps1') -Destination (Join-Path $testRoot 'use.ps1')
    Set-Content -LiteralPath (Join-Path $testRoot 'apply.ps1') -Value 'Write-Output $env:PERSONA'

    $env:PERSONA = 'environment'
    $actual = & (Join-Path $testRoot 'use.ps1') 'explicit'
    if ($actual -ne 'explicit') { throw 'Explicit persona was not passed to apply.' }
    if ($global:savedPersona -ne 'explicit') { throw 'Explicit persona was not saved.' }

    $env:PERSONA = 'environment'
    $actual = & (Join-Path $testRoot 'use.ps1')
    if ($actual -ne 'environment') { throw 'PERSONA environment variable was not passed to apply.' }
    if ($global:savedPersona -ne 'environment') { throw 'Environment persona was not saved.' }

    Remove-Item Env:\PERSONA
    $actual = & (Join-Path $testRoot 'use.ps1')
    if ($actual -ne 'saved') { throw 'Saved mise persona was not passed to apply.' }
    if ($global:savedPersona -ne 'saved') { throw 'Saved persona was not retained.' }

    Set-Content -LiteralPath (Join-Path $testRoot 'apply.ps1') -Value 'throw "apply failed"'
    try {
        & (Join-Path $testRoot 'use.ps1') 'failed' | Out-Null
        throw 'A failed apply should fail the task.'
    } catch {
        if ($_.Exception.Message -ne 'apply failed') { throw }
    }
    if ($global:savedPersona -ne 'failed') { throw 'The requested persona was not saved before apply.' }

    Set-Content -LiteralPath (Join-Path $testRoot 'apply.ps1') -Value 'Write-Output $env:PERSONA'
    try {
        & (Join-Path $testRoot 'use.ps1') '../invalid' | Out-Null
        throw 'An invalid persona should fail the task.'
    } catch {
        if ($_.Exception.Message -notmatch 'Invalid persona name') { throw }
    }
    if ($global:savedPersona -ne 'failed') { throw 'An invalid persona was saved.' }

    $global:simulateSaveFailure = $true
    try {
        & (Join-Path $testRoot 'use.ps1') 'explicit' | Out-Null
        throw 'A failed save should fail the task.'
    } catch {
        if ($_.Exception.Message -notmatch 'Could not save the persona mise variable') { throw }
    }
    Write-Output 'Persona selection tests passed.'
} finally {
    if ($null -eq $previousPersona) {
        Remove-Item Env:\PERSONA -ErrorAction SilentlyContinue
    } else {
        $env:PERSONA = $previousPersona
    }
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
