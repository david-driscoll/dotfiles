# MCP servers

Every MCP server this setup configures runs behind one **1MCP hub**: a native
[1MCP](https://docs.1mcp.app/) process on `127.0.0.1:3050`. Clients register
the hub, never the individual servers, so a server is added, changed or removed
in one place. Servers an application owns itself (Claude connectors and
plugins, browser-extension bridges, Claude Desktop built-ins) stay with that
application.

The older Docker MCP Gateway baseline is still here, unused by default; see
[Docker MCP Gateway baseline](#docker-mcp-gateway-baseline) below.

## Where a server is defined

The hub's `mcp.json` is rendered from three layers. A later layer replaces a
whole server of the same name.

| Layer | File | Holds |
| --- | --- | --- |
| Shared | [`1mcp/base.mcp.json`](1mcp/base.mcp.json) | Servers every persona gets. Plaintext, so no secrets. |
| Persona | `personas/<name>.mcp.json` | Servers only that persona gets. Plaintext, so no secrets. Optional. |
| Machine | `<config dir>/local.<name>.mcp.json` | Changes made on this machine. Never in the repository. |

The config directory is `~/.config/1mcp` (`%APPDATA%\1mcp` on Windows), 1MCP's
default, so the `1mcp` CLI needs no flags.

To add a server for everyone, edit `1mcp/base.mcp.json`. Pin npm packages as
`name@version`; Renovate bumps them. Give it tags, which is how presets choose
it. For one persona only, put it in `personas/<name>.mcp.json` instead.

Both files are committed in plaintext: anyone who can read the repository
sees which servers a persona uses and their URLs. Keep a server you would
rather not publish in the machine layer.

Then apply:

```sh
mise run mcp:apply
```

### Changing the hub while it runs

`1mcp mcp add|enable|disable|remove`, the Admin Console and the management
tools agents see all edit the deployed `mcp.json`, and 1MCP reloads it at once.
The next apply does not discard those edits: any server that differs from the
shared and persona layers is moved to the machine layer first, then rendered
again. `mise run mcp:status` lists what is waiting to be kept.

Two consequences:

- A server you edited on the machine keeps the machine's version, even after
  the repository's definition changes. Delete it from
  `local.<name>.mcp.json` to follow the repository again.
- Deleting a repository-defined server does not stick; the next apply restores
  it and says so. Use `1mcp mcp disable <name>`.

To promote a machine-local server, copy it from `local.<name>.mcp.json` into
the shared or persona file and delete it from the local one.

## Secrets

No inventory file holds a secret. A server refers to one as `${NAME}`, in
`env`, `headers` or its URL. At apply, each name is read with
`fnox get NAME` and written to `<config dir>/.env` (mode 0600), which 1MCP
reads beside `mcp.json`. So the secret has to exist in fnox: the persona's
store (`personas/<name>.fnox.toml`) or the machine's (`fnox set --global`).

- The `.env` file is plaintext on disk for as long as the hub is set up. That
  is the price of a hub that restarts without unlocking a vault.
- If a name cannot be read (vault locked, secret missing), only the servers
  that need it are written disabled, with a warning; the next apply enables
  them.
- Apply refuses a committed inventory with a literal value under a
  credential-looking `env` or header name, or a credential in a URL.
- Names starting `ONE_MCP_`, `FNOX_`, `SOPS_`, `MISE_` or `DOCKER_` are refused.
- stdio servers inherit the hub's environment minus anything that looks like a
  credential (`serverDefaults.envFilter`). A server that needs one names it in
  its own `env`.

## Lifecycle

| When | What happens |
| --- | --- |
| `mise bootstrap` (persona apply) or `mise run mcp:apply` | Render, sync presets, start the hub or replace the running one after in-flight calls drain, and create the admin account if there is none. |
| Login (macOS) | The `1mcp-hub` user service starts the hub if it is not running. 1MCP's own supervisor keeps it up after that. |
| `mise run mcp:status` | Runtime state, servers, machine-local changes. |
| `1mcp serve --stop` | Stop it. |

The hub listens on loopback only and takes no inbound authentication. The
Admin Console (`http://127.0.0.1:3050/admin`) and `1mcp mcp restart` still need
an admin account, so the first apply creates one, named after the persona. Its
password is a random value stored in the machine's fnox config:

```sh
fnox get HUB_ADMIN_PASSWORD
```

Set `HUB_ADMIN_PASSWORD` in fnox before the first apply to choose your own.
`mise run mcp:admin` retries the step. A machine's fnox secrets do not follow
a switch to another persona, while the account stays with the hub; apply then
warns that the password is gone and says how to start over.

Runtime settings live in [`1mcp/config.toml`](1mcp/config.toml) and are read at
start, so they change with an apply, not live. Product telemetry is switched
off.

1MCP itself is the pinned release binary in `.config/mise/config.toml`. The npm
package would not do: `serve --background` relaunches the program it was
started as, which fails through npm's launcher link.

## Connecting clients

**GUI apps** use HTTP with a preset, which is a saved tag filter
([`1mcp/presets.json`](1mcp/presets.json)):

```
http://127.0.0.1:3050/mcp?preset=claude-desktop
```

Presets: `claude-desktop`, `vscode`, `cursor`, `copilot` (one per client) and
`dotnet`, `gitops`, `research` (by task). Without `?preset=` a client sees
everything. Presets are replaced from the repository file at every apply.

**Coding agents** (Claude Code, Codex) use CLI mode, which keeps tool
definitions out of the context window:

```sh
mise run mcp:cli-setup     # once per machine; writes hooks and skills under ~/.claude and ~/.codex
```

The agent then finds tools with `1mcp inspect` and calls them with `1mcp run`.

**Project-scoped servers** (`mise`, `aspire`, `agentic-workflows`) are
templates: one instance per project, started in that project's directory. Only
CLI mode tells the hub which project a session belongs to, so HTTP clients do
not get them.

Agents can see the hub's discovery and management tools (search, enable,
disable, edit, reload) but not install or uninstall.

## Moving a machine over

A machine's harnesses start out registering their servers directly. Two
prompts, each for an agent session in the main checkout, move it to the hub:

1. [`1mcp/import-registrations.prompt.md`](1mcp/import-registrations.prompt.md)
   finds servers the hub does not have yet and adds the ones you approve to
   the right layer.
2. [`1mcp/cleanup-registrations.prompt.md`](1mcp/cleanup-registrations.prompt.md)
   removes the direct registrations the hub now replaces.

## Tests

```sh
pwsh -NoProfile -File tests/1mcp-hub.ps1
```

Runs in a throwaway directory. With `1mcp` installed it also starts a real hub
on port 3987 from the repository inventory, every backend disabled.

## Docker MCP Gateway baseline

This optional Compose baseline runs Docker's MCP Gateway; it does not change
existing MCP registrations or start anything during dotfiles setup. Catalog
servers are launched dynamically by the gateway, not as Compose services.
Neo4j and its existing volumes are outside this baseline.

## Machine-local setup

Install Docker with Compose 2.20.0 or later. Docker Desktop on Windows or
macOS, or a Linux Docker Engine, must provide the Docker API socket at
`/var/run/docker.sock` to the container. A rootless or custom Docker context
may require a machine-local socket override. The socket grants broad Docker
control, effectively host-administrator access in many configurations; use
this only on a trusted daemon and with trusted catalog servers.

Create a separate, untracked Compose file on each machine. For example, if
the machine directory and this dotfiles checkout are siblings:

```yaml
include:
  - ../dotfiles/mcp/compose.yaml
```

Compose resolves the include path relative to the machine file, and paths
inside an included Compose file relative to that included file. Adjust the
path for the actual checkout; on Windows use a valid absolute path or a
relative path when appropriate. Keep machine files, credentials, and local
overrides outside the repository. Compose `include` imports distinct
resources; it does not merge same-named services. Use Compose overrides or
separate projects for customization, not duplicate included service names.

Set `MCP_GATEWAY_SERVERS` to a nonempty comma-separated list of **only**
the Docker catalog server names approved for that machine. There is no
default selection. Set `MCP_GATEWAY_AUTH_TOKEN` to a nonempty, high-entropy
secret before running Compose. The baseline passes only that explicitly
declared environment variable into the gateway. Do not put secret values in
tracked files, commands, shell history, screenshots, or logs.

Use the existing fnox providers and profiles: age-encrypted values for
shared secrets, and the existing machine-local provider for local secrets.
Keep age private keys outside git. Provision and unlock the chosen provider
separately; do not create keys or store plaintext defaults as part of this
setup. Use a narrowly scoped fnox profile to inject the gateway token into
the Compose process. `fnox exec` affects its child process; it does not
automatically configure clients or authenticate catalog servers. Verify
provider availability and required values without displaying them. Gateway
environment values remain inspectable by Docker administrators and are
retained in container configuration for restart.

From the machine directory, with those two variables available:

```sh
docker compose config --no-interpolate --quiet
docker compose up -d
```

The first command validates structure without resolving variables; `up`
also checks that both required variables are set. Do not use plain
`docker compose config` with live secrets: it can print them.
The gateway restarts when Docker restarts, unless explicitly stopped. Docker
Desktop starting at sign-in is a separate machine-level setting. Updating a
secret or selection requires recreating the gateway with Compose; restarting
Docker alone retains the previous container configuration.

The endpoint is `http://127.0.0.1:8932/mcp` using Streamable HTTP and
`Authorization: Bearer <token>`. Loopback limits network exposure but is not
authorization; verify that the deployed gateway rejects an unauthenticated
request and accepts the intended client before using it. Other local users
may be able to reach the port. Protect client configuration containing the
token and never place it in this repository. Port 8932 is distinct from the
existing pilot. For another conflict, use a second machine-local Compose file
with `-f` and replace the `gateway` ports with `!override`, keeping the host
binding on loopback. `!override` requires Compose 2.24.4 or later. Specify
both `-f` files for all lifecycle commands; do not redefine `gateway` directly
in the including file.

## Selection, secrets, and clients

The gateway's `--servers` selection applies to **all** clients of that
gateway. A client-side tool filter is not a security boundary. Do not share
one gateway across clients with different privileges and claim isolation.
Use separately configured gateway instances, project names, loopback ports,
tokens and server selections for different trust levels; test enforcement
before switching clients. Docker's `--tools` option can further restrict a
gateway, but its exact behavior and interactions with dynamic tools must be
verified on the deployed version. A shared Docker socket is not a hard
security boundary between mutually untrusted instances.

Keep Aspire, the Playwright browser-extension integration, mise, and other
host-dependent tools native unless an equivalent is verified. Keep remote
OAuth services direct until gateway authentication is verified. Gateway
server secrets and OAuth require a separately verified provider/injection
setup; the gateway token is not automatically forwarded to catalog servers.
Preserve existing registrations until each replacement's tools and behavior
have been checked; similarly named servers can be different implementations.

## Updates and rollback

The baseline requests `docker/mcp-gateway:latest` on each `compose up`,
not on every daemon restart. The `latest` tag has not been verified to be
the newest stable release; a newer release may be a pre-release. No client
cutover has been verified. A mutable tag can change behavior or break
authentication, tool filters, or compatibility; review release provenance
and re-test before adopting an update. This baseline does not verify the
gateway image's signature. `--verify-signatures=true` retains Docker's
catalog-image verification: Docker MCP images in the `mcp/` namespace must
be digest-referenced and verified by the gateway. It is not a signature
guarantee for arbitrary third-party images. Do not disable verification to
make an unverified server work.

Run `docker compose down` from the machine directory to stop and remove only
that Compose project. Remove its client registration separately if one was
added; existing direct registrations and the pilot are otherwise unchanged.
Do not delete volumes or the unrelated Neo4j deployment. If an update fails,
restore a previously reviewed gateway image through a machine-local override
and re-test before reconnecting clients.

References: [Compose include](https://docs.docker.com/compose/how-tos/multiple-compose-files/include/),
[Docker MCP Gateway](https://github.com/docker/mcp-gateway),
[gateway security](https://github.com/docker/mcp-gateway/blob/main/docs/security.md),
and [fnox providers](https://fnox.jdx.dev/providers/overview).
