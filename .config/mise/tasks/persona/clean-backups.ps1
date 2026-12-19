#!/usr/bin/env pwsh
#MISE raw=true
#MISE description="Delete the *.persona-backup-<id> files that persona:apply and apm:configure-persona leave behind (-WhatIf only lists them)"

# persona:apply and apm:configure-persona copy every file they are about to
# replace to `<file>.persona-backup-<32 hex digits>`, next to the original, and
# nothing ever removes those copies. This deletes them for good (they are not
# moved to the Trash), so run it with -WhatIf first if a backup may still
# hold something you want: after a persona switch, the previous persona's fnox
# root lives only in ~/.config/fnox/config.toml.persona-backup-<id>.
#
# Only the directories those two scripts write backups into are looked at, and
# not their subdirectories, so nothing else named like a backup is touched.
#
#   mise run persona:clean-backups -- -WhatIf   # list what would be deleted
#   mise run persona:clean-backups              # delete

[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')

# Same path rules as persona-apply.ps1 and persona:status.
$isSyntheticHome = [bool]$env:PERSONA_HOME
$homeDir = if ($isSyntheticHome) { $env:PERSONA_HOME } else { $HOME }
$miseConfigDir = if ($env:MISE_CONFIG_DIR) { $env:MISE_CONFIG_DIR } else { Join-Path $homeDir '.config/mise' }
$fnoxConfigDir = if ($env:FNOX_CONFIG_DIR -and -not $env:FNOX_CONFIG_DIR.StartsWith('~')) {
    $env:FNOX_CONFIG_DIR
} else {
    Join-Path $homeDir '.config/fnox'
}
$platform = if ($IsWindows) { 'windows' } elseif ($IsMacOS) { 'macos' } else { 'linux' }
$onePasswordAgentConfig = Get-OnePasswordAgentConfigPath -Platform $platform -HomeDir $homeDir -IsSyntheticHome $isSyntheticHome

$backupDirs = @(
    $homeDir                                        # .gitconfig.machine
    (Join-Path $homeDir '.ssh')                     # allowed_signers, authorized_keys, config.persona
    (Split-Path -Parent $onePasswordAgentConfig)    # agent.toml
    $fnoxConfigDir                                  # config.toml, config.global.toml, *.local.toml
    $miseConfigDir                                  # miserc.local.toml
    (Join-Path $miseConfigDir 'conf.d/persona')     # mise.local.toml, persona.local.toml
    (Join-Path $homeDir '.apm')                     # apm.yml
)
$backupName = '\.persona-backup-[0-9a-f]{32}$'

$backups = @(
    foreach ($dir in $backupDirs) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $dir -Filter '*.persona-backup-*' -File -Force | Where-Object { $_.Name -match $backupName }
    }
) | Sort-Object -Property FullName -Unique

if ($backups.Count -eq 0) {
    Write-Output '[persona:clean-backups] No persona backups found.'
    return
}

$deleted = 0
foreach ($backup in $backups) {
    $target = '{0} ({1:yyyy-MM-dd})' -f $backup.FullName, $backup.LastWriteTime
    if ($PSCmdlet.ShouldProcess($target, 'Delete persona backup')) {
        Remove-Item -LiteralPath $backup.FullName -Force
        Write-Output "[persona:clean-backups] Deleted $($backup.FullName)"
        $deleted++
    }
}
Write-Output ("[persona:clean-backups] Deleted {0} of {1} persona backup(s)." -f $deleted, $backups.Count)
