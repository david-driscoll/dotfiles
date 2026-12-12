#!/usr/bin/env pwsh
#MISE description="Show the 1MCP hub: runtime state, servers, and edits made on this machine"

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')
. (Join-Path $PSScriptRoot '../../scripts/1mcp.ps1')

$directory = Get-OneMcpConfigDirectory -HomeDir $HOME
$status = Get-OneMcpStatus -Directory $directory
Write-Output ("Config directory: {0}" -f $directory)
if (-not $status.Managed) {
    Write-Output 'Hub:              not set up (apply a persona with mise bootstrap)'
    exit 0
}
Write-Output ("Persona:          {0}" -f $status.Persona)
Write-Output ("Servers:          {0}" -f ($status.Servers -join ', '))
Write-Output ("Templates:        {0}" -f ($status.Templates -join ', '))
Write-Output ("Machine-local:    {0}" -f $(if ($status.Local) { $status.Local -join ', ' } else { '(none)' }))
Write-Output ("Edited since the last apply (kept by the next one): {0}" -f $(if ($status.Pending) { $status.Pending -join ', ' } else { '(none)' }))
if ($status.Removed) {
    Write-Output ("Deleted on the hub (the next apply restores them): {0}" -f ($status.Removed -join ', '))
}
$executable = Get-OneMcpExecutable
if (-not $executable) {
    Write-Output 'Runtime:          the 1mcp binary is not installed (mise install)'
    exit 0
}
Write-Output ''
$null = Invoke-OneMcp -Executable $executable -Directory $directory -ArgumentList @('serve', '--status')
