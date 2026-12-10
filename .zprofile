# The following lines were added by Docker Desktop to add commands to your PATH.
export PATH="$PATH:/Users/david/.docker/bin"
# End of Docker Desktop section.

export PATH="$HOME/.jetbrains:$HOME/.dotnet/tools:$PATH"
export STARSHIP_CONFIG=~/dotfiles/starship.toml

alias cls=clear
# Only where Insiders is installed: zsh's `which` prints "not found" to
# stdout, so an unguarded alias would replace a working `code` (e.g. the
# VS Code remote CLI in a Coder workspace) with that text.
if (($+commands[code-insiders])); then
	alias icode=$(which code-insiders)
	if (($+commands[code])); then
		alias vscode=$(which code)
		alias rcode=$(which code)
	fi
	alias code=$(which code-insiders)
fi

if type brew &>/dev/null; then
	FPATH=$(brew --prefix)/share/zsh/site-functions:$FPATH

	autoload -Uz compinit
	compinit
fi

bindkey -M emacs '\e\e' kill-whole-line
