if ((Test-Path -LiteralPath '/proc/version') -and ((Get-Content -LiteralPath '/proc/version' -Raw) -match 'microsoft')) {
    $env:WINDOWS_USER = (& /mnt/c/Windows/System32/cmd.exe /c 'echo %USERNAME%' 2>$null | Out-String).Trim()

    $wslRelayEnabled = ($env:PERSONA_WSL_SSH_RELAY -eq '1')
    if (-not $env:PERSONA_WSL_SSH_RELAY -and (Get-Command mise -ErrorAction SilentlyContinue)) {
        $miseEnv = & mise env --json 2>$null
        if ($LASTEXITCODE -eq 0) {
            $miseValues = ($miseEnv -join "`n") | ConvertFrom-Json
            if ($miseValues.PERSONA_WSL_SSH_RELAY -eq '1') {
                $env:PERSONA_WSL_SSH_RELAY = '1'
                $env:SSH_AUTH_SOCK = $miseValues.SSH_AUTH_SOCK
                $wslRelayEnabled = $true
            }
        } else {
            Write-Warning 'Could not load the mise environment for the WSL SSH relay.'
        }
    }

    if ($wslRelayEnabled) {
        if (-not $env:SSH_AUTH_SOCK) {
            $env:SSH_AUTH_SOCK = Join-Path $HOME '.ssh/agent.sock'
        }
        $relayRunning = Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandLine -and $_.CommandLine.Contains('npiperelay.exe -ei -s //./pipe/openssh-ssh-agent')
        }
        if (-not $relayRunning) {
            & bash (Join-Path $HOME '.wslrc')
        }
    }
}
