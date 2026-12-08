# Personas

Per-machine identity and secret-backend definitions stored as SOPS + age encrypted YAML files.

## Layered architecture

Machine setup composes four clean layers managed natively by **mise** and **fnox**:

1. **Base layer** — `.config/mise/config.toml` (shared tools, dotfiles, `bootstrap` task) + `.config/mise/tasks/persona/*.ps1` (mise PowerShell file tasks: `persona:apply`, `persona:status`, `persona:reset`) + `.config/fnox/config.toml` (`[audit]`, daemon TTLs, and OS keychain provider).
2. **OS / Workspace layer** — `.config/mise/config.macos.toml`, `config.linux.toml`, `config.coder.toml` (no hardcoded secret manager or `SSH_AUTH_SOCK`).
3. **Secret-backend layer** — selectable mise (`.config/mise/backends/mise.backend-<backend>.toml`, deployed as a `conf.d` folder at `~/.config/mise/conf.d/backends` and matched natively by Renovate's `**/mise{,.*}.toml` pattern) and fnox (`.config/fnox/backends/<backend>.toml`) layers for:
   - `1password` — 1Password CLI (`op`), 1Password SSH agent socket + `~/.config/1Password/ssh/agent.toml`
   - `bitwarden` — Bitwarden CLI (`bw` or `rbw`), Bitwarden SSH agent socket
   - `gopass` — fnox `gopass` provider + native `ssh-agent` (`AddKeysToAgent yes`)
   - `local` — user-directory secrets (`~/.ssh/`, `~/.config/`, age-only, no external vault)
4. **Persona layer (`personas/<name>.yaml`)** — one SOPS + age encrypted YAML file per persona holding Git identity (`name`, `email`, `signing_key`, optional `extra`), SSH public keys (`allowed_signers`, `authorized_keys`, optional per-host `IdentityFile`/`IdentitiesOnly` routing), secret backend selection + backend settings, age public key(s), and optional fnox providers/secrets.

Each configured persona also owns a SOPS-encrypted `personas/<name>.mcp.json`
1MCP inventory and its curated `personas/<name>.fnox.toml` secret definitions.
See [1MCP setup, lifecycle and trust boundary](../mcp/README.md).

## Reserved Matrix persona names

Keep committed persona names neutral — never label personas as "work" or "personal".

| Persona | Secret backend | Status |
| --- | --- | --- |
| `neo` | `1password` | Scaffolded (`personas/neo.yaml`) — admin key holder |
| `commander-lock` | `bitwarden` | Scaffolded (`personas/commander-lock.yaml`) |
| `trinity` | — | Reserved |
| `morpheus` | — | Reserved |
| `agent-smith` | — | Reserved |
| `the-oracle` | — | Reserved |

See [`_template.yaml`](_template.yaml) for an unencrypted reference showing all four backends (`1password`, `bitwarden`, `gopass`, `local`) and multi-SSH-key routing.

## Strict one-way age recipient policy

`.sops.yaml` enforces recipient boundaries per persona file:

- `personas/neo.yaml` authorizes **only** the `neo` admin age key (`age150z0s36kl9vud8728c5e4zqq6nmyywekk76rwvjclcsfc8mrxuuqr0qfg6`).
- Every other `personas/<name>.yaml` authorizes **only** that persona's own age public key(s) plus the `neo` admin key.
- The same boundary applies to `personas/<name>.mcp.json`; inventories are fully encrypted and required (no plaintext or cross-persona fallback).
- Authority is strictly one-way: `neo` can decrypt and update any persona file; no other persona can decrypt `neo` or another persona.
- `mise run persona:apply` verifies SOPS recipient metadata before writing machine-local files and fails loudly on any unauthorized recipient.

## Once-per-machine bootstrap

Set `PERSONA` before running `mise bootstrap --yes` (or the OS installer):

```sh
# macOS
PERSONA=neo setup/setup-macos.sh

# Linux / WSL
PERSONA=commander-lock ./install.sh

# Directly with mise (after ~/.config/mise is linked)
PERSONA=neo mise bootstrap --yes
```

```powershell
# Windows
$env:PERSONA = 'commander-lock'
.\setup\setup.ps1
# or directly:
$env:PERSONA = 'commander-lock'; mise bootstrap --yes
```

Omitting `PERSONA` runs a clean base bootstrap (ideal for ephemeral Codespaces / Coder workspaces) without decrypting any persona or touching `~/.gitconfig.machine` / `~/.ssh/config.persona`.

### What `mise bootstrap` generates when `PERSONA` is set

- `~/.gitconfig.machine` — `[user]` (`name`, `email`, `signingkey`) and optional `git.extra` sections (included by `~/dotfiles/git/gitconfig`, which sets `user.useConfigOnly = true`, `gpg.format = ssh`, `gpg.ssh.program = ssh-keygen`, and `gpg.ssh.allowedSignersFile = ~/.ssh/allowed_signers`)
- `~/.ssh/allowed_signers` — signing public keys paired with email(s)
- `~/.ssh/authorized_keys` — authorized SSH public keys
- `~/.ssh/config.persona` — backend `IdentityAgent` (or `AddKeysToAgent yes` for `gopass`/`local`) and per-host `IdentityFile`/`IdentitiesOnly` routing (included at the top of `~/.ssh/config` via mise's managed edit)
- 1Password SSH agent `agent.toml` — generated for `1password` personas at `~/.config/1Password/ssh/agent.toml` (`$XDG_CONFIG_HOME/1Password/ssh/` when set; `%LOCALAPPDATA%\1Password\config\ssh\` on Windows). 1Password only reads this file and never syncs it, so it is not tracked in this repo; a leftover symlink there is replaced with a real file.
- `~/.config/fnox/config.toml` — generated machine-owned combination of backend defaults, persona providers, age identities, and secret references; native fnox saves and sync caches stay here
- `~/.config/fnox/config.global.toml` — mise-managed symlink to the shared `.config/fnox/config.toml`
- `~/.config/fnox/config.local.toml` — mise-managed symlink to curated `personas/<name>.fnox.toml`; directly imported by the machine-owned root alongside `config.global.toml`
- `~/.config/fnox/providers.local.toml` — generated persona provider input to the machine-owned root
- `~/.config/fnox/backend.local.toml` — mise-managed symlink to `.config/fnox/backends/<backend>.toml`
- `~/.config/apm/persona.apm.yml` (mode 600) and `~/.apm/apm.yml` — the persona's APM user manifest, decrypted from `personas/<name>.apm.yaml` (SOPS + age, same recipients and one-way policy as `personas/<name>.yaml`; `persona:apply` checks them before decrypting) and staged, then copied by mise (not symlinked: `apm compile -g` rejects a symlink). It lists the APM packages the persona installs (`neo` lists the `ai/` and `agents/` projects). With no `.apm.yaml`, a plaintext `personas/<name>.apm.yml` is used, else a manifest with no dependencies. A machine with no persona keeps the empty default, `.apm/apm.yml`. `persona:reset` restores the default and deletes the staged file; `mise run apm:sync-global` installs what the manifest lists.
- `~/.config/mise/conf.d/persona/mise.local.toml` (gitignored) — the three `[dotfiles]` symlink declarations, static `DOTFILES_ACTIVE_PERSONA`, `PERSONA_BACKEND`, OS-appropriate `SSH_AUTH_SOCK` (for `1password`/`bitwarden` only), `PERSONA_WSL_SSH_RELAY = "1"` (on WSL with `1password`/`bitwarden` only), and macOS `[bootstrap.macos.launchd.agents.persona-ssh-agent]`
- `~/.config/mise/miserc.local.toml` (gitignored) — selects `backend-<backend>` while preserving workspace environments such as `coder`
- `~/.config/1mcp/mcp.json` — the active decrypted 1MCP inventory, plus generated Compose and fnox-import configuration. Only this config directory is mounted into the container. `persona:apply` starts/recreates this project through fnox and declares it in the persona layer's `[bootstrap.compose."1mcp"]`; switching stops the old container before replacing its inventory, and reset removes it. Docker with Compose v2 and non-interactive access to the persona's required providers are prerequisites.

On Windows, run the targeted `mise dot apply` command printed by `persona:apply`
in an administrator PowerShell window, then verify the three targets are
symbolic links before using `fnox --global`. Apply backs up regular local files
and retains same-persona machine secrets and caches without copying them into
the repository. Switching personas keeps the previous root in a local backup;
restore desired entries manually when returning to that persona.

### Persisting fnox secrets

mise selects the persona by linking its curated store as `config.local.toml`; it
does not set `FNOX_PROFILE`. Use:

```powershell
fnox set --global API_TOKEN --provider age
fnox sync --global
```

These commands write only to machine-owned `config.toml`. Manually copy entries
you want shared into the symlinked `config.local.toml`, without their `.sync`
blocks, to re-sync them separately on each machine. Machine-root entries take
precedence over imported entries; remove a local override when a changed curated
reference should take effect. Project `[secrets.fnox]`
declarations can read the linked store without selecting a profile.
See [fnox setup](../.config/fnox/README.md) for the source-code findings and layout.

For **1MCP inputs**, curate the entry in `personas/<name>.fnox.toml` itself:
the container wrapper intentionally imports that store directly, rather than
machine-root overrides/caches. All required inputs must be provider-backed and
enabled for fnox exec; their names alone are rendered into Compose. Reapply the
persona to recreate the container after credential or inventory changes.

`SOPS_AGE_KEY` is configured automatically from `secret_backend` + `secret_key`;
do not add a separate `fnox.secrets.SOPS_AGE_KEY_FILE`/`as_file` entry. The global
mise environment always sets `SOPS_AGE_KEY_CMD = "fnox get SOPS_AGE_KEY"`, allowing
SOPS to retrieve the key on demand without materializing a temporary key file.
Existing `SOPS_AGE_KEY_FILE` fnox entries are migrated to the direct key name.

## Keychain bootstrap & age key input

Private age keys are **never** generated or stored inside `~/.config/mise` (which is symlinked/junctioned into this repository on macOS and Windows).

During `mise run persona:apply`, the age private key is resolved from the first available source:

1. `SOPS_AGE_KEY` or `FNOX_AGE_KEY` (inline `AGE-SECRET-KEY-1...` or post-quantum `AGE-SECRET-KEY-PQ-1...`)
2. `SOPS_AGE_KEY_FILE` or `FNOX_AGE_KEY_FILE` (path to key file)
3. `~/.config/fnox/age.txt`
4. SOPS default key path (`~/.config/sops/age/keys.txt` on Unix, `%APPDATA%\sops\age\keys.txt` on Windows)
5. Existing OS keychain entry (`fnox` keychain provider, service `fnox-global`, account `age-key`)
6. External vault lookup when `PERSONA_KEY_PROVIDER` (`1password` | `bitwarden` | `gopass`) and `PERSONA_KEY_REF` are set
7. The persona file's own plaintext `secret_backend` + `secret_key` (see `.sops.yaml`; `PERSONA_OP_VAULT` defaults to `Development`, `PERSONA_BW_CLIENT` to `bw`)
8. Interactive prompt (terminal only): choose 1Password, Bitwarden, gopass, or paste the key, then answer that provider's questions (vault/item/field, client/item/field, or mount/path). On success it prints the `PERSONA_KEY_*` env vars that skip the prompt next time. Set `PERSONA_NONINTERACTIVE=1` to disable prompting (it is also off under `CI` or when stdin is not a terminal).

Every source is tried in order, and only a key whose public key is an actual SOPS recipient of the persona file is used, so an unrelated key in an earlier source does not block the rest.

Once resolved and verified, the key is stored into the OS keychain via `fnox` (macOS Keychain, Windows Credential Manager, or Linux Secret Service) so subsequent runs and `fnox` commands unlock without keeping a plaintext key file on disk. If the keychain is unavailable, age identities fall back to a matching local key file or the external `secret_backend`/`secret_key` reference. A local-only persona instead stores `SOPS_AGE_KEY` as age ciphertext and still needs an independently available local identity to decrypt it.

On macOS the keychain entry is protected with Touch ID when fnox's signed `Fnox.app` helper is installed (in `/Applications`, `~/Applications`, or beside `fnox`). Touch ID items live under the `<service>.touch-id` keychain service. Set `PERSONA_KEYCHAIN_TOUCH_ID=1` / `0` to force it on / off.

```sh
# Store the key in the OS keychain from a key file or vault (re-applies the persona)
SOPS_AGE_KEY_FILE=/path/to/age.txt PERSONA=neo mise run persona:apply
PERSONA_KEY_PROVIDER=1password PERSONA_OP_VAULT=Development PERSONA_KEY_REF=age.key/credential PERSONA=neo mise run persona:apply
```

## Editing, adding, and re-encrypting personas with SOPS

### Edit an existing persona

```sh
# Using a local key file or SOPS_AGE_KEY:
SOPS_AGE_KEY_FILE=~/.config/fnox/age.txt sops personas/commander-lock.yaml

# Re-apply to this machine after editing:
PERSONA=commander-lock mise run persona:apply
```

### Add a new persona

1. Generate an age keypair for the new persona (outside the repo, e.g. `~/.config/fnox/age.txt`). age 1.4 creates a post-quantum key by default; add `-pq=false` while machines still run fnox 1.51.0 or older (see [the post-quantum migration](#migrate-a-persona-to-a-post-quantum-age-key)):
   ```sh
   age-keygen -o ~/.config/fnox/age.txt
   age-keygen -y ~/.config/fnox/age.txt
   ```
2. Add a `creation_rules` entry in `.sops.yaml` for `personas/<name>.yaml` listing **only** the new persona's age public key(s) and the `neo` admin key (`age150z0s36kl9vud8728c5e4zqq6nmyywekk76rwvjclcsfc8mrxuuqr0qfg6`).
3. Copy `personas/_template.yaml` to `personas/<name>.yaml`, populate its fields, and encrypt in place:
   ```sh
   cp personas/_template.yaml personas/trinity.yaml
   # edit personas/trinity.yaml
   sops encrypt -i personas/trinity.yaml
   ```
4. Optional: choose the APM packages this persona installs. Add a `.sops.yaml` rule for `personas/<name>.apm.yaml` with the same recipients as the persona file, write an APM user manifest (see `.apm/apm.yml`) and encrypt it in place with `sops encrypt -i personas/<name>.apm.yaml`. Without one, `persona:apply` installs no APM packages.
5. Verify only the intended recipients are listed:
   ```sh
   yq '.sops.age[].recipient' personas/trinity.yaml
   ```

### Re-encrypt after changing recipients in `.sops.yaml`

```sh
SOPS_AGE_KEY_FILE=~/.config/fnox/age.txt sops updatekeys personas/<name>.yaml
```

### Migrate a persona to a post-quantum age key

age 1.4 (pinned by mise) generates post-quantum hybrid keys by default
(`age1pq1...` recipients, `AGE-SECRET-KEY-PQ-1...` identities); pass
`-pq=false` for a classic key. SOPS 3.13 handles both kinds, and a persona file
may list classic and post-quantum recipients together, but it is only as
quantum-resistant as its weakest recipient.

1. Store the new private key in the persona's vault item, point the plaintext
   `secret_key` header (and `personas/<name>.fnox.toml` `SOPS_AGE_KEY`) at it,
   and append the new public key to the encrypted `age.public_keys` list.
2. Add the `age1pq1...` key to the persona's `.sops.yaml` rules (`<name>.yaml`
   and `<name>.apm.yaml`), keeping the old key until every machine has switched.
3. Re-wrap the data key with a key that can still decrypt the file:
   ```sh
   sops updatekeys personas/<name>.yaml
   sops updatekeys personas/<name>.apm.yaml
   ```
4. Re-apply on each machine: `PERSONA=<name> mise run persona:apply`.
5. Once no machine uses the old key, remove it from `.sops.yaml` and
   `age.public_keys`, run `sops updatekeys` again, then retire the old vault item.

fnox cannot mix post-quantum and classic recipients and needs a release newer
than 1.51.0 to decrypt with a post-quantum identity; see
[fnox setup](../.config/fnox/README.md#files-and-age-identities).

## Inspecting status and resetting a machine

Check the active persona and generated files:

```sh
mise run persona:status
```

Reset a machine back to a clean base bootstrap state (removes generated identity/SSH files, `~/.config/mise/conf.d/persona/mise.local.toml`, and `backend-*` from `miserc.local.toml`; backs up the machine-owned fnox root before restoring bootstrap files, and unloads the macOS LaunchAgent). On Windows, run the printed mise command from an administrator PowerShell window. Reset preserves `personas/<name>.fnox.toml`, local backup copies of saved secrets/caches, `~/.gitconfig`, `~/.ssh/config`, and private keys:

```sh
mise run persona:reset
```
