#!/usr/bin/env pwsh
#MISE description="Install 1MCP's CLI-mode hooks and skills for Claude Code and Codex (writes under ~/.claude and ~/.codex)"

# CLI mode keeps the hub's tools out of a coding agent's context: the agent
# finds them with `1mcp inspect` and calls them with `1mcp run`. It is also the
# only way the project-scoped template servers (mise, aspire, agentic-workflows)
# learn which project they are for. Run once per machine, and again after a
# 1MCP upgrade.

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../scripts/helpers.ps1')
. (Join-Path $PSScriptRoot '../../scripts/1mcp.ps1')

$executable = Get-OneMcpExecutable
if (-not $executable) { throw 'The 1mcp binary is not installed; run mise install.' }
$code = Invoke-OneMcp -Executable $executable -Directory (Get-OneMcpConfigDirectory -HomeDir $HOME) -ArgumentList @('cli-setup', '--scope', 'global')
exit $code
