# Work Routing

How to decide who handles what.

## Routing Table

| Work Type | Route To | Examples |
|-----------|----------|----------|
| Cross-cutting design, review, triage | Mal | Changes across two or more areas, risky-change review, `squad` issues |
| Tools, bootstrap, hooks, CI | Kaylee | `.config/mise/`, `mise.toml`, lockfiles, `install.sh`, `hk.pkl`, `renovate.json`, `.github/workflows/` |
| Personas, secrets, identity | Zoe | `personas/`, `.config/fnox/`, `.sops.yaml`, `.config/mise/backends/`, persona scripts and tasks, `git/`, `ssh/` |
| Shells and OS setup | Wash | `.zshrc`, `.zprofile`, `.bashrc`, `profile*.ps1`, `powershell/`, `setup/`, macOS defaults, `thaw/`, `karabiner/` |
| AI agents and MCP | River | `ai/`, `agents/`, `mcp/`, `.apm/`, APM and MCP scripts and tasks, `.claude/settings.json`, `.squad/` |
| Merging decisions | Scribe | `.squad/decisions/inbox/` |
| Backlog loop | Ralph | "Ralph, go" |
| Responsible-AI review | Rai | "RAI check" |
| Checking claims, challenging plans | Fact Checker | Versions, URLs, tool options, "devil's advocate" |

There is no separate tester. Tests in `tests/` belong to the owner of the code they cover.
Documentation belongs to the owner of the area it describes.

## Review Gate

A second member must APPROVE these before the PR is called ready:

- Secrets, fnox and secret backends
- SOPS recipients and `.sops.yaml`
- Persona files, templates and scripts
- Bootstrap: `install.sh`, `setup/` installers, `bootstrap` tasks and hooks
- Shell startup: `.zshrc`, `.zprofile`, `.bashrc`, `profile*.ps1`, `powershell/`

Who reviews:

- Mal reviews by default.
- When another member changes one of Zoe's areas, Zoe reviews it too.
- If Mal wrote or designed the change, the area's owner reviews it instead.
- **No review needed:** version bumps with their lockfile, app settings and documentation, unless they touch a risky area. This is David's standing exception to Squad's default of reviewing every code change.
- Other code changes: the owner runs the tests, and the coordinator asks for a review when the change crosses areas or behaves differently per platform.
- After a REJECT, a different member makes the revision.

## Issue Routing

| Label | Action | Who |
|-------|--------|-----|
| `squad` | Triage: analyze the issue, assign a `squad:{member}` label | Mal |
| `squad:{name}` | Queue for that member | Named member |

A label only sorts the queue. Work starts when David says "Ralph, go" or names an issue.

## Models

Charters name a model tier. Each agent tool resolves it its own way:

- **`opus`:** Mal. Copilot ID `claude-opus-5.5`.
- **`sonnet`:** Kaylee, Zoe, Wash, River, Rai, Fact Checker. Copilot ID `claude-sonnet-5.5`.
- **`haiku`:** Scribe, Ralph. Copilot ID `claude-haiku-5.5`.

Claude Code takes the tier name as it is. On Copilot, pass the full ID above, not the bare tier. If it is unavailable, use the newest Claude model of the same tier and say so.

## Rules

1. **Four platforms.** Work is not done until macOS, Windows, WSL / Linux and Coder have been considered. The PR says what was tested where.
2. **Branch and PR.** Work in a separate worktree, test, commit and open a PR. David merges.
3. **Nothing touches the real machine without David's yes:** `mise bootstrap`, `mise dot apply`, `persona:apply`, macOS defaults.
4. **Only Zoe decrypts,** and only when David asks in the current session. Values never go into output, logs, histories or decisions.
5. **Quick facts:** the coordinator answers directly.
6. **When two members could handle it,** pick the one whose area is the main concern.
7. **"Team, ..."** fans out to all relevant members in parallel.
8. **Scribe** runs in the background only when there are accepted decisions to merge.
