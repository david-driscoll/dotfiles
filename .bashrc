# ~/.bashrc: executed by bash(1) for non-login shells.
# see /usr/share/doc/bash/examples/startup-files (in the package bash-doc)
# for examples

# If not running interactively, don't do anything
case $- in
*i*) ;;
*) return ;;
esac

# mise (https://mise.run) installs to ~/.local/bin by default. Most distros'
# default /etc/skel/.profile adds ~/.local/bin to PATH, but this file
# replaces ~/.bashrc wholesale (see #64/[dotfiles]) so that default doesn't
# apply here — make it explicit instead of relying on it. Without this,
# `command -v mise` below never finds mise on a bare Linux image (Codespaces,
# Coder), and `mise activate`/its shims (~/.local/share/mise/shims) never
# make it onto PATH for future shells. (#68)
PATH=$HOME/.local/bin:$PATH
PATH=$HOME/.dotnet/tools:$PATH
PATH=$HOME/.jetbrains:$PATH
if (which pwsh >/dev/null); then
    PATH=$(pwsh -nop -c "(\$ENV:PATH.Split(':') | where { -not \$_.Contains('powershell') }) -join ':'")
fi

# Remove any existing mise paths before activating
PATH=$(echo $PATH | tr ':' '\n' | grep -v "mise" | paste -sd: -)

# Enables mise's platform config-file layering (config.macos.toml /
# config.linux.toml alongside .config/mise/config.toml) so [dotfiles]
# entries can be scoped per-OS. Must be a real env var, not just
# settings.auto_env in the toml — see that file for why. (#64)
export MISE_AUTO_ENV=1
# mise installs .NET SDKs into DOTNET_ROOT when one is inherited, and Homebrew's
# pwsh wrapper exports DOTNET_ROOT=<brew dotnet>/libexec to everything started
# from it, which sends `mise install` into the Homebrew Cellar. Pin mise to its
# own root, as profile.ps1 does for pwsh.
export MISE_DOTNET_ROOT="$HOME/.local/share/mise/dotnet-root"
if [ -x "$(command -v mise)" ]; then
    eval "$(mise activate bash)"
fi
# fnox is a mise tool, so it is only on PATH once mise is active.
if [ -x "$(command -v fnox)" ]; then
    eval "$(fnox activate bash)"
fi

load_completion() {
    local executable="$1"
    shift
    if ! command -v "$executable" >/dev/null 2>&1; then
        return
    fi
    MISE_AUTO_INSTALL=false "$@" 2>/dev/null
}

# don't put duplicate lines or lines starting with space in the history.
# See bash(1) for more options
HISTCONTROL=ignoreboth

# append to the history file, don't overwrite it
shopt -s histappend

# for setting history length see HISTSIZE and HISTFILESIZE in bash(1)
HISTSIZE=10000
HISTFILESIZE=20000

# check the window size after each command and, if necessary,
# update the values of LINES and COLUMNS.
shopt -s checkwinsize

# If set, the pattern "**" used in a pathname expansion cgontext will
# match all files and zero or more directories and subdirectories.
#shopt -s globstar

# make less more friendly for non-text input files, see lesspipe(1)
[ -x /usr/bin/lesspipe ] && eval "$(SHELL=/bin/sh lesspipe)"

# set variable identifying the chroot you work in (used in the prompt below)
if [ -z "${debian_chroot:-}" ] && [ -r /etc/debian_chroot ]; then
    debian_chroot=$(cat /etc/debian_chroot)
fi

# set a fancy prompt (non-color, unless we know we "want" color)
case "$TERM" in
xterm-color | *-256color) color_prompt=yes ;;
esac

# uncomment for a colored prompt, if the terminal has the capability; turned
# off by default to not distract the user: the focus in a terminal window
# should be on the output of commands, not on the prompt
#force_color_prompt=yes

if [ -n "$force_color_prompt" ]; then
    if [ -x /usr/bin/tput ] && tput setaf 1 >&/dev/null; then
        # We have color support; assume it's compliant with Ecma-48
        # (ISO/IEC-6429). (Lack of such support is extremely rare, and such
        # a case would tend to support setf rather than setaf.)
        color_prompt=yes
    else
        color_prompt=
    fi
fi

if [ "$color_prompt" = yes ]; then
    PS1='${debian_chroot:+($debian_chroot)}\[\033[01;32m\]\u@\h\[\033[00m\]:\[\033[01;34m\]\w\[\033[00m\]\$ '
else
    PS1='${debian_chroot:+($debian_chroot)}\u@\h:\w\$ '
fi
unset color_prompt force_color_prompt

# If this is an xterm set the title to user@host:dir
case "$TERM" in
xterm* | rxvt*)
    PS1="\[\e]0;${debian_chroot:+($debian_chroot)}\u@\h: \w\a\]$PS1"
    ;;
*) ;;

esac

# enable color support of ls and also add handy aliases
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
    alias ls='ls --color=auto'
    #alias dir='dir --color=auto'
    #alias vdir='vdir --color=auto'

    alias grep='grep --color=auto'
    alias fgrep='fgrep --color=auto'
    alias egrep='egrep --color=auto'
fi

# colored GCC warnings and errors
#export GCC_COLORS='error=01;31:warning=01;35:note=01;36:caret=01;32:locus=01:quote=01'

