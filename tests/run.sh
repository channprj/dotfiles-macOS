#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)

cd "$REPO_ROOT"

for command_name in bash zsh jq expect; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'FAIL: required test command is missing: %s\n' "$command_name" >&2
    exit 127
  fi
done

bash_files=(
  install.sh
  uninstall.sh
  lib/links.sh
  lib/transaction.sh
  lib/github-signing-key.sh
  lib/vendor-installer.sh
  scripts/check.sh
  scripts/check-secrets.sh
  tests/install_test.bash
  tests/iterm_session_restore_test.bash
  utilities/iterm-session-restore.sh
  utilities/auto-update.sh
  utilities/agent-memory.sh
  utilities/tailscale-recovery.sh
  tests/agent_memory_test.bash
  tests/auto_update_test.bash
  tests/tailscale_recovery_test.bash
  tests/git_ssh_signing_test.bash
  tests/fixtures/fake-brew
  tests/fixtures/fake-curl
  tests/lazyvim_test.sh
  tests/run.sh
)

/bin/bash -n "${bash_files[@]}"
/bin/sh -n git/ssh-signing/ssh-keygen
for zsh_file in sh/.zshenv sh/.zprofile sh/.zshrc sh/.zshalias sh/.zshexec sh/.zshfunc sh/.zsh-welcome tests/hsa_test.zsh tests/shell_startup_test.zsh tests/zshfunc_test.zsh tests/gh_account_test.zsh tests/corp_gitconfig_test.zsh; do
  /bin/zsh -n "$zsh_file"
done

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -x -S warning "${bash_files[@]}" git/ssh-signing/ssh-keygen
elif [[ "${DOTFILES_REQUIRE_SHELLCHECK:-0}" == 1 ]]; then
  printf '%s\n' 'FAIL: ShellCheck is required (brew install shellcheck)' >&2
  exit 127
else
  printf '%s\n' 'SKIP: ShellCheck is not installed (brew install shellcheck)' >&2
fi

DOTFILES_WELCOME_SELF_CHECK=1 /bin/zsh -c 'source sh/.zsh-welcome'
/bin/zsh tests/shell_startup_test.zsh
/bin/zsh tests/hsa_test.zsh
/usr/bin/expect tests/hsa_prompt_test.exp
/bin/zsh tests/zshfunc_test.zsh
/bin/zsh tests/gh_account_test.zsh
/bin/zsh tests/corp_gitconfig_test.zsh
/bin/bash tests/git_ssh_signing_test.bash
/bin/bash tests/install_test.bash
/bin/bash tests/iterm_session_restore_test.bash
/bin/bash tests/auto_update_test.bash
/bin/bash tests/agent_memory_test.bash
/bin/bash tests/tailscale_recovery_test.bash
/bin/bash tests/lazyvim_test.sh
python3 -B tests/grok_statusline_test.py
python3 -B agents/install_skills.py self-test

printf '%s\n' 'PASS: all deterministic dotfiles tests passed'
