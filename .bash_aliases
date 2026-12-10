# shellcheck disable=SC2139 # aliases resolve the VS Code path once, on purpose
alias cls=clear

# VS Code launchers, matching .zprofile and the PowerShell profile: `code` and
# `icode` open Insiders, `vscode` and `rcode` open stable. Only set where the
# executable exists: an alias to a missing one would be empty, and an empty
# `code` alias silently does nothing instead of running the VS Code remote
# CLI a Coder workspace provides. printf %q quotes paths with spaces, such as
# WSL's /mnt/c/Program Files/... (what the old $WT_SESSION branch was for).
_code_stable="$(type -P code || true)"
_code_insiders="$(type -P code-insiders || true)"
if [ -n "$_code_insiders" ]; then
    alias icode="$(printf '%q' "$_code_insiders")"
    alias code="$(printf '%q' "$_code_insiders")"
fi
if [ -n "$_code_stable" ]; then
    alias vscode="$(printf '%q' "$_code_stable")"
    alias rcode="$(printf '%q' "$_code_stable")"
fi
unset _code_stable _code_insiders
