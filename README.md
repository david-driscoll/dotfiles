# dotfiles

David Driscoll's personal machine configuration, bootstrapped end-to-end by
[mise](https://mise.jdx.dev) — one declarative config drives tools, symlinks,
macOS settings, and (on mac/Linux) the login shell.

The optional [MCP gateway baseline](mcp/README.md) is configured separately
for each machine and is not started by the dotfiles bootstrap.

## Platforms

| OS | Why it matters | Entry point |
| --- | --- | --- |
| **macOS** | Daily driver — GUI apps, full desktop | `setup/setup-macos.sh` |
| **Linux** | GitHub Codespaces (auto-run on container create) + self-hosted Coder workspaces — ephemeral, no attached TTY | `install.sh` |
| **Windows** | Native Windows workstation | `setup/setup.ps1` |

## Quick start

Pick your OS. Every script is idempotent — re-running it is always safe (see
[Common operations](#common-operations)).

### macOS

```sh
# Prompt for a persona, or leave it blank for a base bootstrap
setup/setup-macos.sh

# Bootstrap with a persona (e.g. neo / commander-lock)
PERSONA=neo setup/setup-macos.sh
```

In order:

1. Installs Homebrew (upstream installer, `NONINTERACTIVE=1`) if it isn't
   already on `PATH` or at `/opt/homebrew` / `/usr/local`.
2. Loads `brew shellenv` into the running script so the rest of the steps
   can see `brew`/`mise`.
3. `brew install mise` if mise isn't already present.
4. Installs oh-my-zsh (`--unattended`) if `~/.oh-my-zsh` doesn't exist yet —
   `.zshrc` unconditionally sources it and nothing else in this repo
   installs the framework itself.
5. Links per-file mise configs (`config.toml`, `config.macos.toml`) into
   `~/.config/mise` (see [The one bootstrap symlink](#the-one-bootstrap-symlink)
   below).
6. Trusts explicit repo mise config paths and runs `mise bootstrap --yes --prompt-vars` —
   installs `[bootstrap.packages]` (Homebrew formulae, `brew-cask:` GUI apps
   and `mas:` App Store apps), applies `[dotfiles]` (including
   `~/.config/mise/tasks` and `~/.config/mise/conf.d/backends`), installs
   `[tools]`, and runs the `post-tools` hook (applying the selected persona) and `[tasks.bootstrap]` (APM). Sign
   in to the App Store first, or the `mas:` entries fail.

Source: `setup/setup-macos.sh`.

### Linux — Codespaces, Coder, or WSL

```sh
# Prompt for a persona; Coder defaults to seraph
./install.sh

# With a persona (e.g. WSL or bare-metal Linux)
PERSONA=commander-lock ./install.sh
```

GitHub Codespaces runs this automatically on container creation. In order:

1. Installs mise via `curl -fsSL https://mise.run | sh`-equivalent (downloads
   the installer first, sanity-checks it isn't truncated, then runs it) if
   mise isn't already resolvable.
2. Links `~/dotfiles` and per-file mise configs (`config.toml`,
   `config.linux.toml`, and workspace layer if detected) into `~/.config/mise`.
3. Trusts explicit repo mise config paths and runs `mise bootstrap --yes --prompt-vars` —
   installs `[dotfiles]` (including `~/.config/mise/tasks` and
   `~/.config/mise/conf.d/backends`), `[tools]`, and runs the `post-tools` hook
   (decrypts the selected persona; no-op if no persona is selected) and
   `[tasks.bootstrap]` (APM).
4. Checks (never triggers) `gh` auth: logs whether `gh` is already
   authenticated, has `GITHUB_TOKEN`/`GH_TOKEN` available, or needs
   `gh auth login` run by hand later. It never calls `gh auth login` itself
   — that opens an interactive device-code flow that would hang a
   non-interactive container build.

`uname -s` reports WSL as plain `Linux` (same as mise sees it), so this
script also covers WSL with no special-casing. On WSL, `.wslrc` and
`profile.linux.ps1` only start the `socat` + `npiperelay.exe` SSH agent relay
when the active persona uses a Windows-hosted agent (`1password` or
`bitwarden`, which sets `PERSONA_WSL_SSH_RELAY = "1"`).

If run on macOS, `install.sh` detects `Darwin` and `exec`s straight into
`setup/setup-macos.sh` instead — same process, so that script's exit code
becomes `install.sh`'s exit code. You can also just run
`setup/setup-macos.sh` directly.

Source: `install.sh`.

### Windows

Open an elevated PowerShell prompt (the script self-elevates via UAC if you
don't) and run:

```powershell
# Base bootstrap
setup\setup.ps1

# With a persona
$env:PERSONA = 'commander-lock'
setup\setup.ps1
# or: setup\setup.ps1 -Persona commander-lock
```

In order:

1. Sets the execution policy to `Unrestricted` (machine scope) if it isn't
   already, so this script and the profile stubs it writes can run.
2. Enables required Windows optional features (WSL, Hyper-V, Virtual
   Machine Platform, Containers) and capabilities (OpenSSH client + server)
   if not already enabled/installed.
3. `winget install jdx.mise` and `winget install Git.Git`, then refreshes
   this process's `PATH` from the registry (winget doesn't do this for you).
4. Backs up any existing real `%USERPROFILE%\.config\mise` directory and
   junctions `%USERPROFILE%\.config\mise` → this repo's `.config/mise`
   (falling back to `MISE_CONFIG_DIR` — never `MISE_GLOBAL_CONFIG_FILE` — if
   the junction cannot be created).
5. Writes a one-line stub at every PowerShell profile path (Windows
   PowerShell 5.1 and PowerShell 7, both `profile.ps1` and
   `Microsoft.PowerShell_profile.ps1`) that dot-sources this repo's
   `profile.ps1` — see [Windows caveats](#platform-caveats) for why these
   are stubs, not `[dotfiles]` entries.
6. Clears out an old `~/.gitconfig` link (or a copy of `git/gitconfig`,
   kept as a `.bak`) so mise can seed the machine-owned file, trusts explicit
   config paths, and runs `mise bootstrap --yes --prompt-vars` — applying dotfiles,
   installing pinned tools, and running the `post-tools` hook (which applies
   the selected persona if set) and `[tasks.bootstrap]` (APM). Before running it, the script makes mise's .NET SDK root
   the active `dotnet` host so the dotnet backend can verify its installation.
7. Installs the winget package list at the bottom of the script — GUI apps
   and platform pieces mise/aqua has no backend for (1Password, VS Code,
   browsers, Docker Desktop, fonts, etc.).

Source: `setup/setup.ps1`.

### Layered persona setup

Machine identity, SSH agent selection, and secret manager wiring use four
composable layers driven by `mise`, `fnox`, and `SOPS + age`:

1. **Base layer** — `.config/mise/config.toml` and `.config/fnox/config.toml`
   (preserving `[audit]` and `[daemon]` TTLs; see [`.config/fnox/README.md`](.config/fnox/README.md)).
2. **OS / Workspace layer** — `config.macos.toml`, `config.linux.toml`,
   `config.coder.toml` (no hardcoded 1Password or `SSH_AUTH_SOCK`).
3. **Secret-backend layer** — selectable mise
   (`.config/mise/backends/mise.backend-<backend>.toml`, linked to
   `~/.config/mise/conf.d/backends` and matched by Renovate's `mise` manager)
   and fnox (`.config/fnox/backends/<backend>.toml`) configs for `1password`,
   `bitwarden`, `gopass`, and `local`.
4. **Persona layer (`personas/<name>.yaml`)** — SOPS + age encrypted YAML files
   with strict one-way recipient rules in `.sops.yaml`, managed by PowerShell
   file tasks in `.config/mise/tasks/persona/` (`persona:new`,
   `persona:status`, `persona:clean-backups`) and
   `.config/mise/scripts/persona-apply.ps1`.

Each persona also has a persistent fnox store at
`personas/<name>.fnox.toml`. mise links the active store to
`~/.config/fnox/config.local.toml` without selecting a fnox profile, and sets
`SOPS_AGE_KEY_CMD="fnox get SOPS_AGE_KEY"` for on-demand SOPS access. Use an explicit
`fnox set --global ...` or `fnox sync --global` to save only into machine-owned
`~/.config/fnox/config.toml`. Manually copy references (without sync caches) into
the symlinked `config.local.toml` when they should be shared across machines.
On Windows, run the targeted `mise dot apply` command printed by `persona:apply`
in an administrator PowerShell window, then verify the three fnox links are symlinks
before using `fnox --global`.

Common persona commands:

```sh
# Apply a persona once per machine (also invoked automatically by `mise bootstrap`)
PERSONA=neo mise bootstrap --yes

# Switch or re-apply a persona (also stores its age key in the OS keychain)
mise vars persona=neo
mise bootstrap --yes

# Inspect active persona and generated files
mise run persona:status

# Delete the *.persona-backup-<id> copies persona:apply leaves behind
# (-WhatIf lists them without deleting)
mise run persona:clean-backups -- -WhatIf
mise run persona:clean-backups

# Edit / re-encrypt a persona with SOPS
SOPS_AGE_KEY_FILE=~/.config/fnox/age.txt sops personas/commander-lock.yaml

```

Run the persona tests (each uses a throwaway home and throwaway keys) with:

```powershell
mise exec -- pwsh -NoProfile -File tests/persona-apply.ps1      # the apply script end to end
mise exec -- pwsh -NoProfile -File tests/persona-templates.ps1  # the rendered git, SSH and fnox files
mise exec -- pwsh -NoProfile -File tests/persona-bitwarden.ps1  # Bitwarden item creation, against a fake bw
```

See [`personas/README.md`](personas/README.md) for the full schema, reserved
Matrix names, recipient policy, keychain bootstrap details, and SOPS workflows.

### PowerShell profile performance

The Windows bootstrap creates both the all-hosts and current-host PowerShell
profile stubs. They can both run during one shell startup, but the shared
`profile.ps1` initializes only once per process. This avoids regenerating
native completions and running `mise activate pwsh` twice.

Generated PowerShell completions are cached in
`.cache\powershell-completions`. The cache is ignored whenever
`.config\mise\mise.lock` has a different modified timestamp, ensuring a tool
version update regenerates the scripts.

Zsh, Bash, and PowerShell enable documented completions for the mise-managed
tools that provide them: uv, yq, dotnet, gh, kubectl, Helm, kustomize, Flux,
Starship, talosctl, and talhelper. Zsh and Bash additionally enable Pulumi,
fzf, sops, Copilot CLI, Terraform, and zoxide. Their completion setup runs after
`mise activate`, so mise-managed tools are available on a fresh shell.
Completion generation temporarily disables mise auto-install, so a missing
tool never turns profile startup into an installation attempt.

To print a per-step startup breakdown for a new PowerShell session, set the
environment variable before launching it:

```powershell
$env:DOTFILES_PROFILE_TIMING = '1'
pwsh
```

The most recent startup breakdown also remains available in the session:

```powershell
Show-DotfilesProfileStartupTiming
```

## Architecture

### Git hooks (hk 2.5)

The global mise config pins hk 2.5.0 and runs `hk:install-global` after tool
installation. On Git 2.54+, this runs `hk install --global --mise` once per
machine; projects without hk configuration are skipped. The hooks contain
absolute, machine-specific mise paths, so the task writes them to the
untracked `~/.config/hk/gitconfig` (via `GIT_CONFIG_GLOBAL`), which
`git/gitconfig` includes, rather than to `~/.gitconfig` or the rendered
`~/.gitconfig.local`. After upgrading Git, run `mise run hk:install-global` to
enable it without reinstalling tools.
hk is installed only globally: there is no per-repository hook install, and
Git older than 2.54 gets a warning and no hooks until Git is upgraded.

If `git --version` reports an older Git than you installed, check PATH order:
another Git, such as a copy bundled with a tool, may come first.

`hk.pkl` uses v2's shared top-level steps for check, fix, and pre-commit, with
an explicit pre-push hook. Pre-commit fixes and stages files and uses Git
stashing; other hooks do not stage by default. Gitleaks continues to scan only
staged content. Run `hk validate` and `hk check --all` to verify configuration
and check the tree without auto-fixing it. hk evaluates Pkl internally, so the
standalone `pkl` tool is not required. Optional global configuration belongs
in `~/.config/hk/config.pkl`, and local overrides in `hk.local.pkl`.

The `hk.pkl` `amends`/`import` URLs pin hk's Pkl package version, which must
match the hk binary. Renovate tracks those URLs with a regex manager under the
same `hk` dependency as the global mise config and groups both into one PR, so
they are always bumped together.

hk 2.5 refuses to overwrite foreign or symlinked legacy hooks. Inspect them
before choosing `hk install --force --mise`; bootstrap does not force replacement.
See the [v2 migration guide](https://hk.jdx.dev/migration-v2) and
[installation reference](https://hk.jdx.dev/cli/install).

### Global vs. repo-local mise config

```
~/dotfiles/
  .config/mise/
    config.toml              # GLOBAL — symlinked to ~/.config/mise/config.toml
    config.macos.toml        # GLOBAL, macOS-only layer
    config.linux.toml        # GLOBAL, Linux-only layer
    mise.lock                # committed lockfile for config.toml
    mise.macos.lock          # … for config.macos.toml
    mise.linux.lock          # … for config.linux.toml
  mise.toml                  # REPO-LOCAL — active only when cwd is inside this checkout
```

`.config/mise/config.toml` is the **global** config: general-purpose CLI
tools (`[tools]`), the cross-platform `[dotfiles]` table, `[bootstrap.*]`,
and settings that should apply no matter what directory you're standing in
— it's symlinked to `~/.config/mise/config.toml` on every machine. Agent
tooling (the `squad` CLI, `apm`, `skillfile`, and their env/hooks)
lives here specifically because it needs to work from any directory, not
just inside this checkout.

`mise.toml` at the repo root is **repo-local** — mise only reads it when
your current directory is inside this checkout. It holds what is
genuinely repo-specific: the `update-agents` task (operates on this repo's
own `ai/`/`agents/` APM projects) and the postinstall hooks. It updates only
those two projects; machine-global APM dependencies are intentionally separate.
The task requests confirmation for each update and sets `APM_NO_SCRIPTS=1` so
dependency lifecycle scripts are not executed.
Both APM projects target Copilot, Claude, OpenCode, Gemini, and Antigravity.
APM may skip targets that do not support user-scope installation.

Global mise tasks work from any directory: `mise run apm:install`, `apm:update`,
and `apm:compile` operate on the current project; add `-global` to operate on
the APM user home (`$APM_HOME` or `~/.apm`). `mise bootstrap` runs
`apm:sync-global` from its `bootstrap` task (after configuring the persona's
manifest, if one is selected): it installs the global dependencies, then
compiles global context. `mise install` does not touch APM.

In a Coder workspace `mise bootstrap` runs at every start, so there it syncs
only when the manifest, `ai/`, `agents/` or the `apm` version differ from the
last sync, and does so in the background; the log is
`~/.local/state/dotfiles/apm-sync.log`. `mise run apm:sync-global` still syncs
at once.

The sync applies manifest edits (added, removed or re-pinned entries) but keeps
each dependency at the commit in that machine's `~/.apm/apm.lock.yaml`, so two
machines can hold different versions of an unpinned dependency. To pull newer
upstream versions, run `mise run apm:update-global`, then
`mise run apm:sync-global`.

APM install and update can change or remove managed outputs, including skills.
Preview individual operations with `mise run apm:install-global --dry-run` or
`mise run apm:update-global --dry-run`. To skip the sync during one bootstrap,
run `mise bootstrap --skip task`. Native plugins may be parked
by the APM executable gate, and not every target supports global deployment.

#### Agent config across machines

Add shared skills, plugins, and MCP servers to `ai/apm.yml` or
`agents/apm.yml`. Which of them a machine installs is its persona's choice:
`~/.apm/apm.yml` is a copy of the persona's manifest, `personas/<name>.apm.yaml`
(for `neo`, which lists both projects), and `.apm/apm.yml`, the default for a
machine with no persona, is empty. The persona manifest is SOPS-encrypted to the
same recipients as `personas/<name>.yaml`, so what a persona installs stays out
of this public repo. After persona setup, bootstrap runs `apm:configure-persona`
to decrypt it with the age key from fnox into `~/.apm/apm.yml`, then syncs APM.
The manifest is a regular file because `apm compile -g` rejects a symlink.
To refresh it without applying a persona, run `mise run apm:configure-persona
<name>` with fnox already configured; it backs up an unrecognized existing
manifest. A persona with no `.apm.yaml` can
use a plaintext `personas/<name>.apm.yml` instead. Renovate can't read the
encrypted manifest, so commit-pinned skills belong in `ai/apm.yml` or
`agents/apm.yml`.
Native MCP config files and `~/.apm/apm.lock.yaml` stay machine-local. Keep the
persona manifest flat: MCP servers declared by a package the manifest reaches
through another package are parked until approved.

APM never overwrites state it can't prove it wrote, and then rolls the sync back:

- `MCP server '<name>' conflicts with the existing <runtime> connection`: delete
  that one entry from the named config file, then rerun `mise install`.
- `package-owned loose files were kept`: move the listed files (relative to
  `$HOME`) aside, then rerun `mise install`.

Claude Code can't load some packages as native plugins at user scope. List those
skill by skill (`owner/repo/path/to/skill`) so APM deploys plain skills. A skill
at a repo's root can't be listed that way; add its name to the
`apm:link-claude-skills` task instead (that task is skipped on Windows).

`microsoft/skills` is listed by set in `ai/apm.yml`: .NET, TypeScript, Rust and
deep-wiki as whole plugins, the general skills one by one. The Python, Java and
Foundry sets are left out (upstream moved the Foundry skills, so they'd no
longer resolve at its head). Keep every entry on the same pinned commit, and
list a skill that appears in two sets only once.

Renovate updates any manifest entry pinned to a commit (`owner/repo/path#<sha>`,
or `git:` with `ref: <sha>`) to the latest commit on `main`, in one pull request
per repository that never automerges. Check that every entry still resolves at
the new commit before merging, because Renovate can't. Unpinned entries follow
the lockfile and `mise run apm:update-global` instead.

If a machine still has direct installs of plugins APM now delivers, remove them
with `claude plugin uninstall <plugin>@<marketplace>` so Claude doesn't load two
copies. The native plugins in `ai/agents.yml` and `agents/agents.yml` (including
`gitops-skills`) aren't installed by `mise install`; use
`install-agent-plugins.ps1`.

Claude Code registers a new APM plugin marketplace on its first start and loads
the plugins' skills from the next one (for example
`/mattpocock-skills:grill-me`).

### Platform config layering

macOS- and Linux-only `[dotfiles]`/`[bootstrap.*]` entries live in sibling
files named `config.<platform>.toml` (mise would also read
`config.<platform>-<arch>.toml`, but no architecture-specific file exists),
following mise's own [platform config-file
convention](https://mise.jdx.dev/configuration/environments.html#platform-environments):

| File | Loaded on |
| --- | --- |
| `config.toml` | every platform |
| `config.macos.toml` | macOS |
| `config.linux.toml` | Linux (including WSL — mise reports WSL as plain `linux`, there's no separate WSL platform) |
| `config.windows.toml` | Windows |

**Platform discovery must be enabled before mise reads its regular config**,
using `MISE_AUTO_ENV=1` or `auto_env = true` in `miserc.toml`. Setting
`auto_env = true` in `config.toml`'s `[settings]` is not sufficient by
itself. `.zshrc` and `.bashrc` both
`export MISE_AUTO_ENV=1` ahead of `mise activate`; `install.sh` and
`setup/setup-macos.sh` export it too, since their own `mise trust`/`mise
bootstrap` calls need to see the platform-only entries. On Windows, mise
uses the tracked `miserc.toml` through the config-directory junction. The
installers link the same file on Linux and macOS; it enables `auto_env` and
`env_conf_d` before `config.toml` is read.

### The one bootstrap symlink

Every other symlink in this repo is declared in `[dotfiles]` and applied by
`mise bootstrap`/`mise dotfiles apply` — except one: `~/.config/mise` itself
can't be, because it's the file `[dotfiles]` lives in. mise has to already
be pointed at this repo's config before it can read the table that would
otherwise create that link — a chicken-and-egg case. Each OS's entry-point
script creates this one symlink by hand, before calling into mise at all:

- macOS / Linux: `ln -s <repo>/.config/mise ~/.config/mise` (`link_mise_config()` in `install.sh` and `setup/setup-macos.sh`)
- Windows: `New-Item -ItemType Junction -Path $MiseConfigHome -Value $MiseConfigRepo` in `setup/setup.ps1`

All three handle re-runs: an existing correct link is a no-op, a stale/wrong
link gets relinked, and a real directory in the way gets moved aside
(backed up, timestamped) rather than deleted.

### Who owns what

| Table | Scope | Owns |
| --- | --- | --- |
| `[tools]` (`config.toml`) | every platform | CLI tools mise/aqua can install directly — pinned versions |
| `[dotfiles]` (`config.toml` + platform layers) | symlinks/copies from repo → `$HOME`, gated per-platform via the layering above | `.zshrc`, `~/.ssh`, `~/.gitconfig` (seeded once, then machine-owned), `.gitconfig.local` (template, every OS), `starship.toml`, `~/.config/powershell`, macOS-only entries (karabiner, linearmouse, 1Password SSH agent), Linux-only entries (`.wslrc`) |
| `[bootstrap.packages]` (`config.macos.toml`) | macOS only | Homebrew **formulae** mise's registry can't provide, Homebrew **casks** (`brew-cask:`, GUI apps) and Mac App Store apps (`mas:`) |
| `[bootstrap.settings.macos.*]` (`config.macos.toml`) | macOS only | Dock/Finder/keyboard/trackpad `defaults`, Open at Login items, per-app settings (Alcove, DockDoor, Thaw, LinearMouse) and the menu bar layout (icon order, "Allow in the Menu Bar", Control Center modules) |
| `[bootstrap.user]` (`config.macos.toml`) | macOS only | `login_shell` for `chsh` |

### Lockfile and version bumps

The lockfiles are committed — `[settings] lockfile = true` in
`config.toml`. mise keeps one lockfile per config file: `mise.lock` for
`config.toml`, `mise.macos.lock` and `mise.linux.lock` for the platform
layers. Refresh all three with every layer loaded, from `$HOME` so the
repo-local `mise.toml` stays out of it:

```sh
cd ~ && MISE_AUTO_ENV=1 mise -E linux lock -g
```

Without `MISE_AUTO_ENV=1` (and `-E linux` on a Mac), mise never reads the
platform layers, so it treats their tools as stale and prunes them from the
lockfiles. Renovate's lock refresh runs that way, so its PRs that bump a
platform-layer tool leave `mise.macos.lock`/`mise.linux.lock` behind; re-run
the command above after merging one. Tool versions are pinned directly in `[tools]` entries (e.g.
`gh = "2.96.0"`), not left floating. `renovate.json` scopes Renovate to mise
config files only (`enabledManagers: ["mise"]`, matching `mise.toml` and
`.config/mise/config.toml` file patterns) with `automerge: true` — Renovate,
not a human, opens (and merges) the version-bump PRs for everything in
`[tools]`.

## Tool table

Generated from the actual config files on this branch — not the epic's
pre-implementation draft, which used different names for a few tools (see
notes).

### mise `[tools]` — every platform (`.config/mise/config.toml`)

| Tool | Version | Notes |
| --- | --- | --- |
| `fzf` | 0.74.1 | |
| `uv` | 0.11.32 | |
| `jq` | 1.8.2 | |
| `yq` | 4.53.3 | |
| `sops` | 3.13.3 | |
| `age` | 1.3.1 | |
| `npm:@github/copilot` | 1.0.75 | |
| `dotnet:graphify-dotnet` | 0.7.0 | |
| `biome` | 2.5.5 | |
| `node` | 24.18.0 | |
| `dotnet` | 10.0.302 | |
| `github:microsoft/apm` | v0.26.0 | binary `apm` |
| `github:eljulians/skillfile` | v1.9.0 | binary `skillfile` |
| `gh` | 2.96.0 | aqua:cli/cli |
| `terraform` | 1.15.8 | aqua:hashicorp/terraform |
| `pulumi` | 3.254.0 | aqua:pulumi/pulumi |
| `kubectl` | 1.36.3 | aqua:kubernetes/kubernetes/kubectl |
| `helm` | 4.2.3 | aqua:helm/helm |
| `helmfile` | 1.7.1 | aqua:helmfile/helmfile |
| `kustomize` | 5.8.1 | aqua:kubernetes-sigs/kustomize |
| `kubeconform` | 0.8.0 | aqua:yannh/kubeconform |
| `flux2` | 2.9.3 | aqua:fluxcd/flux2 — installs the `flux` binary; the epic called this tool "flux", but the mise registry shorthand is `flux2` |
| `task` | 3.52.0 | aqua:go-task/task — installs the `task` binary; the epic called this "go-task" |
| `starship` | 1.26.0 | aqua:starship/starship |
| `zoxide` | 0.10.0 | aqua:ajeetdsouza/zoxide |
| `direnv` | 2.37.1 | aqua:direnv/direnv |
| `eza` | 0.23.5 | asdf:mise-plugins/mise-eza |
| `talosctl` | 1.13.7 | aqua:siderolabs/talos |
| `talhelper` | 3.1.15 | aqua:budimanjojo/talhelper |
| `mkcert` | 1.4.4 | aqua:FiloSottile/mkcert |
| `powershell` | 7.6.4 | replaces the old `brew "powershell/tap/powershell"` formula for general use — see the macOS login-shell caveat below for why a *separate* Homebrew `pwsh` also exists |
| `python` | 3.14.6 | replaces duplicated `brew "python"` entries |

The epic's tool table also listed `stern`; it does not appear in
`config.toml`'s `[tools]` on this branch — flagged as a discrepancy rather
than silently reconciled, since it wasn't possible to confirm from the repo
alone whether that was a deliberate drop.

### macOS packages (`.config/mise/config.macos.toml`, `[bootstrap.packages]`)

One list for both Macs: Homebrew formulae with no mise registry entry
(`brew:`), GUI apps (`brew-cask:`) and Mac App Store apps (`mas:<id>`),
grouped by purpose in the file itself, which is the definitive list.
`mise bootstrap` installs anything missing; `mise run mac:status` shows what
differs. Tools that *do* have a mise registry entry belong in `[tools]`
instead, even when Homebrew also has them.

PowerShell is not in this list: both everyday `pwsh` and the login shell
come from the mise-tool `powershell` pin; see
[Platform caveats](#platform-caveats).

### Keeping both Macs in sync

`setup/inventory/` has read-only tooling that inventories a Mac and reports
apps and tools that look unused, Homebrew formulae that mise already
provides, and drift from `[bootstrap.packages]`/`[tools]`. See
[setup/inventory/README.md](setup/inventory/README.md):

| Task | What it does |
| --- | --- |
| `mise run mac:inventory` | snapshot this Mac and write its report |
| `mise run mac:inventory:remote <host>` | snapshot the other Mac over SSH |
| `mise run mac:inventory:diff` | compare the two Macs |
| `mise run mac:status` | mise's view of drift from `[bootstrap.packages]` and `[tools]` |

Snapshots go to iCloud Drive (`mac-inventory/`), not this public repo.

### winget — Windows only (`setup/setup.ps1`)

No mise/aqua backend exists for these — see
[Platform caveats](#platform-caveats). Notable entries: `AgileBits.1Password`
(+ CLI), `GnuPG.Gpg4win`, `tailscale`, `Microsoft.VisualStudioCode` (+
Insiders), `Microsoft.AzureCLI`, `Microsoft.WindowsTerminal` (+ Preview),
`Docker.DockerDesktop`, browsers (Chrome, Firefox, Edge + betas),
`SlackTechnologies.Slack`, `Microsoft.Teams`, `Microsoft.PowerToys`,
`DEVCOM.JetBrainsMonoNerdFont`, and more. Every CLI tool that `[tools]`
already covers (jq, kubectl, helm, terraform, starship, zoxide, sops, gh,
python, powershell, ...) was deliberately removed from this list when it
was rewritten — `mise install` in the script above is what installs those
on Windows now. See the script's own `$WingetPackages` array for the
complete, current list and inline notes on unresolved trim candidates
(TortoiseGit, GitHub Desktop, browser betas, the NirSoft set).

## Platform caveats

These will bite if you don't know about them going in.

- **Windows has no `[bootstrap.packages]` winget backend.** A third-party
  mise-winget plugin was evaluated and rejected (see the `#73` spike,
  `docs/research/mise-bootstrap-plugins.md`) — the winget package list in
  `setup/setup.ps1` stays a plain PowerShell array, not a mise-declared
  table, and isn't tracked by `mise bootstrap status`.
- **Windows has no `[bootstrap.user]` / `login_shell`.** `chsh` is
  Unix-only. `setup/setup.ps1` never calls `mise bootstrap` at all — it
  calls `mise trust`, `mise dotfiles apply --yes`, and `mise install`
  individually, since those are the only three bootstrap phases that mean
  anything on Windows.
- **mise's `[dotfiles]` file symlinks fall back to *copying* on Windows** —
  a real file symlink needs `SeCreateSymbolicLinkPrivilege` (elevation or
  Developer Mode); a copy silently drifts from the repo the moment either
  side is edited. That's acceptable for files Windows or another tool owns
  after the first write (`~/.ssh`), but wrong for a file
  meant to be edited in place — which is exactly why the PowerShell
  profiles are **not** `[dotfiles]` entries at all. `setup/setup.ps1`
  instead writes a one-line stub at every profile path that dot-sources
  `profile.ps1` in this repo, so an edit there is live in the next shell
  with no copy to go stale. Directory entries (like `~/.config/mise`
  itself) still get a real junction, which Windows allows without
  elevation.
- **Platform config layering requires `MISE_AUTO_ENV=1` or an early
  `miserc.toml` setting** — see [Platform config layering](#platform-config-layering)
  above. Setting `auto_env = true` in `config.toml` alone is too late.
- **`~/.gitconfig` is this machine's own file, not a link into the repo.**
  mise seeds it once (`content` + `create_if_missing` in `config.toml`) with
  `[include] path = ~/dotfiles/git/gitconfig` and never touches it again,
  even with `--force`. So `git config --global` writes land there, never in
  the repo, and settings for one machine only (e.g. a work email and signing
  key) go below the include, where they win. `git config --global --list`
  only shows that file; use `git config --show-origin <key>` to see what
  actually applies. The setup scripts remove the old `~/.gitconfig` symlink
  from earlier versions so mise can seed the new file.
- **`~/.gitconfig.local` must be deployed before your first commit on a new
  machine, or git has no email configured.** Per `#65`/`#81`,
  `git/gitconfig` (the shared, committed file) intentionally carries only
  the default identity — the per-OS `git/gitconfig.<windows|darwin|linux|wsl>`
  files layer on top, pulled in via `git/gitconfig`'s
  `[include] path = ~/.gitconfig.local`. That `.gitconfig.local` is rendered
  by one `[dotfiles]` template entry in `config.toml`
  (`git/gitconfig.local.tera`), which picks the file by `os()` and detects
  WSL from the kernel release — so it only exists after bootstrap has
  actually run once.
- **The macOS login shell is mise's own pwsh, via a stable path.**
  `config.macos.toml`'s `[bootstrap.user]` points `login_shell` at
  `~/.local/share/mise/installs/powershell/latest/pwsh`: the real binary
  (not a shim, so login never runs mise), which follows `[tools]` version
  bumps through mise's `latest` symlink. It is Microsoft's self-contained
  build, so no Homebrew `dotnet` is involved. Bootstrap sets the login shell
  *before* installing `[tools]`, so a `pre-user` hook in `config.macos.toml`
  runs `mise install powershell` just before it, and one `mise bootstrap`
  covers it. If mise's installs are ever wiped, point the terminal at
  `/bin/zsh` and `chsh -s /bin/zsh`. (This used to be the Homebrew `powershell` cask, which
  Homebrew removed in 2026-11.)
- **Linux deliberately has no `[bootstrap.user]` / `login_shell`.**
  Codespaces hardcodes `$SHELL=/bin/bash` for every terminal regardless of
  `/etc/passwd`, and there's no established Homebrew-equivalent
  mise-independent `pwsh` binary on Linux — both reasons are documented in
  `config.linux.toml`'s header.
- **There are no architecture-specific config files.** The login shell
  used to live in `config.macos-arm64.toml`; it moved to `config.macos.toml`
  once it pointed at a path that is the same on Apple Silicon and Intel.
  Intel Macs are still unverified.

## Common operations

**Re-run bootstrap** (safe, idempotent, on any OS — declarative steps
converge, already-correct state is skipped):

```sh
setup/setup-macos.sh   # macOS
./install.sh           # Linux / Codespaces / Coder / WSL
```

```powershell
setup\setup.ps1        # Windows
```

**Clean up old branches** — deletes local branches of `~/dotfiles` whose work
is already merged, squash merges included. It saves them under
`.git/branch-backups` first and never touches a branch checked out in a
worktree:

```sh
mise run dotfiles:clean-branches -WhatIf            # only list them
mise run dotfiles:clean-branches                    # delete the merged ones
mise run dotfiles:clean-branches -IncludeUnmerged   # delete the rest too
```

Branches made before 2026-12-30 still carry the history that was rewritten
that day, so delete them and never push them.

**Check for drift** without changing anything:

```sh
mise bootstrap status          # aggregate: packages, dotfiles, tools, etc.
mise dotfiles status           # just the [dotfiles] table
mise bootstrap macos defaults status   # macOS defaults only
```

**Add a tool** — edit the `[tools]` table in
`.config/mise/config.toml` (or `mise.toml` if it's genuinely repo-specific),
pin a version, then `mise install`. Renovate will take over future version
bumps for anything added to a mise-managed file (see
[Lockfile and version bumps](#lockfile-and-version-bumps)).

**Add a macOS default** — use the read-only capture helper instead of
guessing the domain/key/type by hand:

```sh
setup/capture-defaults.sh snapshot before
# ... change one thing in System Settings ...
setup/capture-defaults.sh snapshot after
setup/capture-defaults.sh diff before after
setup/capture-defaults.sh type <domain> <key>   # confirm the true stored type
```

Then encode the result in `.config/mise/config.macos.toml`'s
`[bootstrap.settings.macos.*]` tables. This script never runs `defaults write` or
`defaults delete` — it only reads and diffs.

**Capture an app's settings** — for a whole third-party app rather than one
key, print its plist as a ready-to-paste TOML block (read-only; it drops
window positions, updater state, licences, tokens and Mac-local ids):

```sh
setup/capture-app-defaults.py com.ethanbills.DockDoor
```

Replace that app's `[bootstrap.settings.macos.defaults."<bundle-id>"]` block
in `config.macos.toml` with the output, and read it before committing: this
repo is public.

`setup/capture-app-defaults.py --write` refreshes those blocks and the
generated `menu bar layout` region in place (a launchd agent does it daily);
it never commits, so review `git diff` before you do.

**Thaw's layout and appearance** — which section each menu bar icon sits
in, the bar's appearance and shortcuts aren't plain preferences, so they
travel in Thaw's saved profiles: `~/Library/Application Support/Thaw/Profiles`
is a link to `thaw/Profiles` in this repo. After changing them, save the
profile in Thaw (Settings > Profiles) and commit. Bootstrap restores the
files; `mise run mac:thaw-profile` then applies the profile, and
`mise run mac:defaults` does the same at the end of its run when Thaw's
layout or appearance differs from it. Both run a Shortcut named
"Apply Thaw Profile", which you make once in Shortcuts: add Thaw's "Apply
Menu Bar Profile" action and pick the profile. Without it `mac:defaults`
reports what differs and you apply the profile in Thaw's Settings > Profiles.
(Thaw's `thaw://apply-profile` link doesn't work from a shell.)

**Apply settings and see them** — `mise bootstrap macos defaults apply` never
stops or restarts anything. Thaw, menu bar icons and the Dock only read
their settings at launch, and an app that is running while its settings change
can write its old values back when it quits. `mise run mac:defaults` quits the
running apps whose values will change, applies, reopens them, and restarts
Dock/Finder/Control Center (`--dry-run` previews). Apps are asked to quit, not
killed, so one with unsaved work may prompt; `--menu-bar-only` leaves apps
with windows open and lists them instead.

**Roll back the pwsh login shell** (macOS) back to zsh:

```sh
chsh -s /bin/zsh
```

zsh stays listed in `/etc/shells` and fully dotfiles-managed regardless —
this doesn't touch `.zshrc`, `.zprofile`, or remove zsh from `/etc/shells`.

## Status

This migration is tracked as epic
[#61](https://github.com/david-driscoll/dotfiles/issues/61). Everything
described above reflects `master` as of this PR. Still open, not yet
reflected in any script:

- [#89](https://github.com/david-driscoll/dotfiles/pull/89) (closes #83) —
  a single idempotent mise task for the 10 `gh` CLI extensions. Until it
  merges, the repo-local `mise.toml`'s `gh-extensions`/`gh-mcp` tasks only
  install one of the ten (`shuymn/gh-mcp`).
- [#91](https://github.com/david-driscoll/dotfiles/pull/91) — an optional
  macOS launchd agent for periodic `mise up`/drift checks. Not installed by
  any script today.
- [#90](https://github.com/david-driscoll/dotfiles/issues/90) — restoring
  Azure CLI extension installation (`az extension add`) as a single mise
  task, mirroring #89's pattern. Not started; `az extension add` isn't run
  anywhere in this repo today.
