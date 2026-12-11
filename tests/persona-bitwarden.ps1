#!/usr/bin/env pwsh
# Exercises the Bitwarden item helpers that `mise persona:new` uses, against a
# fake `bw` that keeps its vault in a JSON file. No real vault is contacted.

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../.config/mise/scripts/helpers.ps1')

$testRoot = Join-Path ([IO.Path]::GetTempPath()) "persona-bitwarden-$([Guid]::NewGuid().ToString('N'))"
$savedEnv = @{}
foreach ($name in @('BW_SESSION', 'FNOX_BW_SESSION', 'FAKE_BW_ROOT', 'FAKE_BW_STATUS')) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

function Assert-That {
    param([bool]$Condition, [string]$Message, [string]$Detail)
    if (-not $Condition) { throw "FAILED: $Message`n$Detail" }
    Write-Output "ok - $Message"
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern, [string]$Message)
    try { & $Action | Out-Null } catch {
        Assert-That ($_.Exception.Message -match $Pattern) $Message $_.Exception.Message
        return
    }
    throw "FAILED: $Message`n(no error was thrown)"
}

try {
    New-Item -ItemType Directory -Path $testRoot | Out-Null
    $fakeScript = Join-Path $testRoot 'fake-bw.ps1'
    Set-Content -LiteralPath $fakeScript -Encoding utf8NoBOM -Value @'
$root = $env:FAKE_BW_ROOT
Add-Content -LiteralPath (Join-Path $root 'calls.log') -Value ($args -join ' ')
$vaultPath = Join-Path $root 'vault.json'
$vault = @(if (Test-Path -LiteralPath $vaultPath) { Get-Content -LiteralPath $vaultPath -Raw | ConvertFrom-Json | ForEach-Object { $_ } })
$command = ($args | Select-Object -First 2) -join ' '
if ($command -eq 'status') { "{`"status`":`"$($env:FAKE_BW_STATUS)`"}"; exit 0 }
if ($command -eq 'unlock --raw') { if ($env:FAKE_BW_STATUS -eq 'locked') { 'session-token'; exit 0 } else { exit 1 } }
if ($command -eq 'encode') { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($input | Out-String).Trim())); exit 0 }
if ($env:BW_SESSION -ne 'session-token') { [Console]::Error.WriteLine('Vault is locked.'); exit 1 }
switch ($command) {
    'sync' { 'Syncing complete.' }
    'list items' { ConvertTo-Json -InputObject @($vault | Where-Object { $_.name -like "*$($args[3])*" }) -Depth 10 -Compress }
    'get template' { '{"organizationId":null,"folderId":null,"type":1,"name":"Item name","notes":"Some notes","favorite":false,"fields":[],"login":null,"secureNote":null,"card":null,"identity":null,"reprompt":0}' }
    'create item' {
        $item = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($input | Out-String).Trim())) | ConvertFrom-Json
        $item | Add-Member -NotePropertyName id -NotePropertyValue ([Guid]::NewGuid().ToString())
        if ($env:FAKE_BW_CORRUPT) { $item.login.password = 'something else' }
        ConvertTo-Json -InputObject @($vault + $item) -Depth 10 | Set-Content -LiteralPath $vaultPath -Encoding utf8NoBOM
        $item | ConvertTo-Json -Depth 10 -Compress
    }
    'get password' { $wanted = $args[2]; ($vault | Where-Object { $_.id -eq $wanted }).login.password }
    default { exit 2 }
}
exit 0
'@
    $pwshPath = (Get-Process -Id $PID).Path
    if ($IsWindows) {
        $bw = Join-Path $testRoot 'bw.cmd'
        Set-Content -LiteralPath $bw -Encoding ascii -Value "@`"$pwshPath`" -NoProfile -File `"$fakeScript`" %*"
    } else {
        $bw = Join-Path $testRoot 'bw'
        Set-Content -LiteralPath $bw -Encoding utf8NoBOM -Value "#!/bin/sh`nexec '$pwshPath' -NoProfile -File '$fakeScript' `"`$@`""
        & chmod +x $bw
    }
    $env:FAKE_BW_ROOT = $testRoot
    Remove-Item Env:\BW_SESSION, Env:\FNOX_BW_SESSION -ErrorAction SilentlyContinue
    # A placeholder in the shape of an age identity, built here so no key-shaped literal is committed.
    $secret = 'AGE-SECRET-KEY-' + '1' + ('Q' * 58)

    # Session: logged out is an error, a locked vault is unlocked, an existing token is reused.
    $env:FAKE_BW_STATUS = 'unauthenticated'
    Assert-Throws { Get-BitwardenSession -Bw $bw } 'bw login' 'a logged-out CLI asks for bw login'
    $env:FAKE_BW_STATUS = 'locked'
    $session = Get-BitwardenSession -Bw $bw
    Assert-That ($session -eq 'session-token') 'a locked vault is unlocked with bw unlock --raw'
    $env:FNOX_BW_SESSION = 'from-env'
    Assert-That ((Get-BitwardenSession -Bw $bw) -eq 'from-env') 'a session already in the environment is reused'
    Remove-Item Env:\FNOX_BW_SESSION

    # Create, then read back.
    $id = New-BitwardenAgeKeyItem -Bw $bw -Session $session -Name 'persona-trinity-age-key' -PersonaName 'trinity' -SecretKey $secret
    $vault = @(Get-Content -LiteralPath (Join-Path $testRoot 'vault.json') -Raw | ConvertFrom-Json)
    Assert-That ($vault.Count -eq 1 -and $vault[0].id -eq $id -and $vault[0].type -eq 1 -and $vault[0].name -eq 'persona-trinity-age-key') 'a login item is created under the requested name'
    Assert-That ($vault[0].login.password -ceq $secret -and $vault[0].login.username -eq 'trinity') 'the age identity is the item password'
    Assert-That (-not $env:BW_SESSION) 'the session does not stay in the environment'
    $calls = Get-Content -LiteralPath (Join-Path $testRoot 'calls.log') -Raw
    Assert-That ($calls -notmatch 'AGE-SECRET-KEY' -and $calls -notmatch 'session-token') 'neither the key nor the session token is passed as an argument' $calls

    # Never a second item of the same name; a longer name that merely contains it does not count.
    Assert-Throws { New-BitwardenAgeKeyItem -Bw $bw -Session $session -Name 'persona-trinity-age-key' -PersonaName 'trinity' -SecretKey $secret } 'already exists' 'an existing item is never duplicated'
    Assert-That ((Find-BitwardenItem -Bw $bw -Session $session -Name 'persona-trinity').Count -eq 0) 'a name that only partly matches is not treated as existing'
    Assert-Throws { New-BitwardenAgeKeyItem -Bw $bw -Session $session -Name 'a/b' -PersonaName 'trinity' -SecretKey $secret } "must not contain '/'" 'item names with a slash are refused'
    Assert-Throws { Find-BitwardenItem -Bw $bw -Session 'wrong' -Name 'x' } 'Could not search' 'a bad session is reported, not treated as an empty vault'

    # A stored value that does not read back is an error.
    $env:FAKE_BW_CORRUPT = '1'
    Assert-Throws { New-BitwardenAgeKeyItem -Bw $bw -Session $session -Name 'persona-oracle-age-key' -PersonaName 'oracle' -SecretKey $secret } 'Could not verify' 'a value that does not read back fails'
    Remove-Item Env:\FAKE_BW_CORRUPT

    Write-Output 'Persona Bitwarden tests passed.'
} finally {
    foreach ($name in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name], 'Process') }
    Remove-Item Env:\FAKE_BW_CORRUPT -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
}
