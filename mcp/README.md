# Persona-owned 1MCP

The active persona owns `personas/<name>.mcp.json`, a **SOPS + age encrypted**
1MCP inventory. `mise run persona:apply` validates its recipients, decrypts it
to `~/.config/1mcp/mcp.json`, and renders `compose.yaml`, `fnox.toml` (imports
only), and `persona.json` (input names only) alongside it. Missing inventories,
invalid recipients, failed decryption and missing persona fnox definitions
are errors, never a fallback to another persona.
Pre-existing unmanaged `mcp.json`, `compose.yaml` or `fnox.toml` in that
directory are refused rather than overwritten; preserve/migrate them first.

Current inventories:

| Persona | Backends | Required persona fnox inputs |
| --- | --- | --- |
| `neo` | Existing public Flux schema catalog | None |
| `commander-lock` | Flux schema catalog, Context7 remote MCP | Existing `CONTEXT7_API_KEY` Bitwarden reference |

These are a small container-compatible starting inventory, not a migration
of all native tools. Existing client registrations, Aspire, mise, browser
extensions, and host-dependent servers are unchanged. Add approved stdio
servers explicitly to the encrypted inventory; the full image includes
Node/npm/pnpm/yarn, uv, bun, Python, curl and bash, not arbitrary host tools.

## Setup and automatic lifecycle

Install Docker with Compose v2 and start the daemon (Docker Desktop on Windows
or macOS). Enable Docker Desktop at sign-in separately if needed. Install
the dotfiles/mise tools and unlock the persona's existing fnox providers.
Then select the persona as usual:

```powershell
$env:PERSONA = 'commander-lock'
mise run persona:apply
```

The generated persona mise layer declares `[bootstrap.compose."1mcp"]` with
`state = "running"` and `wait = true`. Its command is an absolute PowerShell
executable running `1mcp-compose.ps1`, with an explicit fnox executable and
`engine_command = ["docker"]`. No shell expansion, activated service PATH, or
second OS process service is required. This uses
[mise's container-native lifecycle](https://mise.jdx.dev/bootstrap/compose.html)
instead of a redundant `bootstrap.services` foreground Compose supervisor.
Docker's `restart: unless-stopped` restarts the container when the daemon
returns; mise bootstrap reconciles its configuration.

`persona:apply` also applies **only this Compose project** immediately, with
forced recreation to refresh credentials even on same-persona reapply.
On a switch it removes the previous labelled container **before** changing
active files, so a hot-reloaded new inventory cannot use the old environment.
Failures propagate; reapply after fixing them. Synthetic `PERSONA_HOME`
fixtures render files but never touch Docker. Windows' existing admin-only
fnox symlink instructions still apply; 1MCP imports the selected persona
store directly and does not depend on those links being updated first.

After activation, mise can reconcile the declared project:

```sh
mise bootstrap compose apply --yes
```

That command reconciles **all** declared Compose projects, not just 1MCP.
`mise run persona:reset` removes this labelled container and the four generated
files, but preserves the encrypted sources and unrelated runtime files.
Docker must be reachable to switch/reset an existing deployment. No service
is started when no persona has been selected.

## Container boundary and runtime secrets

The generated service uses `ghcr.io/1mcp-app/agent:latest` and:

```yaml
environment:
  ONE_MCP_PRODUCT_TELEMETRY: "false"
  ONE_MCP_CONFIG: /config/mcp.json
  ONE_MCP_CONFIG_DIR: /config
  ONE_MCP_HOST: 0.0.0.0
  ONE_MCP_PORT: "3050"
  ONE_MCP_EXTERNAL_URL: http://127.0.0.1:3050
  ONE_MCP_ENABLE_ENV_SUBSTITUTION: "true"
  ONE_MCP_ENABLE_LAZY_LOADING: "true"
  ONE_MCP_ENABLE_ASYNC_LOADING: "true"
  ONE_MCP_ENABLE_AUTH: "true"
ports:
  - "127.0.0.1:3050:3050"
volumes:
  - ~/.config/1mcp:/config
```

The generator expands the host path absolutely. It does **not** mount over
the image's `/usr/src/app/config`, mount the Docker socket, or mount the host
home. The service has its own project bridge network; it is not attached to
the legacy gateway or other service networks. Outbound network access is
necessary for remote backends and package downloads.

Authentication enables OAuth 2.1 bearer protection for MCP and API requests.
Create an admin account and authorize clients as described in the
[1MCP authentication guide](https://docs.1mcp.app/guide/advanced/authentication).
Clients must authenticate after reapplying the persona. Health and OAuth
discovery endpoints remain accessible without a bearer token. Lazy loading
exposes discovery meta-tools rather than individual backend tools; asynchronous
loading allows backends to connect after startup.

**Loopback is not authorization**: other local users, Docker administrators,
and containers attached to the service network can reach the listener. Only
use it on a trusted local machine with trusted backends. Do not share or forward
port 3050 or attach untrusted peers to its network.

Inventory values use 1MCP's `$NAME` / `${NAME}` substitution, e.g.
`"CONTEXT7_API_KEY": "${CONTEXT7_API_KEY}"` in the Context7 HTTP headers.
Every referenced input for enabled servers (and server defaults) must be a
provider-backed, exec-enabled, non-file entry in **that persona's**
`personas/<name>.fnox.toml`. No plaintext defaults or invented ciphertext are
added. The wrapper:

1. Isolates fnox's config directory and fixes the default profile, ignoring
   caller project config, stale parent input values and `FNOX_PROFILE`.
2. Uses explicit shared settings, generated providers and persona-store imports,
   not machine-root secret overrides or sync caches.
3. Runs non-interactive `fnox exec --only NAME ... -- docker compose ...`;
   unrelated secrets are not resolved. A public-only inventory uses
   `--except '*'`.
4. Passes only the explicitly named inputs through Compose's environment map.
   Values never become command arguments or plaintext environment files.
   Automatic Compose environment-file loading is disabled.

Unlock/authenticate the provider beforehand; no unattended browser/login
fallback is attempted. For new secrets, configure the provider first, then
use hidden input, e.g. from this checkout:

```sh
fnox --config ./personas/commander-lock.fnox.toml set NEW_API_TOKEN --provider age
sops edit personas/commander-lock.mcp.json
```

Add a matching persona-specific creation rule to `.sops.yaml` before creating
an inventory for a new persona: only that persona's key(s) plus the admin
recipient; `neo` is admin-only. Both committed inventories are genuinely
encrypted to those public recipients. Private keys are not needed to encrypt,
but the authorized persona/admin key is required to deploy or edit them.

The deployed inventory is plaintext and user-private (0700 directory / 0600
files on Unix; Windows uses the user profile's ACLs). Docker administrators
can inspect container environment values, which persist until recreation or
removal. Never print live `docker compose config`, `docker inspect`, fnox
values, or logs containing credentials. `latest` is mutable: review updates
and re-test before adopting them; startup is not proof every backend works.

## Validation

`tests/fnox-persona.ps1` exercises real SOPS/age and fnox with disposable
credentials and Compose model resolution without starting containers. It
covers inventory selection, failure paths, allowlisted injection, generated
bootstrap declarations, switching and reset. Windows symlink assertions
still require Developer Mode or elevation. Actual provider access, image
startup and remote backend authentication require a live deployment and
are not claimed by those fixture checks.

---

# Optional legacy Docker MCP Gateway baseline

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
