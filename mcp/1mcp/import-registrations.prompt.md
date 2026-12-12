# Prompt: bring MCP servers from agent harnesses into the 1MCP hub

Paste everything below the line into an agent session started in the main
dotfiles checkout on a machine whose harnesses register MCP servers the hub
does not have yet. Run it before
[`cleanup-registrations.prompt.md`](cleanup-registrations.prompt.md), which
removes the direct registrations afterwards.

---

I run every MCP server I configure myself behind one 1MCP hub (see
`mcp/README.md`). This machine's agent harnesses register some servers the hub
does not have. Find them and propose where each belongs in the hub's
inventory, then add the ones I approve.

## Find what is registered

1. Read the hub's current inventory: `mcp/1mcp/base.mcp.json` (shared),
   `personas/<name>.mcp.json` for the active persona (`mise vars persona`),
   and, if the hub is set up here, `1mcp inspect --format text` and
   `~/.config/1mcp/local.<name>.mcp.json` (`%APPDATA%\1mcp` on Windows).
2. Read every place a harness registers MCP servers. Check at least these,
   and search for others:
   - Claude Code: `~/.claude.json` (top-level `mcpServers` and each
     `projects.*.mcpServers`), `~/.claude/settings.json`, and `.mcp.json` in
     projects I work in
   - Codex: `~/.codex/config.toml` (`[mcp_servers.*]`)
   - GitHub Copilot CLI: `~/.copilot/mcp-config.json`
   - Copilot in JetBrains: `~/.config/github-copilot/intellij/mcp.json`
   - Cursor: `~/.cursor/mcp.json`
   - Gemini CLI: `~/.gemini/settings.json`
   - opencode: `~/.config/opencode/opencode.json`
   - Claude Desktop: `~/Library/Application Support/Claude/claude_desktop_config.json`
   - VS Code and VS Code Insiders user `mcp.json`, if present
   - On Windows, the same files under `%USERPROFILE%` and `%APPDATA%`
3. Treat two registrations as the same server when they run the same command
   or point at the same URL, whatever they are called. A server already in
   the hub under another name is not new.

## Leave these out

- Anything an application owns: `integratedBrowser`, `yab-browser`,
  `computer-use`, `node_repl`, Claude connectors and plugin servers
  (`plugin:*`), browser-extension bridges, Claude Desktop built-ins and
  extensions.
- Servers that need an interactive OAuth sign-in in the client. List them
  separately; the hub may not be able to hold their session.
- Servers I removed from the inventory on purpose. Check
  `git log -p -- mcp/1mcp/base.mcp.json personas/*.mcp.json` for removals and
  flag a match instead of proposing it again.

## Propose before writing

Show me one table and wait for my go-ahead: server, where it was found, what
it runs (command and package, or URL host; no credentials), the layer you
recommend, tags, and anything it needs. Choose the layer like this:

- **Shared** (`mcp/1mcp/base.mcp.json`): useful to every persona and nothing
  about it is private.
- **Persona** (`personas/<name>.mcp.json`): only this persona uses it. The
  file is committed in plaintext, so its name and URL become public.
- **Machine** (not in the repository): specific to this machine, or something
  I would rather not publish. Add it to the running hub with
  `1mcp mcp add`; the next apply keeps it in `local.<name>.mcp.json`.
- **Template** (`mcpTemplates` in the shared file): it has to run inside a
  particular project directory, like `mise mcp`. Use `{{project.path}}` as
  `cwd`.

If you cannot tell, say **unsure** and ask.

## How to write an entry

Follow the entries already in the file you are adding to.

- Pin npm packages as `name@version` (look up the current version; do not
  copy `@latest` or an unpinned name). Renovate bumps them.
- Give every server tags. Reuse the existing ones (`docs`, `search`,
  `dotnet`, `vcs`, `github`, `k8s`, `infra`, `browser`, `packages`, `build`,
  `project`), and add `write` to anything that can change a system. If a new
  tag is needed, say which presets in `mcp/1mcp/presets.json` should pick it
  up.
- Stateless stdio servers get
  `"sleep": { "enabled": true, "idleTimeoutMs": 300000 }`. Servers that hold
  state between calls, and templates, do not.
- **No secret goes in any inventory file.** Where a registration has a
  credential in `env`, `headers` or its URL, write `${NAME}` there instead and
  tell me which fnox secret has to exist. Check whether fnox already has it
  with `fnox list` (names only). If it does not, tell me the command to store
  it; never move the value yourself.
- Never print, quote, log or copy a credential value from any harness file.
  Refer to servers and secrets by name only.

## Apply and check

1. Run `pwsh -NoProfile -File tests/1mcp-hub.ps1`. It validates the committed
   inventories, including the rule against literal credentials and that
   every preset uses tags that exist.
2. If the hub is set up on this machine, run `mise run mcp:apply`, then
   `mise run mcp:status` and `1mcp inspect --format text`. Report each new
   server as connected, disabled (which secret is missing) or failed (the
   relevant line from `~/.config/1mcp/logs/server.log`, with no credentials).
3. Do not commit or push, and do not edit any harness file; removing the old
   registrations is the cleanup prompt's job.

## When done

Report: what was added to which layer, what was left out and why, which fnox
secrets I still have to store, the state of each new server in the hub, and
the repository changes waiting in the working tree.
