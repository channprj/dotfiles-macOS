# Environment shared by interactive and non-interactive Zsh processes.
# Keep this file quiet: prompts, completions, and command hooks belong in .zshrc.

# Force an English locale regardless of what the terminal or system region
# hands down (macOS passes LANG=ko_KR.UTF-8 here).
export LANG="en_US.UTF-8"
export LC_ALL="en_US.UTF-8"
export GOPATH="${GOPATH:-$HOME/go}"
export GOENV_ROOT="${GOENV_ROOT:-$HOME/.goenv}"
export PYENV_ROOT="${PYENV_ROOT:-$HOME/.pyenv}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk-bundle}"
export BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
export PNPM_HOME="${PNPM_HOME:-$HOME/Library/pnpm}"
export ENABLE_BACKGROUND_TASKS="${ENABLE_BACKGROUND_TASKS:-1}"

# Ctrl+G in Claude Code, Codex, and Grok opens $VISUAL, then $EDITOR.
# `mdner` is bin/mdner. Login shells (`zsh -lc`) source this file and not .zshrc.
export EDITOR="mdner --wait"
export VISUAL="mdner --wait"

# Zsh keeps PATH and the `path` array synchronized. The uniqueness attribute
# preserves the incoming system PATH while removing duplicate entries.
typeset -U path PATH
path=(
  # Antigravity CLI (agy) and other user-local installs land here.
  "$HOME/.local/bin"
  "$HOME/bin"
  "$HOME/.opencode/bin"
  "$HOME/.cargo/bin"
  "$HOME/.npm-global/bin"
  "$BUN_INSTALL/bin"
  "$PNPM_HOME"
  "$GOENV_ROOT/bin"
  "$GOPATH/bin"
  "$ANDROID_HOME/tools"
  "$ANDROID_HOME/platform-tools"
  # pyenv and its shims must precede Homebrew/system Python in non-interactive
  # shells too; interactive initialization still lives in .zshrc.
  "$PYENV_ROOT/bin"
  "$PYENV_ROOT/shims"
  "/opt/homebrew/bin"
  "/opt/homebrew/sbin"
  "/opt/homebrew/opt/libpq/bin"
  "/usr/local/bin"
  "/usr/local/sbin"
  $path
)

[[ -d "/Applications/Keybase.app/Contents/SharedSupport/bin" ]] &&
  path+=("/Applications/Keybase.app/Contents/SharedSupport/bin")
# Pulumi's installer puts its CLI here; skip it on machines without Pulumi.
[[ -d "$HOME/.pulumi/bin" ]] && path+=("$HOME/.pulumi/bin")
# Grok's installer puts its CLI here; share it with non-interactive shells.
[[ -d "$HOME/.grok/bin" ]] && path+=("$HOME/.grok/bin")

export PATH
[[ -r "$HOME/.cargo/env" ]] && source "$HOME/.cargo/env"

# ~/workspace/corp after symlink resolution, matching gh's account switch.
_dotfiles_in_corporate_workspace() {
  local corporate_root="${HOME}/workspace/corp"
  corporate_root="${corporate_root:A}"
  local pwd_physical="${PWD:A}"
  [[ "$pwd_physical" == "$corporate_root" || "$pwd_physical" == "$corporate_root/"* ]]
}

