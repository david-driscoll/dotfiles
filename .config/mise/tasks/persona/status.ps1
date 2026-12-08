#!/usr/bin/env pwsh
#MISE description="Show the active persona, secret backend, SSH agent, and generated file state"

$ErrorActionPreference = 'Stop'

$homeDir = if ($env:PERSONA_HOME) { $env:PERSONA_HOME } else { $HOME }
$miseConfigDir = if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $homeDir '.config/mise' }
$fnoxConfigDir = if ($env:FNOX_CONFIG_DIR -and -not $env:FNOX_CONFIG_DIR.StartsWith('~')) {
    $env:FNOX_CONFIG_DIR
} else {
    Join-Path $homeDir '.config/fnox'
}

$activePersona = if ($env:DOTFILES_ACTIVE_PERSONA) { $env:DOTFILES_ACTIVE_PERSONA } elseif ($env:PERSONA) { $env:PERSONA } else { '(none)' }
Write-Output ("PERSONA:               {0}" -f $activePersona)
Write-Output ("PERSONA_BACKEND:       {0}" -f $(if ($env:PERSONA_BACKEND) { $env:PERSONA_BACKEND } else { '(none)' }))
Write-Output ("fnox --global target:  {0}" -f (Join-Path $fnoxConfigDir 'config.toml'))
Write-Output ("SSH_AUTH_SOCK:         {0}" -f $(if ($env:SSH_AUTH_SOCK) { $env:SSH_AUTH_SOCK } else { '(unset / native ssh-agent)' }))
Write-Output ("PERSONA_WSL_SSH_RELAY: {0}" -f $(if ($env:PERSONA_WSL_SSH_RELAY) { $env:PERSONA_WSL_SSH_RELAY } else { '(unset)' }))

$paths = [ordered]@{
    '~/.gitconfig.machine'                = Join-Path $homeDir '.gitconfig.machine'
    '~/.ssh/allowed_signers'              = Join-Path $homeDir '.ssh/allowed_signers'
    '~/.ssh/authorized_keys'              = Join-Path $homeDir '.ssh/authorized_keys'
    '~/.ssh/config.persona'               = Join-Path $homeDir '.ssh/config.persona'
    '~/.config/fnox/config.toml'          = Join-Path $fnoxConfigDir 'config.toml'
    '~/.config/fnox/config.global.toml'   = Join-Path $fnoxConfigDir 'config.global.toml'
    '~/.config/fnox/config.local.toml'    = Join-Path $fnoxConfigDir 'config.local.toml'
    '~/.config/fnox/providers.local.toml' = Join-Path $fnoxConfigDir 'providers.local.toml'
    '~/.config/fnox/backend.local.toml'   = Join-Path $fnoxConfigDir 'backend.local.toml'
    '~/.apm/apm.yml'                      = Join-Path $homeDir '.apm/apm.yml'
    '~/.config/apm/persona.apm.yml'       = Join-Path $homeDir '.config/apm/persona.apm.yml'
    '~/.config/1mcp/mcp.json'             = Join-Path $homeDir '.config/1mcp/mcp.json'
    '~/.config/1mcp/compose.yaml'         = Join-Path $homeDir '.config/1mcp/compose.yaml'
    '~/.config/mise/conf.d/persona/mise.local.toml' = Join-Path $miseConfigDir 'conf.d/persona/mise.local.toml'
    '~/.config/mise/miserc.local.toml'    = Join-Path $miseConfigDir 'miserc.local.toml'
}
foreach ($entry in $paths.GetEnumerator()) {
    $state = if (Test-Path -LiteralPath $entry.Value) { 'present' } else { 'absent' }
    if ($state -eq 'present' -and $entry.Key -eq '~/.config/fnox/config.toml') {
        $state = if ((Get-Item -LiteralPath $entry.Value -Force).LinkType) { 'WARNING: linked write target' } else { 'machine-local file' }
    }
    if ($state -eq 'present' -and $entry.Key -in @('~/.config/fnox/config.local.toml', '~/.config/fnox/config.global.toml', '~/.config/fnox/backend.local.toml')) {
        $state = if ((Get-Item -LiteralPath $entry.Value -Force).LinkType -eq 'SymbolicLink') { 'symlink' } else { 'present (not a symlink)' }
    }
    if ($state -eq 'present' -and $entry.Key -eq '~/.apm/apm.yml') {
        $state = if ((Get-Item -LiteralPath $entry.Value -Force).LinkType) { 'WARNING: symlink (apm compile -g rejects it)' } else { 'copy' }
    }
    Write-Output ("{0,-38} {1}" -f $entry.Key, $state)
}
