if ((Test-Path -LiteralPath '/proc/version') -and ((Get-Content -LiteralPath '/proc/version' -Raw) -match 'microsoft')) {
    $env:WINDOWS_USER = (& /mnt/c/Windows/System32/cmd.exe /c 'echo %USERNAME%' 2>$null | Out-String).Trim()

    $wslRelayEnabled = ($env:PERSONA_WSL_SSH_RELAY -eq '1')
    if (-not $wslRelayEnabled) {
        $miseConfigDir = if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $HOME '.config/mise' }
        $personaConf = Join-Path $miseConfigDir 'conf.d/persona.local.toml'
        if ((Test-Path -LiteralPath $personaConf) -and ((Get-Content -LiteralPath $personaConf -Raw) -match '(?m)^\s*PERSONA_WSL_SSH_RELAY\s*=\s*"1"')) {
            $env:PERSONA_WSL_SSH_RELAY = '1'
            $wslRelayEnabled = $true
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