# Directory git treats as its startup directory. Later -C paths win, and a
# relative -C is resolved from the previous one. Other global options that
# take a value are skipped so they are not mistaken for the command.
_dotfiles_git_startup_dir() {
  local dir="$PWD"
  local take_next=0
  local arg
  for arg in "$@"; do
    if (( take_next )); then
      if (( take_next == 1 )); then
        if [[ "$arg" == /* ]]; then
          dir="$arg"
        else
          dir="${dir%/}/$arg"
        fi
      fi
      take_next=0
      continue
    fi
    case "$arg" in
      -C) take_next=1 ;;
      -c|--git-dir|--work-tree|--namespace|--super-prefix|--config-env|--exec-path)
        take_next=2
        ;;
      --) break ;;
      -*) ;;
      *) break ;;
    esac
  done
  print -r -- "${dir:A}"
}

# Select the GitHub account when gh runs, including in non-interactive Zsh.
gh() {
  emulate -L zsh

  if ! whence -p gh >/dev/null; then
    print -u2 "gh: GitHub CLI is not installed or not in PATH"
    return 127
  fi

  # Explicit credentials and authentication management remain under user control.
  if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ||
        ( "${1:-}" == auth && "${2:-}" != status ) ]]; then
    command gh "$@"
    return $?
  fi
  case "${1:-}" in
    '' | help | --help | -h | --version | version | completion)
      command gh "$@"
      return $?
      ;;
  esac

  local github_host="${GH_HOST:-github.com}"
  local previous_arg="" arg
  for arg in "$@"; do
    if [[ "$previous_arg" == --hostname ||
          ( "$1" == auth && "$previous_arg" == -h ) ]]; then
      github_host="$arg"
    fi
    [[ "$arg" == --hostname=* ]] && github_host="${arg#*=}"
    previous_arg="$arg"
  done
  if [[ "${github_host:l}" != github.com ]]; then
    command gh "$@"
    return $?
  fi

  local github_user=channprj
  if _dotfiles_in_corporate_workspace; then
    github_user="$(command git config --file "${HOME}/.gitconfig-corp" --get credential.https://github.com.username 2>/dev/null)" || github_user=""
    if [[ -z "$github_user" ]]; then
      print -u2 "gh: set credential.https://github.com.username in ~/.gitconfig-corp"
      return 1
    fi
  fi

  local active_user=""
  active_user="$(command gh config get user --host github.com 2>/dev/null)" || active_user=""
  if [[ "$active_user" != "$github_user" ]]; then
    command gh auth switch --hostname github.com --user "$github_user" >/dev/null || return $?
  fi

  # Show the stored accounts normally when inspecting authentication status.
  if [[ "$1" == auth ]]; then
    command gh "$@"
    return $?
  fi

  # Pin this process to its account if another terminal switches the shared config.
  local github_token=""
  github_token="$(command gh auth token --hostname github.com --user "$github_user")" || return $?
  if [[ -z "$github_token" ]]; then
    print -u2 "gh: no saved token for $github_user; run gh auth login --hostname github.com"
    return 1
  fi
  GH_TOKEN="$github_token" command gh "$@"
}

# Repositories under ~/workspace/corp already include ~/.gitconfig-corp via
# includeIf. Apply that same file to every git command whose working directory
# is there, including `git config` and `git init` before a repository exists.
git() {
  emulate -L zsh

  local startup corporate_root
  if [[ ! -r "${HOME}/.gitconfig-corp" ]]; then
    command git "$@"
    return $?
  fi
  startup="$(_dotfiles_git_startup_dir "$@")"
  corporate_root="${HOME}/workspace/corp"
  corporate_root="${corporate_root:A}"
  if [[ "$startup" != "$corporate_root" && "$startup" != "$corporate_root/"* ]]; then
    command git "$@"
    return $?
  fi

  local count="${GIT_CONFIG_COUNT:-0}"
  if [[ -z "$count" || -n "${count//[0-9]/}" ]]; then
    count=0
  fi
  local key="GIT_CONFIG_KEY_${count}"
  local value_name="GIT_CONFIG_VALUE_${count}"
  (
    export GIT_CONFIG_COUNT=$((count + 1))
    export "$key=include.path"
    export "$value_name=${HOME}/.gitconfig-corp"
    command git "$@"
  )
}

# Cap local Vitest so one suite cannot take every core on this Mac.
[[ -r "$HOME/.config/local-vitest-cap.zsh" ]] && source "$HOME/.config/local-vitest-cap.zsh"

# Send `git config --global` to a private file when one exists. That file
# includes the symlinked ~/.gitconfig, so installer rewrites stay out of it.
[[ -r "$HOME/.config/git/global" ]] &&
  export GIT_CONFIG_GLOBAL="$HOME/.config/git/global"
