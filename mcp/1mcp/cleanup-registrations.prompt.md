# Prompt: remove MCP registrations the 1MCP hub replaces

Paste everything below the line into an agent session started in the main
dotfiles checkout, once per machine, after the hub is running there.
To bring servers the hub lacks into it first, use
[`import-registrations.prompt.md`](import-registrations.prompt.md).

---

Every MCP server I configure myself now runs behind one 1MCP hub at
`http://127.0.0.1:3050/mcp` (see `mcp/README.md`). My agent harnesses still
register those servers directly, so each backend runs twice. Remove the direct
registrations that the hub replaces, on this machine, across every harness.

## Before changing anything

1. Confirm the hub is up: `1mcp serve --status` must report ready. If it is
   not, stop and tell me; do not remove anything.
2. Get the hub's server list with `1mcp inspect --format text`. Note which
   servers are **connected** and which are disabled or not available. That
   list, not this prompt, decides what the hub replaces.
3. Find every place a harness registers MCP servers. Check at least these,
   and search for others I may have forgotten:
   - Claude Code: `~/.claude.json` (top-level `mcpServers` and each
     `projects.*.mcpServers`), `~/.claude/settings.json`
   - Codex: `~/.codex/config.toml` (`[mcp_servers.*]`)
   - GitHub Copilot CLI: `~/.copilot/mcp-config.json`
   - Copilot in JetBrains: `~/.config/github-copilot/intellij/mcp.json`
   - Cursor: `~/.cursor/mcp.json`
   - Gemini CLI: `~/.gemini/settings.json`
   - opencode: `~/.config/opencode/opencode.json`
   - Claude Desktop: `~/Library/Application Support/Claude/claude_desktop_config.json`
   - VS Code and VS Code Insiders user `mcp.json`, if present
   - On Windows, the same files under `%USERPROFILE%` and `%APPDATA%`
4. For each file, work out whether it is written by hand or generated. Files
   that are symlinks into this repository, or that APM writes from a manifest
   (`ai/apm.yml`, `agents/apm.yml`, `.apm/apm.yml`, `personas/<name>.apm.yaml`),
   must be fixed at the source or the registrations come back at the next
   `mise bootstrap`. The persona manifests are SOPS-encrypted: edit them with
   `sops`, never by decrypting to disk.
5. Show me one table before writing: file, server name, and one of
   **remove**, **keep**, or **unsure**, with a short reason. Then wait for my
   go-ahead.

## What to remove and what to keep

Remove a registration only when the hub has a **connected** server that does
the same job (same command or same URL, whatever the registration is called).

Keep, and say why:

- Anything the hub lists as disabled or failed. At the time of writing that
  includes `context7`, until its key resolves in fnox.
- Anything not in the hub at all, such as `mermaid` (it needs an OAuth
  sign-in).
- Anything an application owns: `integratedBrowser`, `yab-browser`,
  `computer-use`, `node_repl`, Claude connectors and plugin servers
  (`plugin:*`), browser-extension bridges, and Claude Desktop built-ins or
  extensions.
- Anything you cannot match with confidence. Mark it **unsure** and ask.

## What each harness gets instead

- **Claude Code and Codex**: no hub registration. They use CLI mode
  (`1mcp inspect`, `1mcp run`). If `mise run mcp:cli-setup` has not been run
  on this machine, tell me; do not run it yourself, because it writes hooks
  and skills into `~/.claude` and `~/.codex`.
- **Every other harness**: one HTTP entry named `1mcp` pointing at
  `http://127.0.0.1:3050/mcp?preset=<name>`, using the preset for that client
  from `mcp/1mcp/presets.json` (`claude-desktop`, `vscode`, `cursor`,
  `copilot`). Where no preset fits, use the URL without `?preset=` and tell
  me. Use that harness's own syntax for an HTTP server; Claude Desktop only
  takes remote servers through its own connector settings, so for it just
  remove the duplicates and tell me what to add by hand.

## Rules

- Back up each file beside itself as `<name>.pre-1mcp-<date>` before the first
  edit, and tell me where the backups are.
- Change only MCP registrations. Leave every other setting, and the order and
  formatting of the rest of the file, alone.
- These files hold tokens and API keys. Never print, quote, log or copy a
  value from `env`, `headers`, a URL query string, or an `args` entry that
  looks like a credential. Refer to servers by name only.
- Do not stop, restart or reconfigure the hub, and do not touch
  `~/.config/1mcp`.
- Do not commit or push. Leave repository changes in the working tree and
  list them.

## When done

Report: what was removed from which file, what was kept and why, which
sources in the repository were changed so the registrations stay gone, where
the backups are, and anything I have to do by hand (restart a harness, add a
connector, run `mise run mcp:cli-setup`).
