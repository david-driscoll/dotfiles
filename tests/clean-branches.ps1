#!/usr/bin/env pwsh
# Runs `mise run dotfiles:clean-branches` against throwaway repositories, with a
# fake `gh`. No real repository or GitHub call is involved.

$ErrorActionPreference = 'Stop'
$task = Join-Path $PSScriptRoot '../.config/mise/tasks/dotfiles/clean-branches.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "clean-branches-$([guid]::NewGuid().ToString('N'))"
$origin = Join-Path $root 'origin.git'
$work = Join-Path $root 'work'

function Invoke-TestGit { & git -C $work -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null @args *> $null; if ($LASTEXITCODE -ne 0) { throw "git $args failed" } }
function Add-Commit([string]$File, [string]$Text) { Set-Content (Join-Path $work $File) $Text; Invoke-TestGit add $File; Invoke-TestGit commit -m $File }
function New-Branch([string]$Name, [string]$File) { Invoke-TestGit switch -c $Name master; Add-Commit $File $Name; Invoke-TestGit switch master }
function Get-Branches { @(& git -C $work for-each-ref refs/heads '--format=%(refname:lstrip=2)') }
function Assert-Branches([string[]]$Expected, [string]$Because) {
    $actual = Get-Branches
    if (Compare-Object $Expected $actual) { throw "${Because}: expected [$Expected], found [$actual]" }
}

# Stands in for GitHub: only the archive knows the squash-merged commit and the
# one pushed straight to its master, and one branch belongs to a pull request that is still open.
function gh {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'auth') { return }
    if ($args[1] -eq "repos/someone/dotfiles-old/commits/$global:squashed/pulls") { return '[{"number":7,"merged_at":"2026-01-01T00:00:00Z","base":{"ref":"master"}}]' }
    if ($args[1] -eq "repos/someone/dotfiles/commits/$global:open/pulls") { return '[{"number":8,"merged_at":null,"base":{"ref":"master"}}]' }
    if ($args[1] -eq "repos/someone/dotfiles-old/commits/$global:pushed/pulls") { return '[]' }
    if ($args[1] -eq "repos/someone/dotfiles-old/compare/master...$global:pushed") { return '0' }
    if ($args[1] -like 'repos/someone/dotfiles-old/compare/*') { return '1' }
    $global:LASTEXITCODE = 1
}

try {
    New-Item -ItemType Directory $root | Out-Null
    & git init --quiet --bare --initial-branch=master $origin
    & git init --quiet --initial-branch=master $work
    # A github.com URL that git rewrites to the local directory.
    Invoke-TestGit config "url.$origin.insteadOf" 'https://github.com/someone/dotfiles.git'
    Invoke-TestGit remote add origin 'https://github.com/someone/dotfiles.git'
    Add-Commit base base
    New-Branch 'merged' a
    Invoke-TestGit merge --no-ff -m merge merged
    New-Branch 'same-content' b
    Set-Content (Join-Path $work 'b') 'same-content'
    Invoke-TestGit add b
    Invoke-TestGit commit -m 'the same change, committed separately'
    New-Branch 'squashed' c
    New-Branch 'pushed' f
    New-Branch 'open-pr' d
    New-Branch 'unmerged' e
    Invoke-TestGit branch 'in-worktree' master
    Invoke-TestGit worktree add (Join-Path $root 'wt') in-worktree
    Invoke-TestGit push origin master
    $global:squashed = & git -C $work rev-parse squashed
    $global:pushed = & git -C $work rev-parse pushed
    $global:open = & git -C $work rev-parse open-pr
    $unmergedTip = & git -C $work rev-parse unmerged
    $all = 'in-worktree', 'master', 'merged', 'open-pr', 'pushed', 'same-content', 'squashed', 'unmerged'

    & $task -Repo $work -WhatIf | Out-Null
    Assert-Branches $all '-WhatIf deleted something'
    if (Test-Path (Join-Path $work '.git/branch-backups')) { throw '-WhatIf wrote a backup.' }

    $output = (& $task -Repo $work) -join "`n"
    foreach ($expected in 'merged (in master)', 'same-content (adds nothing to master)', 'squashed (merged in someone/dotfiles-old#7)', 'pushed (in master of someone/dotfiles-old)') {
        if (-not $output.Contains("Deleted $expected")) { throw "Missing '$expected' in: $output" }
    }
    Assert-Branches 'in-worktree', 'master', 'open-pr', 'unmerged' 'Default run'

    & $task -Repo $work -IncludeUnmerged | Out-Null
    Assert-Branches 'in-worktree', 'master' '-IncludeUnmerged'

    $bundle = Get-ChildItem (Join-Path $work '.git/branch-backups') -Filter *.bundle | Sort-Object Name | Select-Object -Last 1
    Invoke-TestGit fetch $bundle.FullName 'refs/heads/unmerged:refs/heads/unmerged'
    if ((& git -C $work rev-parse unmerged) -ne $unmergedTip) { throw 'The backup did not restore the branch.' }
    Write-Output 'Branch cleanup tests passed.'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
