# fnox setup

The repository pins fnox **v1.50.0**, the current baseline/latest stable reviewed for this setup ([release notes](https://github.com/jdx/fnox/releases/tag/v1.50.0)). This release makes provider-setting resolution failures visible even when `if_missing` is `warn` or `ignore`; run `fnox check --strict` to make warnings fail validation.

## Persona stores and secret sync

`mise bootstrap` prepares the selected persona and declares these links in
`~/.config/mise/conf.d/persona/mise.local.toml`. **mise dotfiles creates the links**;
on Windows the task defers that step to an administrator's `mise dot apply`.
Generated fnox TOML files include `#:schema https://fnox.jdx.dev/schema.json`
for editor completion and validation.

| User configuration | Source or ownership |
| --- | --- |
| `~/.config/fnox/config.toml` | Generated machine-owned write target: backend defaults, persona providers, age identities, saved secrets and sync caches |
| `~/.config/fnox/config.global.toml` | Symlink to shared `.config/fnox/config.toml` |
| `~/.config/fnox/config.local.toml` | Symlink to curated `personas/<persona>.fnox.toml` |
| `~/.config/fnox/providers.local.toml` | This persona's providers, rendered by mise from `personas/templates/fnox-providers.local.toml.tera`; the machine-owned root imports it first |
| `~/.config/fnox/backend.local.toml` | Symlink to `.config/fnox/backends/<backend>.toml` |

The machine-owned root directly imports `config.global.toml` and `config.local.toml`:
fnox v1.50.0 loads global imports only one level deep,
so imports in the shared file alone are not sufficient. Persona stores use a
top-level `[secrets]` table; the selected symlink determines the active store. Neither
persona apply nor mise sets `FNOX_PROFILE`. Project `[secrets.fnox]`
declarations can use the merged configuration; current mise ignores `[secrets.fnox]` in
global configuration. See the upstream
[global loader](https://github.com/jdx/fnox/blob/v1.50.0/crates/fnox-core/src/config.rs#L1351).
Persona provider settings override backend defaults in the generated root.
If `FNOX_PROFILE` remains set in an existing shell from a previous setup,
unset it or restart the activated shell after reapplying the persona.

With the persona applied, fnox's native `--global` writes stay in the regular,
machine-owned `config.toml`, outside the repository:

```powershell
fnox set --global API_TOKEN --provider age
fnox sync --global
```

`set` without a value prompts securely or reads stdin. `sync` retains provider
references and adds age-encrypted caches alongside them, including when syncing
references imported from the persona file. To share a reference across machines,
manually copy its secret entry into the symlinked `config.local.toml`, omitting
its `.sync` block so each machine re-syncs it. Root entries override imported
entries; remove a root override manually when an edited shared reference should
take effect on that machine. See upstream
[`set`](https://github.com/jdx/fnox/blob/v1.50.0/src/commands/set.rs#L310)
and [`sync`](https://github.com/jdx/fnox/blob/v1.50.0/src/commands/sync.rs#L276).
Persona stores may contain provider references and ciphertext, but must not
contain plaintext secret values: fnox `default` entries are plaintext.

Apply copies a legacy `.config/fnox/personas/<persona>.toml` store into
`personas/<persona>.fnox.toml` if the new file does not exist, leaving the old
file untouched. It removes former managed imports (including `config.local.toml`,
which would now be a self-import), preserving custom imports and their order.
It merges previously named-profile secrets into the persona's root secrets
table and preserves sync caches. It renames `SOPS_AGE_KEY_FILE` to `SOPS_AGE_KEY`
and removes `as_file`. Apply preserves machine-local secrets and sync caches on
same-persona reapply; a changed SOPS provider/reference invalidates only that
key's old cache. Existing root files and regular link targets are backed up as
`*.persona-backup-<id>`. A former root symlink is detached before generating the
machine-owned file; existing persona entries remain in the persona store.
No machine-local secrets are automatically promoted to the repository.
On persona switches, the previous root is retained in a local backup rather
than carried into the new persona. Copy entries back from that backup manually
when returning to a persona. `persona:reset` also backs up the machine root
before restoring regular bootstrap files, and never clears saved persona secrets.

On Windows, run the targeted `mise dot apply` command printed by `persona:apply`
in an administrator PowerShell window. It updates only the three fnox links.
Before using `fnox --global`, verify the three link targets are `SymbolicLink`s
and `config.toml` is a regular file. mise can fall back to copies, which do not
keep curated persona references connected to the repository.
`persona:reset` likewise prints a command to restore the base links.

## On-demand SOPS key

The generated machine-owned root defines `SOPS_AGE_KEY` from the persona's
`secret_backend` and `secret_key`: `1password` maps to provider `op`, `bitwarden`
to `bitwarden`, and `gopass` to `gopass`. No file-secret materialization is used.
The global mise environment always includes:

```toml
SOPS_AGE_KEY_CMD = "fnox get SOPS_AGE_KEY"
```

SOPS retrieves the key only when needed. For `local`, the secret references the
bootstrapped persona keychain entry; when the keychain is unavailable, apply
stores the key as age ciphertext instead. That fallback still needs an
independently available age identity (for example `~/.config/fnox/age.txt` or
`FNOX_AGE_KEY`) and cannot decrypt itself.

## Audit and daemon cache

Both global config variants enable `[audit]`. The local JSON-lines audit records secret names, commands, profiles, providers, and cache status—not values, command lines, or environment contents. fnox creates the log with mode `0600`, but it is **not tamper-proof**: anything running as your account can edit or delete it, and reads outside fnox are not recorded. Keep the default in fnox's state directory (`fnox audit --path` shows the location); for stronger retention, forward it to a separately controlled log collector. [Audit log docs](https://fnox.jdx.dev/guide/audit.html)

The daemon remains enabled with an 8-hour idle timeout. `cache_ttl = "30m"` is sliding (a read restarts it); `max_cache_ttl = "4h"` is absolute. Whichever expires first causes the next read to resolve the provider again, potentially prompting for 1Password/SSO or age identity access. `fnox get --refresh NAME` and `fnox exec --refresh NAME -- ...` can refresh one named value before its TTL; other cached values remain unaffected. These limits reduce cache residency; they do not rotate or revoke a value already read. Use `fnox exec --redact -- ...` only for a command whose piped or redirected output needs protection; terminals are not redacted, and this is not a sandbox. `fnox scan --values` is an optional value-aware check; it resolves configured secrets but only reports matching file paths/names. Do not install a hook unless separately wanted. [Daemon cache](https://fnox.jdx.dev/guide/daemon.html) · [exec redaction](https://fnox.jdx.dev/cli/exec.html) · [scan](https://fnox.jdx.dev/cli/scan.html)

## Files and age identities

Use fnox `[files]` only in the user-level global config and only for a file you explicitly intend to manage as an encrypted secret; do not put machine-local credentials in shared project config. `fnox files write` replaces whatever is at a target path, including a symlink (it does not follow the link). Back up the current target and confirm how to restore it before the first write; removing the fnox entry does not restore overwritten contents. [Files docs](https://fnox.jdx.dev/cli/files.html) · [write behavior](https://fnox.jdx.dev/cli/files/write.html)

The persona age provider decrypts with the age key `secret_key` names in the
persona's vault. `local` personas use the bootstrapped OS keychain entry, else a
matching local identity file. When the vault is offline or locked, set
`FNOX_AGE_IDENTITY=keychain` to use the keychain copy. Age-encrypted values
cannot bootstrap their own decryption; retain an independently available
identity or recover the keychain entry first. Existing manual key files are not
moved or deleted. [Age provider](https://fnox.jdx.dev/providers/age.html) · [Touch ID and sync](https://fnox.jdx.dev/guide/sync.html#touch-id-and-the-daemon)

Post-quantum (`age1pq1...`) and classic recipients cannot be mixed in one age
ciphertext. When a persona lists any post-quantum key, `persona:apply` writes only
the post-quantum keys to `[providers.age.recipients]` and reports the classic
labels it omitted. Every key in this repository is now post-quantum; the classic
`neo` admin key has been retired.
Decrypting with an `AGE-SECRET-KEY-PQ-1...` identity requires a fnox release that
includes [jdx/fnox#1297](https://github.com/jdx/fnox/pull/1297) (newer than
1.51.0); older fnox rejects an identity file containing a post-quantum key.
Upgrade fnox on every machine before switching, then run `fnox reencrypt -p age`.
SOPS-encrypted persona files are unaffected because SOPS wraps the data key for
each recipient separately.

For a read-only survey of common local credential files, use [`scripts/assess-local-secret-files.ps1`](scripts/assess-local-secret-files.ps1). It reports only paths, statuses, and heuristic indicator classes; it skips recognized `.env`, private-key, and age-identity paths without reading them. Supply only non-key configuration files as additional paths. Findings do not determine whether another file is safe or appropriate to migrate.