# some more ls aliases
alias ll='ls -alF'
alias la='ls -A'
alias l='ls -CF'

if [ -x "$(command -v fzf)" ]; then
    eval "$(load_completion fzf fzf --bash)"
fi
if [ -x "$(command -v uv)" ]; then
    eval "$(load_completion uv uv generate-shell-completion bash)"
fi
if [ -x "$(command -v yq)" ]; then
    eval "$(load_completion yq yq shell-completion bash)"
fi
if [ -x "$(command -v fnox)" ]; then
    eval "$(load_completion fnox fnox completion bash)"
fi
if [ -x "$(command -v sops)" ]; then
    eval "$(load_completion sops sops completion bash)"
fi
if [ -x "$(command -v copilot)" ]; then
    eval "$(load_completion copilot copilot completion bash)"
fi
if [ -x "$(command -v dotnet)" ]; then
    eval "$(load_completion dotnet dotnet completions script bash)"
fi
if [ -x "$(command -v gh)" ]; then
    eval "$(load_completion gh gh completion --shell bash)"
fi
if [ -x "$(command -v op)" ]; then
    eval "$(load_completion op op completion bash)"
fi
if [ -x "$(command -v pulumi)" ]; then
    eval "$(load_completion pulumi pulumi gen-completion bash)"
fi
if [ -x "$(command -v kubectl)" ]; then
    eval "$(load_completion kubectl kubectl completion bash)"
fi
if [ -x "$(command -v helm)" ]; then
    eval "$(load_completion helm helm completion bash)"
fi
if [ -x "$(command -v kustomize)" ]; then
    eval "$(load_completion kustomize kustomize completion bash)"
fi
if [ -x "$(command -v flux)" ]; then
    eval "$(load_completion flux flux completion bash)"
fi
if [ -x "$(command -v starship)" ]; then
    eval "$(load_completion starship starship completions bash)"
fi
if [ -x "$(command -v talosctl)" ]; then
    eval "$(load_completion talosctl talosctl completion bash)"
fi
if [ -x "$(command -v talhelper)" ]; then
    eval "$(load_completion talhelper talhelper completion bash)"
fi
if [ -x "$(command -v terraform)" ]; then
    complete -C "$(command -v terraform)" terraform
fi
if [ -x "$(command -v kubectl)" ]; then
    export PATH="$HOME/.krew/bin:$PATH"
fi

function set_win_title() {
    ssDirectory=$(starship module directory | sed -E "s/"$'\E'"\[([0-9]{1,3}((;[0-9]{1,3})*)?)?[m|K]//g")
    ssBranch=$(starship module git_branch | sed -E "s/"$'\E'"\[([0-9]{1,3}((;[0-9]{1,3})*)?)?[m|K]//g")

    echo -ne "\033]0; $ssDirectory$ssBranch \007"
}
# shellcheck disable=SC2034
starship_precmd_user_func="set_win_title"

export STARSHIP_CONFIG=~/dotfiles/starship.toml
export COPILOT_CUSTOM_INSTRUCTIONS_DIRS=~/dotfiles/ai
# Both are mise tools: on a fresh workspace where `mise bootstrap` hasn't
# installed them (yet), skip rather than erroring on every new shell.
if [ -x "$(command -v starship)" ]; then
    eval "$(starship init bash)"
fi
if [ -x "$(command -v zoxide)" ]; then
    eval "$(zoxide init bash)"
fi
# eval $(gpg-agent --daemon)
export GPG_TTY=$(tty)

# Add an "alert" alias for long running commands.  Use like so:
#   sleep 10; alert
alias alert='notify-send --urgency=low -i "$([ $? = 0 ] && echo terminal || echo error)" "$(history|tail -n1|sed -e '\''s/^\s*[0-9]\+\s*//;s/[;&|]\s*alert$//'\'')"'

# Alias definitions.
# You may want to put all your additions into a separate file like
# ~/.bash_aliases, instead of adding them here directly.
# See /usr/share/doc/bash-doc/examples in the bash-doc package.

if [ -f ~/.bash_aliases ]; then
    . ~/.bash_aliases
fi

# enable programmable completion features (you don't need to enable
# this, if it's already enabled in /etc/bash.bashrc and /etc/profile
# sources /etc/bash.bashrc).
if ! shopt -oq posix; then
    if [ -f /usr/share/bash-completion/bash_completion ]; then
        . /usr/share/bash-completion/bash_completion
    elif [ -f /etc/bash_completion ]; then
        . /etc/bash_completion
    fi
fi

if [[ $(grep microsoft /proc/version) ]]; then
    . ~/.wslrc
fi

# add Pulumi to the PATH
export PATH=$PATH:$HOME/.pulumi/bin

# Only present on machines where some other installer (rustup, uv's own
# curl installer, etc.) dropped this file — nothing in this repo writes it.
# Was previously sourced unconditionally, which errors on any box (e.g. a
# fresh Codespace/Coder Linux box) where it doesn't exist. (#68)
[ -f "$HOME/.local/bin/env" ] && . "$HOME/.local/bin/env"

# Added by LM Studio CLI (lms)
export PATH="$PATH:$HOME/.lmstudio/bin"
# End of LM Studio CLI section

# Added by ToolHive UI - do not modify this block
export PATH="$HOME/.toolhive/bin:$PATH"
# End ToolHive UI
