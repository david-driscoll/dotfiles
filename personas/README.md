# Personas

Per-machine identity and secret-backend definitions stored as SOPS + age encrypted YAML files.

## Layered architecture

Machine setup composes four clean layers managed natively by **mise** and **fnox**:

1. **Base layer** — `.config/mise/config.toml` (shared tools, dotfiles, `bootstrap` task) + `.config/mise/tasks/persona/*.ps1` (`persona:new` and `persona:status`) + `.config/mise/scripts/persona-apply.ps1` (run by the `post-tools` bootstrap hook) + `.config/fnox/config.toml` (`[audit]`, daemon TTLs, and OS keychain provider).
2. **OS / Workspace layer** — `.config/mise/config.macos.toml`, `config.linux.toml`, `config.coder.toml` (no hardcoded secret manager or `SSH_AUTH_SOCK`).
3. **Secret-backend layer** — selectable mise (`.config/mise/backends/mise.backend-<backend>.toml`, deployed as a `conf.d` folder at `~/.config/mise/conf.d/backends` and matched natively by Renovate's `**/mise{,.*}.toml` pattern) and fnox (`.config/fnox/backends/<backend>.toml`) layers for:
   - `1password` — 1Password CLI (`op`), 1Password SSH agent socket + `~/.config/1Password/ssh/agent.toml`
   - `bitwarden` — Bitwarden CLI (`bw` or `rbw`), Bitwarden SSH agent socket
   - `gopass` — fnox `gopass` provider + native `ssh-agent` (`AddKeysToAgent yes`)
   - `local` — user-directory secrets (`~/.ssh/`, `~/.config/`, age-only, no external vault)
4. **Persona layer (`personas/<name>.yaml`)** — one SOPS + age encrypted YAML file per persona holding Git identity (`name`, `email`, `signing_key`, optional `extra`), SSH public keys (`allowed_signers`, `authorized_keys`, optional per-host `IdentityFile`/`IdentitiesOnly` routing), secret backend selection + backend settings, age public key(s), and optional fnox providers/secrets.

## MCP servers

A persona may also have `personas/<name>.mcp.json`: MCP servers only that
persona gets from the 1MCP hub. Unlike the other persona files it is
plaintext. It holds no secrets, only `${NAME}` references that persona apply
resolves from fnox. See [`mcp/README.md`](../mcp/README.md).

## Reserved Matrix persona names

Keep committed persona names neutral — never label personas as "work" or "personal".

| Persona | Secret backend | Status |
| --- | --- | --- |
| `neo` | `1password` | Scaffolded (`personas/neo.yaml`) — admin key holder |
| `commander-lock` | `bitwarden` | Scaffolded (`personas/commander-lock.yaml`) |
| `seraph` | `local` | Scaffolded (`personas/seraph.yaml`) — Coder workspace at code.driscoll.tech; age key provisioned by a Coder secret at `~/.config/fnox/age.txt` |
| `trinity` | — | Reserved |
| `morpheus` | — | Reserved |
| `agent-smith` | — | Reserved |
| `the-oracle` | — | Reserved |

See [`_template.yaml`](_template.yaml) for an unencrypted reference showing all four backends (`1password`, `bitwarden`, `gopass`, `local`) and multi-SSH-key routing.

## Strict one-way age recipient policy

`.sops.yaml` enforces recipient boundaries per persona file:

- `personas/neo.yaml` authorizes **only** the `neo` admin age key: its post-quantum key (`age1pq1qlzhey…`, the `&neo` anchor in `.sops.yaml`).
- Every other `personas/<name>.yaml` authorizes **only** that persona's own age public key(s) plus the `neo` admin key.
- Each file's recipients go in **one** `- age:` key group. A second group switches SOPS to Shamir secret sharing (`shamir_threshold`), which needs a key from every group to decrypt; `persona:apply` refuses such files.
- Persona tasks infer admin keys from the SOPS recipients of `personas/neo.yaml` and require them to match the `&neo` policy in `.sops.yaml`.
- Authority is strictly one-way: `neo` can decrypt and update any persona file; no other persona can decrypt `neo` or another persona.
- `mise bootstrap` verifies SOPS recipient metadata before writing machine-local files and fails loudly on any unauthorized recipient.

## Once-per-machine bootstrap

The OS installers use `mise bootstrap --prompt-vars` to ask for a persona if
one has not been saved. The answer is stored in mise's machine-local state.
Set `PERSONA` to select a persona without prompting:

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

Without a terminal, an unanswered persona defaults to blank and runs a base
bootstrap. Coder selects `seraph` unless `PERSONA` is set. For direct use, run
`mise bootstrap --prompt-vars` to prompt, or set `PERSONA` and run
`mise bootstrap --yes`. To select or switch a persona, run
`mise vars persona=<name>` and then `mise bootstrap`; run
`mise vars unset persona` to be prompted again. A machine normally has one
persona; changing it is not an expected workflow.

The shared `miserc.toml` enables `auto_env` and `env_conf_d`. After a persona
is configured, `mise bootstrap` renders its plaintext YAML header into the
machine-local `miserc.local.toml`, selecting `computer` and mapping that set
to the persona and backend environments. `seraph` also selects `coder`.
The local file is fully generated; applying dotfiles replaces any manual edits.
Run `mise vars persona=<name>` and `mise bootstrap` after upgrading from the old named sets to
generate `computer`. This generation currently requires the default
`~/.config/mise` directory; `PERSONA_HOME` and custom `MISE_CONFIG_DIR` are
not supported.
The shared config exposes `DOTFILES_ACTIVE_PERSONA` from `vars.persona`; this
is the saved selection, not proof that apply finished. `MISE_ENV` or `-E`
can override the environments selected by `miserc.local.toml`.

To create a persona interactively, run `mise run persona:new <name>`. It
generates an age identity, stores it in the machine's OS keychain entry,
creates encrypted persona and APM manifests. `mise bootstrap` generates the
environment set. It can use an existing SSH public key or generate a local Ed25519 key.
For gopass it also attempts to store the identity in the selected store.
For Bitwarden it creates a login item named `persona-<name>-age-key` with the
official `bw` CLI (the identity is the item's password) and reads it back; it
refuses if an item of that name already exists. `bw` must be logged in; the
command unlocks the vault itself or reuses `BW_SESSION`.
The 1Password creation path is not yet supported; the command stops before
creating files or keys when it is selected.

The Bitwarden desktop app puts its SSH agent socket in a different place for
each kind of install (.dmg, Mac App Store, Snap, Flatpak, native Linux).
`vars.bitwarden_ssh_auth_sock` in `.config/mise/backends/mise.backend-bitwarden.toml` picks the right
one for `SSH_AUTH_SOCK`, the launchd agent and `~/.ssh/config.persona`; set
`backend.ssh_auth_sock` in the persona to pin it.

### What `mise bootstrap` generates when `PERSONA` is set

- `~/.gitconfig.machine` — `[user]` (`name`, `email`, `signingkey`) and optional `git.extra` sections (included by `~/dotfiles/git/gitconfig`, which sets `user.useConfigOnly = true`, `gpg.format = ssh`, `gpg.ssh.program = ssh-keygen`, and `gpg.ssh.allowedSignersFile = ~/.ssh/allowed_signers`)
- `~/.ssh/allowed_signers` — signing public keys paired with email(s)
- `~/.ssh/authorized_keys` — authorized SSH public keys
- `~/.ssh/config.persona` — backend `IdentityAgent` (or `AddKeysToAgent yes` for `gopass`/`local`) and per-host `IdentityFile`/`IdentitiesOnly` routing (included at the top of `~/.ssh/config` via mise's managed edit)
- 1Password SSH agent `agent.toml` — generated for `1password` personas at `~/.config/1Password/ssh/agent.toml` (`$XDG_CONFIG_HOME/1Password/ssh/` when set; `%LOCALAPPDATA%\1Password\config\ssh\` on Windows). 1Password only reads this file and never syncs it, so it is not tracked in this repo; a leftover symlink there is replaced with a real file.
- `~/.config/fnox/config.toml` — generated machine-owned combination of backend defaults, persona providers, age identities, and secret references; native fnox saves and sync caches stay here
- `~/.config/fnox/config.global.toml` — mise-managed symlink to the shared `.config/fnox/config.toml`
- `~/.config/fnox/config.local.toml` — mise-managed symlink to curated `personas/<name>.fnox.toml`; directly imported by the machine-owned root alongside `config.global.toml`
- `~/.config/fnox/providers.local.toml` — this persona's providers, rendered by mise from `personas/templates/fnox-providers.local.toml.tera`; the machine-owned root imports it first (fnox takes a provider from the first import that defines it)
- `~/.config/fnox/backend.local.toml` — mise-managed symlink to `.config/fnox/backends/<backend>.toml`
- `~/.apm/apm.yml` — the decrypted persona APM manifest as a regular file (mode 600 on Unix). Bootstrap runs `apm:configure-persona` and then `apm:sync-global`; run `mise run apm:configure-persona <name>` independently to refresh the manifest using an already configured fnox key.
- `~/.config/mise/conf.d/persona/mise.local.toml` (gitignored; mise loads a `conf.d` fragment only under that file name) — generated from the shared `persona.toml.tera`; it declares the persona fnox link.
- `~/.config/mise/miserc.local.toml` (gitignored) — selects the generated `computer` environment set.

On Windows, run the targeted `mise dot apply` command printed by `persona:apply`
in an administrator PowerShell window, then verify the three targets are
symbolic links before using `fnox --global`. Apply backs up regular local files
and retains same-persona machine secrets and caches without copying them into
the repository.

Apply replaces `~/.ssh/authorized_keys` with the persona's authorized keys;
the previous file is backed up but its entries will no longer grant access.
Check remote access before running it on an existing machine.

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

`SOPS_AGE_KEY` is configured automatically from `secret_backend` + `secret_key`;
do not add a separate `fnox.secrets.SOPS_AGE_KEY_FILE`/`as_file` entry. The global
mise environment always sets `SOPS_AGE_KEY_CMD = "fnox get SOPS_AGE_KEY"`, allowing
SOPS to retrieve the key on demand without materializing a temporary key file.
Existing `SOPS_AGE_KEY_FILE` fnox entries are migrated to the direct key name.

## Keychain bootstrap & age key input

Private age keys are **never** generated or stored inside `~/.config/mise` (which is symlinked/junctioned into this repository on macOS and Windows).

During `mise bootstrap`, the age private key is resolved from the first available source:

1. `SOPS_AGE_KEY` or `FNOX_AGE_KEY` (inline `AGE-SECRET-KEY-1...` or post-quantum `AGE-SECRET-KEY-PQ-1...`)
2. `SOPS_AGE_KEY_FILE` or `FNOX_AGE_KEY_FILE` (path to key file)
3. `~/.config/fnox/age.txt`
4. SOPS default key path (`~/.config/sops/age/keys.txt` on Unix, `%APPDATA%\sops\age\keys.txt` on Windows)
5. External vault lookup when `PERSONA_KEY_PROVIDER` (`1password` | `bitwarden` | `gopass`) and `PERSONA_KEY_REF` are set
6. The persona file's own plaintext `secret_backend` + `secret_key` (see `.sops.yaml`; for 1Password write `secret_key` as `op://<vault>/<item>/<field>` or set `PERSONA_OP_VAULT`, there is no default vault; `PERSONA_BW_CLIENT` defaults to `bw`)
7. Existing OS keychain entry (`fnox` keychain provider, service `fnox-global`, account `age-key`), used only when the vault sources above are unavailable (offline or locked)

If no matching key is found, the task stops with recovery instructions. Vault
clients may still prompt to unlock when a terminal is available.

Every source is tried in order, and only a key whose public key is an actual SOPS recipient of the persona file is used, so an unrelated key in an earlier source does not block the rest.

Once resolved and verified, the key is stored in the machine's OS keychain entry via `fnox` (replacing the cached key when it rotates). Supported keychains are macOS Keychain, Windows Credential Manager, and Linux Secret Service. fnox itself decrypts with the vault key that `secret_backend`/`secret_key` name; the keychain copy is its alternative when the vault is offline or locked (`FNOX_AGE_IDENTITY=keychain`). `local` personas default to the keychain, else a matching local key file. A local-only persona instead stores `SOPS_AGE_KEY` as age ciphertext and still needs an independently available local identity to decrypt it.

The default entry is `fnox-global/age-key`. `PERSONA_KEYCHAIN_SERVICE` and
`PERSONA_KEYCHAIN_ACCOUNT` override it for both creation and apply.
Creation replaces any existing identity in that keychain entry; keep a
separate recovery copy before creating a new persona.

Before replacing existing Git, SSH, and fnox provider files, apply keeps a
`*.persona-backup-<id>` copy beside each file. The APM task likewise backs up
an unrecognized manifest. These backups can contain machine-local settings or
secrets; review and remove them when no longer needed.

On macOS the keychain entry is protected with Touch ID when fnox's signed `Fnox.app` helper is installed (in `/Applications`, `~/Applications`, or beside `fnox`). mise installs fnox's Touch ID build on macOS (`github:jdx/fnox` with the `fnox-touch-id-*` asset), so `fnox` itself runs from inside `Fnox.app` and Touch ID is on by default. Touch ID items live under the `<service>.touch-id` keychain service. Set `PERSONA_KEYCHAIN_TOUCH_ID=1` / `0` to force it on / off.

```sh
# Store the key in the OS keychain from a key file or vault (re-applies the persona)
SOPS_AGE_KEY_FILE=/path/to/age.txt PERSONA=neo mise bootstrap --yes
PERSONA_KEY_PROVIDER=1password PERSONA_OP_VAULT=Development PERSONA_KEY_REF=age.key/credential PERSONA=neo mise bootstrap --yes
```

## Editing, adding, and re-encrypting personas with SOPS

### Edit an existing persona

```sh
# Using a local key file or SOPS_AGE_KEY:
SOPS_AGE_KEY_FILE=~/.config/fnox/age.txt sops personas/commander-lock.yaml

# Re-apply to this machine after editing:
mise bootstrap --yes
```

### Add a new persona

1. Generate an age keypair for the new persona (outside the repo, e.g. `~/.config/fnox/age.txt`). age 1.4 creates a post-quantum key by default; add `-pq=false` while machines still run fnox 1.51.0 or older (see [the post-quantum migration](#migrate-a-persona-to-a-post-quantum-age-key)):
   ```sh
   age-keygen -o ~/.config/fnox/age.txt
   age-keygen -y ~/.config/fnox/age.txt
   ```
2. Add a `creation_rules` entry in `.sops.yaml` for `personas/<name>.yaml` listing **only** the new persona's age public key(s) and the `neo` admin keys, all in one `- age:` key group (copy the keys of the `&neo` anchor).
3. Copy `personas/_template.yaml` to `personas/<name>.yaml`, populate its fields, and encrypt in place:
   ```sh
   cp personas/_template.yaml personas/trinity.yaml
   # edit personas/trinity.yaml
   sops encrypt -i personas/trinity.yaml
   ```
4. Optional: choose the APM packages this persona installs. Add a `.sops.yaml` rule for `personas/<name>.apm.yaml` with the same recipients as the persona file, write an APM user manifest (see `.apm/apm.yml`) and encrypt it in place with `sops encrypt -i personas/<name>.apm.yaml`. Without one, `apm:configure-persona` uses an empty default.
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
   and `<name>.apm.yaml`) in the **same** `- age:` list as the existing keys
   (not a new key group), keeping the old key until every machine has switched.
3. Re-wrap the data key with a key that can still decrypt the file:
   ```sh
   sops updatekeys personas/<name>.yaml
   sops updatekeys personas/<name>.apm.yaml
   ```
4. Re-apply on each machine: `mise bootstrap` (with `mise vars persona=<name>` saved).
5. Once no machine uses the old key, remove it from `.sops.yaml` and
   `age.public_keys`, run `sops updatekeys` again, then retire the old vault item.

fnox cannot mix post-quantum and classic recipients and needs a release newer
than 1.51.0 to decrypt with a post-quantum identity; see
[fnox setup](../.config/fnox/README.md#files-and-age-identities).

## Inspecting status

Check the active persona and generated files:

```sh
mise run persona:status
```
