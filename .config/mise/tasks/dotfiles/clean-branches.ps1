#!/usr/bin/env pwsh
#MISE description="Delete local dotfiles branches whose work is already merged (-WhatIf only lists them, -IncludeUnmerged deletes the rest too)"

# A branch counts as merged when one of these holds:
#   - its tip is in the default branch
#   - merging it into the default branch would change nothing
#   - GitHub says its tip belongs to a merged pull request (squash merges), or is
#     in the default branch there
# The GitHub check also asks <repo>-old, the private archive left by the history
# rewrite of 2026-12-30, because branches from before it share no recent commits
# with today's default branch. It is skipped when gh is missing or signed out.
#
# Branches checked out in a worktree are never deleted. Every deleted branch is
# saved first, under .git/branch-backups.

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Repo,
    [switch]$IncludeUnmerged
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

if (-not $Repo) {
    $Repo = if ($env:PERSONA_DOTFILES_DIR) { $env:PERSONA_DOTFILES_DIR } else { Join-Path $HOME 'dotfiles' }
}

function Invoke-Git {
    $output = & git -C $Repo @args 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed: $($output -join [Environment]::NewLine)" }
    $output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }
}

function Test-Git {
    & git -C $Repo @args *> $null
    $LASTEXITCODE -eq 0
}

Invoke-Git fetch --quiet --prune origin | Out-Null

$main = & git -C $Repo symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>$null
if (-not $main) { $main = 'origin/master' }
$mainName = $main -replace '^origin/', ''
$mainTree = Invoke-Git rev-parse "$main^{tree}"

$githubRepos = @()
$originUrl = Invoke-Git config --get remote.origin.url
if ($originUrl -match 'github\.com[:/](?<slug>[^/]+/[^/]+?)(\.git)?/?$') {
    $slug = $Matches.slug
    if ((Get-Command gh -ErrorAction SilentlyContinue) -and $(& gh auth status --hostname github.com *> $null; $LASTEXITCODE -eq 0)) {
        $githubRepos = @($slug, "$slug-old")
    } else {
        Write-Warning 'gh is missing or signed out, so squash-merged branches are listed as unmerged.'
    }
}

function Get-MergedReason([string]$Commit) {
    if (Test-Git merge-base --is-ancestor $Commit $main) { return "in $mainName" }

    $mergedTree = @(& git -C $Repo merge-tree --write-tree $main $Commit 2>$null)
    if ($LASTEXITCODE -eq 0 -and $mergedTree[0] -eq $mainTree) { return "adds nothing to $mainName" }

    foreach ($githubRepo in $githubRepos) {
        $json = & gh api "repos/$githubRepo/commits/$Commit/pulls" 2>$null
        if ($LASTEXITCODE -ne 0) { continue }
        $pull = ($json | ConvertFrom-Json) |
            Where-Object { $_.merged_at -and $_.base.ref -eq $mainName } |
            Select-Object -First 1
        if ($pull) { return "merged in $githubRepo#$($pull.number)" }

        $ahead = & gh api "repos/$githubRepo/compare/$mainName...$Commit" --jq .ahead_by 2>$null
        if ($LASTEXITCODE -eq 0 -and $ahead -eq '0') { return "in $mainName of $githubRepo" }
    }
}

$inWorktree = @(Invoke-Git worktree list --porcelain |
        Where-Object { $_ -like 'branch refs/heads/*' } |
        ForEach-Object { $_.Substring('branch refs/heads/'.Length) })

$delete = [System.Collections.Generic.List[object]]::new()
$keep = [System.Collections.Generic.List[object]]::new()
foreach ($line in @(Invoke-Git for-each-ref refs/heads '--format=%(objectname) %(refname:lstrip=2)')) {
    $commit, $name = $line -split ' ', 2
    if ($name -eq $mainName) { continue }
    $reason = Get-MergedReason $commit
    $branch = [pscustomobject]@{ Name = $name; Commit = $commit; Reason = if ($reason) { $reason } else { 'NOT MERGED' } }
    if ($name -in $inWorktree) {
        $branch.Reason += ', checked out in a worktree'
        $keep.Add($branch)
    } elseif ($reason -or $IncludeUnmerged) {
        $delete.Add($branch)
    } else {
        $keep.Add($branch)
    }
}

if ($delete.Count -gt 0 -and -not $WhatIfPreference) {
    $backupDir = Join-Path (Invoke-Git rev-parse --path-format=absolute --git-common-dir) 'branch-backups'
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    $backup = Join-Path $backupDir (Get-Date -Format 'yyyyMMdd-HHmmss-fff')
    $delete | ForEach-Object { "$($_.Commit) $($_.Name)" } | Set-Content -LiteralPath "$backup.txt"

    # A bundle of commits the default branch already has would be empty, which git refuses.
    $refs = @($delete | Where-Object { -not (Test-Git merge-base --is-ancestor $_.Commit $main) } |
            ForEach-Object { "refs/heads/$($_.Name)" })
    if ($refs.Count -gt 0) { Invoke-Git bundle create --quiet "$backup.bundle" @refs --not $main | Out-Null }
    Write-Output "Backup: $backup.txt$(if ($refs.Count -gt 0) { ' and .bundle' })"
}

$deleted = 0
foreach ($branch in $delete) {
    if ($PSCmdlet.ShouldProcess("$($branch.Name) ($($branch.Reason))", 'Delete branch')) {
        Invoke-Git branch --delete --force --quiet '--' $branch.Name | Out-Null
        Write-Output "Deleted $($branch.Name) ($($branch.Reason))"
        $deleted++
    }
}
foreach ($branch in $keep) { Write-Output "Kept    $($branch.Name) ($($branch.Reason))" }

Write-Output "$deleted deleted, $($keep.Count) kept."
if (@($keep | Where-Object Reason -Like 'NOT MERGED*').Count -gt 0) {
    Write-Output 'Do not push kept branches made before 2026-12-30: they carry the old history.'
}
