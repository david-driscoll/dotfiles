#!/usr/bin/env pwsh
#MISE description="Create the 1MCP hub's admin account if it has none (random password, kept in fnox as HUB_ADMIN_PASSWORD)"

# Persona apply and mcp:apply already do this; run it by hand to retry.
# The account is for the Admin Console (http://127.0.0.1:3050/admin) and
# `1mcp mcp restart`. Read the password with: fnox get HUB_ADMIN_PASSWORD

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')
. (Join-Path $PSScriptRoot '../../scripts/1mcp.ps1')

$directory = Get-OneMcpConfigDirectory -HomeDir $HOME
$executable = Get-OneMcpExecutable
if (-not $executable) { throw 'The 1mcp binary is not installed; run mise install.' }
$state = Read-OneMcpJsonFile -Path (Join-Path $directory 'dotfiles-state.json')
if (-not $state) { throw 'The hub is not set up; apply a persona with mise bootstrap.' }
Update-OneMcpAdmin -Executable $executable -Directory $directory -Name ([string]$state.persona)
