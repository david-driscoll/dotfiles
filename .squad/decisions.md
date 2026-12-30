# Squad Decisions

## Active Decisions

### 2026-12-30: Support four platforms

**By:** David Driscoll

macOS, Windows, WSL / Linux and Coder workspaces are all fully supported. No change is done until it has been considered for each.

### 2026-12-30: Review risky changes

**By:** David Driscoll

A second member must approve changes to secrets, SOPS recipients, personas, bootstrap and shell startup. Version bumps, app settings and docs go straight through.

### 2026-12-30: Branch and PR, no applying

**By:** David Driscoll

Work in a separate worktree, test, commit and open a PR. David merges. Running `mise bootstrap`, applying dotfiles or macOS defaults on a real machine always needs his yes.

### 2026-12-30: Only Zoe decrypts, on request

**By:** David Driscoll

Zoe may decrypt when David asks for it in that session. Values never go into output, logs, history or decisions.

### 2026-12-30: Issues start only on request

**By:** David Driscoll

The repository is connected and labelled, but nobody starts until David says "Ralph, go" or names an issue.

### 2026-12-30: Models by tier

**By:** David Driscoll

Opus for the Lead / reviewer, Sonnet for the workers, Rai and Fact Checker, Haiku for Ralph and Scribe. Copilot uses the same Claude split; IDs are in `routing.md`.

### 2026-12-30: `.squad/` is public

**By:** Squad setup

Decisions and histories are committed to a public repository. Leave out secret values, employer names, private paths and hostnames.

## Governance

- Record decisions with `squad_decide`; Scribe merges them here
- Document architectural decisions here
- Keep history focused on work, decisions focused on direction
