#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/links.sh
source "$REPO_ROOT/lib/links.sh"
ALL_LINK_COUNT=$((${#LINKS_DEFAULT[@]} + ${#LINKS_TERMINAL[@]} + ${#LINKS_GNUPG[@]} + ${#LINKS_BREW[@]}))
TEST_ROOT=$(mktemp -d /tmp/dotfiles-install-test.XXXXXX)
trap 'rm -rf -- "$TEST_ROOT"' EXIT
export DOTFILES_SKIP_GITHUB_SIGNING_KEY=1

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local message="$3"

  [[ "$actual" == "$expected" ]] || fail "$message (expected '$expected', got '$actual')"
}

new_case() {
  local name="$1"
  CASE_ROOT="$TEST_ROOT/$name"
  CASE_HOME="$CASE_ROOT/home"
  CASE_BACKUP="$CASE_ROOT/backup"
  CASE_BIN="$CASE_ROOT/bin"
  CASE_BREW_STATE="$CASE_ROOT/brew-state"
  mkdir -p "$CASE_HOME" "$CASE_BIN"
  cp "$REPO_ROOT/tests/fixtures/fake-brew" "$CASE_BIN/brew"
  cp "$REPO_ROOT/tests/fixtures/fake-curl" "$CASE_BIN/curl"
  chmod +x "$CASE_BIN/brew" "$CASE_BIN/curl"
  : >"$CASE_BREW_STATE"
}

install_case() {
  PATH="$CASE_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOTFILES_TEST_BREW_STATE="$CASE_BREW_STATE" \
    DOTFILES_TEST_TOOL_BIN="$CASE_BIN" \
    HOME="$CASE_HOME" \
    DOTFILES_BACKUP_DIR="$CASE_BACKUP" \
    "$REPO_ROOT/install.sh" "$@"
}

uninstall_case() {
  HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" "$REPO_ROOT/uninstall.sh"
}

test_install_configures_claude_attribution() {
  local settings="" applied="" output=""

  new_case claude-attribution
  settings="$CASE_HOME/.claude/settings.json"
  output="$(install_case --dry-run)"
  [[ "$output" == *"would disable Claude's automatic commit attribution"* ]] ||
    fail "dry-run omitted Claude attribution"
  [[ "$output" == *"would install or update shared coding memory"* ]] ||
    fail "dry-run omitted shared coding memory"
  [[ ! -e "$CASE_HOME/.claude" ]] || fail "dry-run created Claude settings"

  install_case >/dev/null
  jq -e '.attribution == {"commit": "", "sessionUrl": false}' "$settings" >/dev/null ||
    fail "fresh install did not configure Claude attribution"
  assert_eq 600 "$(stat -f '%Lp' "$settings")" "Claude settings permissions"

  printf '%s\n' '{"model":"opus","hooks":{},"attribution":{"commit":"Co-Authored-By: Claude","pr":"custom"}}' >"$settings"
  # Reading the settings can advance atime without a concurrent edit.
  touch -a -t 200001010000 "$settings"
  DOTFILES_AUTO_UPDATE_RUN=1 install_case >/dev/null
  jq -e '. == {"model":"opus","hooks":{},"attribution":{"commit":"","pr":"custom","sessionUrl":false}}' "$settings" >/dev/null ||
    fail "scheduled install did not preserve Claude settings while disabling commit attribution"

  applied="$(stat -f '%i:%m' "$settings")"
  install_case >/dev/null
  assert_eq "$applied" "$(stat -f '%i:%m' "$settings")" "reinstall rewrote unchanged Claude settings"

  printf '%s\n' '{' >"$settings"
  if output="$(install_case 2>&1)"; then
    fail "install accepted invalid Claude settings"
  fi
  [[ "$output" == *"could not configure Claude attribution"* ]] || fail "invalid Claude settings were not reported"
  assert_eq '{' "$(<"$settings")" "install overwrote invalid Claude settings"
}

configure_fake_signing_vault() {
  cp "$REPO_ROOT/tests/fixtures/fake-op" "$CASE_BIN/op"
  chmod +x "$CASE_BIN/op"
  ln -s "$(command -v jq)" "$CASE_BIN/jq"
  /usr/bin/ssh-keygen -q -t ed25519 -N '' -f "$CASE_ROOT/signing"
  /usr/bin/ssh-keygen -q -t ed25519 -N '' -f "$CASE_ROOT/other"
  CASE_SIGNING_FINGERPRINT="$(/usr/bin/ssh-keygen -lf "$CASE_ROOT/signing.pub" | awk '{print $2}')"
}

install_case_with_signing() {
  DOTFILES_SKIP_GITHUB_SIGNING_KEY=0 DOTFILES_TEST_OP_DIR="$CASE_ROOT" \
    DOTFILES_GITHUB_SSH_FINGERPRINT="$CASE_SIGNING_FINGERPRINT" install_case "$@"
}

test_signing_key_is_found_by_fingerprint_and_preserved() {
  local key="" output="" requests=""

  new_case signing-key
  configure_fake_signing_vault
  key="$CASE_HOME/.ssh/id_ed25519-github"

  output="$(install_case_with_signing --dry-run)"
  [[ "$output" == *"would complete the GitHub SSH key pair"* ]] || fail "dry-run omitted the signing key"
  [[ ! -e "$CASE_ROOT/requests" && ! -e "$CASE_HOME/.ssh" ]] || fail "dry-run accessed the vault or made SSH files"

  output="$(install_case_with_signing)"
  [[ "$output" == *"installed the GitHub SSH signing key from 1Password"* ]] || fail "signing key was not installed"
  [[ "$output" != *"BEGIN OPENSSH PRIVATE KEY"* ]] || fail "install printed the private key"
  cmp -s "$key" "$CASE_ROOT/signing" || fail "the wrong private key was installed"
  assert_eq "$CASE_SIGNING_FINGERPRINT" \
    "$(/usr/bin/ssh-keygen -lf "$key.pub" | awk '{print $2}')" "installed public key fingerprint"
  assert_eq 600 "$(stat -f '%Lp' "$key")" "private key permissions"
  assert_eq 700 "$(stat -f '%Lp' "$CASE_HOME/.ssh")" "SSH directory permissions"
  if grep -Fq 'other/private key' "$CASE_ROOT/requests"; then
    fail "install requested a private key before checking its fingerprint"
  fi
  requests="$(<"$CASE_ROOT/requests")"

  install_case_with_signing >/dev/null
  assert_eq "$requests" "$(<"$CASE_ROOT/requests")" "reinstall accessed 1Password for an existing pair"

  chmod 0644 "$key"
  output="$(install_case_with_signing)"
  [[ "$output" == *"private key permissions should be 0600 or stricter"* ]] || fail "reinstall did not flag broad key permissions"
  assert_eq 644 "$(stat -f '%Lp' "$key")" "reinstall changed the existing key permissions"
  chmod 0600 "$key"
  cp "$CASE_ROOT/other" "$key"
  output="$(install_case_with_signing)"
  [[ "$output" == *"private and public keys do not match"* ]] || fail "reinstall did not flag a mismatched pair"
  cmp -s "$key" "$CASE_ROOT/other" || fail "reinstall replaced a mismatched key"
  cp "$CASE_ROOT/signing" "$key"

  rm "$key.pub"
  install_case_with_signing >/dev/null
  [[ -f "$key.pub" ]] || fail "install did not derive the missing public key"
  assert_eq "$requests" "$(<"$CASE_ROOT/requests")" "deriving the public key accessed 1Password"
  uninstall_case >/dev/null
  [[ -f "$key" && -f "$key.pub" ]] || fail "uninstall removed the SSH keys"
}

test_signing_key_import_rejects_wrong_private_key() {
  local key="" output="" status=0

  new_case signing-key-conflict
  configure_fake_signing_vault
  mkdir -m 0700 "$CASE_HOME/.ssh"
  key="$CASE_HOME/.ssh/id_ed25519-github"
  cp "$CASE_ROOT/signing.pub" "$key.pub"

  output="$(DOTFILES_TEST_OP_EXPORT=other install_case_with_signing 2>&1)" || status=$?
  assert_eq 1 "$status" "wrong private key exit status"
  [[ "$output" == *"exported 1Password private key did not match"* ]] || fail "import did not report the fingerprint mismatch"
  [[ "$output" != *"BEGIN OPENSSH PRIVATE KEY"* && ! -e "$key" ]] || fail "the wrong private key escaped staging"
  [[ -z "$(find "$CASE_HOME/.ssh" -name '.dotfiles-github-key.*' -print)" ]] || fail "import left temporary key files"
  cmp -s "$key.pub" "$CASE_ROOT/signing.pub" || fail "import replaced the existing public key"
  [[ -L "$CASE_HOME/.gitconfig" ]] || fail "signing key failure blocked the dotfile links"

  install_case_with_signing >/dev/null
  [[ -f "$key" ]] || fail "retry did not complete the SSH key pair"
}

test_signing_key_import_bootstraps_op_only_when_needed() {
  local output=""

  new_case signing-key-old-op
  configure_fake_signing_vault
  mv "$CASE_BIN/op" "$CASE_ROOT/modern-op"
  printf '%s\n' '#!/bin/sh' 'echo 2.19.0' >"$CASE_BIN/op"
  chmod +x "$CASE_BIN/op"

  DOTFILES_AUTO_UPDATE_RUN=1 install_case_with_signing >/dev/null
  [[ ! -e "$CASE_ROOT/requests" ]] || fail "scheduled update tried to set up 1Password"
  output="$(install_case_with_signing 2>&1)"
  [[ "$output" == *"brew install --cask 1password-cli"* ]] || fail "install did not bootstrap a compatible 1Password CLI"
  [[ -x "$CASE_ROOT/brew-prefix/bin/op" ]] || fail "1Password CLI was not installed under the Homebrew prefix"
  [[ -f "$CASE_HOME/.ssh/id_ed25519-github" ]] || fail "the older CLI on PATH shadowed the Homebrew CLI"
}

active_install_dir() {
  local target=""

  target="$(readlink "$CASE_BACKUP/active")"
  printf '%s/%s' "$CASE_BACKUP" "$target"
}

manifest_value() {
  local manifest="$1"
  local destination="$2"
  local column="$3"
  awk -F '\t' -v destination="$destination" -v column="$column" \
    'NR > 1 && $3 == destination { print $column; exit }' "$manifest"
}

test_dry_run_and_invalid_module_do_not_mutate() {
  local output=""

  new_case dry-run
  printf '%s\n' original >"$CASE_HOME/.zshrc"

  output="$(install_case --dry-run --all)"
  [[ "$output" == *"Install dry-run"* ]] || fail "dry-run heading is missing"
  [[ "$output" == *"$CASE_HOME/.zshrc"* ]] || fail "dry-run destination is missing"
  [[ "$output" == *"$REPO_ROOT/sh/.zshrc"* ]] || fail "dry-run source is missing"
  [[ "$output" == *"move current file, then create symlink"* ]] || fail "dry-run method is missing"
  [[ "$output" == *"$CASE_BACKUP/installations/<new-installation-id>/originals/.zshrc"* ]] ||
    fail "dry-run backup destination is missing"
  [[ "$output" == *"not required (destination is absent)"* ]] ||
    fail "dry-run should explain when a backup is unnecessary"
  [[ "$output" != *$'\033['* ]] || fail "non-terminal dry-run emitted color escapes"
  [[ ! -e "$CASE_BACKUP" ]] || fail "dry-run created the backup root"
  assert_eq original "$(<"$CASE_HOME/.zshrc")" "dry-run changed an existing file"

  if install_case --module unknown >/dev/null 2>&1; then
    fail "unknown module should fail"
  else
    assert_eq 2 "$?" "unknown module exit status"
  fi
  [[ ! -e "$CASE_BACKUP" ]] || fail "invalid module created the backup root"
}

test_installs_only_missing_zsh_plugins_and_is_idempotent() {
  local output=""

  new_case zsh-plugins
  printf '%s\n' zsh-syntax-highlighting >"$CASE_BREW_STATE"

  output="$(install_case)"
  [[ "$output" == *"FAKE_BREW_INSTALL zsh-completions"* ]] ||
    fail "the installer did not install missing zsh-completions"
  [[ "$output" == *"FAKE_BREW_INSTALL zsh-autosuggestions"* ]] ||
    fail "the installer did not install missing zsh-autosuggestions"
  [[ "$output" != *"FAKE_BREW_INSTALL zsh-syntax-highlighting"* ]] ||
    fail "the installer reinstalled a Zsh plugin that was already present"
  [[ "$output" == *"FAKE_BREW_INSTALL git-delta"* ]] ||
    fail "the installer did not install delta"
  [[ "$output" == *"FAKE_BREW_INSTALL fzf"* ]] ||
    fail "the installer did not install fzf"
  [[ "$output" == *"FAKE_BREW_INSTALL neovim"* ]] ||
    fail "the installer did not install neovim"
  [[ "$output" == *"FAKE_BREW_INSTALL tree-sitter-cli"* ]] ||
    fail "the installer did not install the tree-sitter CLI"
  [[ "$output" == *"FAKE_BREW_INSTALL ripgrep"* ]] ||
    fail "the installer did not install ripgrep"
  [[ "$output" == *"FAKE_BREW_INSTALL fd"* ]] ||
    fail "the installer did not install fd"
  [[ "$output" != *"LazyVim optional/runtime dependencies missing:"* ]] ||
    fail "installed LazyVim tools were still reported missing"
  [[ "$output" == *"FAKE_CURL_INSTALL https://x.ai/cli/install.sh"* ]] ||
    fail "the installer did not install grok from its official script"

  mkdir -p "$CASE_HOME/.grok/bin"
  mv "$CASE_BIN/grok" "$CASE_HOME/.grok/bin/grok"
  output="$(install_case)"
  [[ "$output" != *"FAKE_BREW_INSTALL"* ]] ||
    fail "an idempotent install retried Zsh plugin installation"
  [[ "$output" != *"FAKE_CURL_INSTALL https://x.ai/cli/install.sh"* ]] ||
    fail "an idempotent install missed Grok in its default bin directory"

  uninstall_case >/dev/null
}

test_tool_failure_keeps_linking_and_reports_the_log() {
  local output=""
  local status=0

  new_case tool-failure
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  output="$(
    DOTFILES_TEST_FAIL_TOOLS=grok DOTFILES_TEST_PARTIAL_SCRIPT_MARKER="$CASE_ROOT/partial-ran" install_case 2>&1
  )" || status=$?
  assert_eq 1 "$status" "a failed tool install should finish with status 1"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "a failed tool install stopped linking"
  [[ "$output" == *"install failed: grok"* ]] || fail "failure summary omitted grok"
  [[ "$output" == *"forced failure for grok"* ]] || fail "failure summary omitted the grok log"
  [[ "$output" == *"/grok.log"* ]] || fail "failure summary omitted the grok log path"
  [[ "$output" != *"install failed: delta"* ]] || fail "a successful tool was reported as failed"
  [[ -x "$CASE_BIN/delta" ]] || fail "delta was not installed before the grok failure"
  [[ ! -e "$CASE_BIN/grok" ]] || fail "failed grok install left a command behind"
  [[ ! -e "$CASE_ROOT/partial-ran" ]] || fail "a failed download started executing"
}

test_scheduled_update_defers_vendor_scripts() {
  local output=""

  new_case scheduled-vendor-scripts
  output="$(DOTFILES_AUTO_UPDATE_RUN=1 install_case)"
  [[ "$output" == *"vendor CLI setup runs during manual installs"* ]] || fail "scheduled update did not explain the deferred installers"
  [[ "$output" != *"FAKE_CURL_INSTALL"* ]] || fail "scheduled update ran a vendor installer"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "scheduled update skipped the dotfiles"
}

test_zsh_plugin_dry_run_does_not_install() {
  local output=""

  new_case zsh-plugins-dry-run
  output="$(install_case --dry-run)"
  [[ "$output" == *"would install: zsh-completions zsh-autosuggestions zsh-syntax-highlighting"* ]] ||
    fail "dry-run did not report missing Zsh plugins"
  [[ "$output" == *"would install: fzf (brew install fzf)"* ]] ||
    fail "dry-run did not report the fzf install"
  [[ "$output" == *"would install: tree-sitter (brew install tree-sitter-cli)"* ]] ||
    fail "dry-run did not report the tree-sitter CLI install"
  [[ "$output" != *"LazyVim optional/runtime dependencies missing:"*"tree-sitter"* ]] ||
    fail "dry-run warned about a tool it already plans to install"
  [[ "$output" != *"LazyVim optional/runtime dependencies missing:"*"fzf"* ]] ||
    fail "dry-run warned about fzf after planning its install"
  [[ ! -s "$CASE_BREW_STATE" ]] || fail "dry-run installed Zsh plugins"
  [[ ! -e "$CASE_BACKUP" ]] || fail "Zsh plugin dry-run created the backup root"
}

test_old_git_is_reported() {
  local output=""

  new_case git-security-baseline
  printf '%s\n' '#!/bin/sh' 'echo "git version 2.47.0"' >"$CASE_BIN/git"
  chmod +x "$CASE_BIN/git"
  output="$(install_case --dry-run)"
  [[ "$output" == *"git version 2.47.0 is below the checked security baseline"* ]] ||
    fail "dry-run did not flag older Git"

  printf '%s\n' '#!/bin/sh' 'echo "git version 2.56.1"' >"$CASE_BIN/git"
  output="$(install_case --dry-run)"
  [[ "$output" != *"below the checked security baseline"* ]] || fail "Git at the baseline emitted a warning"
}

test_dry_run_colors_only_for_terminals() {
  local output=""

  new_case dry-run-color
  output="$(
    TERM=xterm-256color NO_COLOR='' PATH="$CASE_BIN:$PATH" \
      DOTFILES_TEST_BREW_STATE="$CASE_BREW_STATE" \
      HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" \
      /usr/bin/script -q /dev/null "$REPO_ROOT/install.sh" --dry-run 2>/dev/null
  )"
  [[ "$output" == *$'\033[1m'* ]] || fail "terminal dry-run is missing bold highlighting"
  [[ "$output" == *$'\033[0;32m'* ]] || fail "terminal dry-run is missing action colors"

  output="$(
    TERM=xterm-256color NO_COLOR=1 PATH="$CASE_BIN:$PATH" \
      DOTFILES_TEST_BREW_STATE="$CASE_BREW_STATE" \
      HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" \
      /usr/bin/script -q /dev/null "$REPO_ROOT/install.sh" --dry-run 2>/dev/null
  )"
  [[ "$output" != *$'\033['* ]] || fail "NO_COLOR did not disable highlighting"
  [[ ! -e "$CASE_BACKUP" ]] || fail "colored dry-run created the backup root"
}

test_default_install_restores_every_original_kind() {
  local manifest=""
  local external_target="$TEST_ROOT/external-gitconfig"

  new_case restore-kinds
  mkdir -p "$CASE_HOME/.vim" "$CASE_BACKUP/legacy"
  printf '%s\n' original-zsh >"$CASE_HOME/.zshrc"
  printf '%s\n' original-vim >"$CASE_HOME/.vim/marker"
  printf '%s\n' external >"$external_target"
  ln -s "$external_target" "$CASE_HOME/.gitconfig"
  printf '%s\n' preserve >"$CASE_BACKUP/legacy/marker"
  ln -s legacy "$CASE_BACKUP/latest"

  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  assert_eq file "$(manifest_value "$manifest" .zshrc 4)" "file kind was not recorded"
  assert_eq directory "$(manifest_value "$manifest" .vim 4)" "directory kind was not recorded"
  assert_eq symlink "$(manifest_value "$manifest" .gitconfig 4)" "symlink kind was not recorded"
  assert_eq absent "$(manifest_value "$manifest" .zshenv 4)" "absent kind was not recorded"
  assert_eq 700 "$(stat -f '%Lp' "$CASE_BACKUP")" "backup root permissions"
  assert_eq 700 "$(stat -f '%Lp' "$(active_install_dir)")" "installation permissions"
  assert_eq 600 "$(stat -f '%Lp' "$manifest")" "manifest permissions"
  [[ -L "$CASE_HOME/.config/nvim" ]] || fail "LazyVim was not linked by default"

  uninstall_case >/dev/null
  assert_eq original-zsh "$(<"$CASE_HOME/.zshrc")" "original file was not restored"
  assert_eq original-vim "$(<"$CASE_HOME/.vim/marker")" "original directory was not restored"
  [[ -L "$CASE_HOME/.gitconfig" ]] || fail "original symlink was not restored"
  assert_eq "$external_target" "$(readlink "$CASE_HOME/.gitconfig")" "original symlink target changed"
  [[ ! -e "$CASE_HOME/.zshenv" ]] || fail "originally absent target was left behind"
  [[ -f "$CASE_BACKUP/legacy/marker" ]] || fail "unrelated backup was removed"
  [[ -L "$CASE_BACKUP/latest" ]] || fail "legacy latest pointer was removed"
}

test_default_install_links_zed_keymap() {
  local manifest=""

  new_case zed-keymap

  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  [[ -L "$CASE_HOME/.config/zed/keymap.json" ]] || fail "Zed keymap was not linked by default"
  assert_eq "$REPO_ROOT/editor/zed/keymap.json" \
    "$(readlink "$CASE_HOME/.config/zed/keymap.json")" \
    "Zed keymap link target"
  assert_eq absent \
    "$(manifest_value "$manifest" .config/zed/keymap.json 4)" \
    "Zed keymap original kind"

  uninstall_case >/dev/null
  [[ ! -e "$CASE_HOME/.config/zed/keymap.json" ]] || fail "absent Zed keymap was left behind"
}

test_default_install_manages_grok_config() {
  local manifest=""

  new_case grok-config
  mkdir -p "$CASE_HOME/.grok"
  printf '%s\n' original-grok-config >"$CASE_HOME/.grok/config.toml"
  printf '%s\n' original-grok-statusline >"$CASE_HOME/.grok/statusline.sh"
  printf '%s\n' original-zshrc >"$CASE_HOME/.zshrc"

  SHELL=/bin/zsh DOTFILES_TEST_GROK_CONFIG=1 install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  [[ -L "$CASE_HOME/.grok/config.toml" ]] || fail "Grok config was not linked by default"
  assert_eq "$REPO_ROOT/grok/config.toml" \
    "$(readlink "$CASE_HOME/.grok/config.toml")" \
    "Grok config link target"
  assert_eq file \
    "$(manifest_value "$manifest" .grok/config.toml 4)" \
    "Grok config original kind"
  [[ -L "$CASE_HOME/.grok/statusline.sh" ]] || fail "Grok status line was not linked by default"
  assert_eq "$REPO_ROOT/grok/statusline.sh" \
    "$(readlink "$CASE_HOME/.grok/statusline.sh")" \
    "Grok status line link target"
  assert_eq file \
    "$(manifest_value "$manifest" .grok/statusline.sh 4)" \
    "Grok status line original kind"

  uninstall_case >/dev/null
  assert_eq original-grok-config \
    "$(<"$CASE_HOME/.grok/config.toml")" \
    "original Grok config was not restored"
  assert_eq original-grok-statusline \
    "$(<"$CASE_HOME/.grok/statusline.sh")" \
    "original Grok status line was not restored"
  assert_eq original-zshrc "$(<"$CASE_HOME/.zshrc")" "Grok setup edited the original zshrc"
}

test_grok_install_creates_config_before_linking() {
  local output=""
  local install_dir=""

  new_case grok-bootstrap
  output="$(DOTFILES_TEST_GROK_CONFIG=1 install_case)"
  [[ "$output" == *"backup and link ~/.grok/config.toml"* ]] ||
    fail "install plan did not account for the config the Grok installer created"
  install_dir="$(active_install_dir)"
  assert_eq "$REPO_ROOT/grok/config.toml" "$(readlink "$CASE_HOME/.grok/config.toml")" \
    "Grok bootstrap did not install the managed symlink"
  assert_eq originals/.grok/config.toml "$(manifest_value "$install_dir/manifest.tsv" .grok/config.toml 5)" \
    "Grok bootstrap did not record the generated config backup"
  uninstall_case >/dev/null
  assert_eq $'[cli]\ninstaller = "internal"' "$(<"$CASE_HOME/.grok/config.toml")" \
    "uninstall did not restore the generated Grok config"
}

test_grok_reinstall_preserves_managed_config_on_failure() {
  local source_repo="$REPO_ROOT"
  local status=0

  new_case grok-reinstall
  local REPO_ROOT="$CASE_ROOT/repo"
  cp -R "$source_repo" "$REPO_ROOT"
  install_case >/dev/null
  rm "$CASE_BIN/grok"

  SHELL=/bin/zsh DOTFILES_TEST_GROK_CONFIG=1 DOTFILES_TEST_GROK_FAIL_AFTER_CONFIG=1 \
    install_case >/dev/null 2>&1 || status=$?
  assert_eq 1 "$status" "Grok tool failure exit status"
  assert_eq "$REPO_ROOT/grok/config.toml" "$(readlink "$CASE_HOME/.grok/config.toml")" \
    "failed Grok setup removed the managed symlink"
  cmp -s "$REPO_ROOT/grok/config.toml" "$source_repo/grok/config.toml" ||
    fail "failed Grok setup edited the managed config"
  cmp -s "$REPO_ROOT/sh/.zshrc" "$source_repo/sh/.zshrc" ||
    fail "failed Grok setup edited the managed zshrc"

  SHELL=/bin/zsh DOTFILES_TEST_GROK_CONFIG=1 install_case >/dev/null
  uninstall_case >/dev/null
  [[ ! -e "$CASE_HOME/.grok/config.toml" ]] || fail "Grok reinstall created a new original"
}

test_default_install_manages_herdr_config() {
  local manifest=""

  new_case herdr-config
  mkdir -p "$CASE_HOME/.config/herdr"
  printf '%s\n' original-herdr-config >"$CASE_HOME/.config/herdr/config.toml"

  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  [[ -L "$CASE_HOME/.config/herdr/config.toml" ]] || fail "Herdr config was not linked by default"
  assert_eq "$REPO_ROOT/herdr/config.toml" \
    "$(readlink "$CASE_HOME/.config/herdr/config.toml")" \
    "Herdr config link target"
  assert_eq file \
    "$(manifest_value "$manifest" .config/herdr/config.toml 4)" \
    "Herdr config original kind"

  uninstall_case >/dev/null
  assert_eq original-herdr-config \
    "$(<"$CASE_HOME/.config/herdr/config.toml")" \
    "original Herdr config was not restored"
}

test_default_install_manages_rex_config() {
  local manifest=""

  new_case rex-config
  mkdir -p "$CASE_HOME/.config/rex"
  printf '%s\n' original-rex-config >"$CASE_HOME/.config/rex/init.lua"

  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  [[ -L "$CASE_HOME/.config/rex/init.lua" ]] || fail "Rex config was not linked by default"
  assert_eq "$REPO_ROOT/rex/init.lua" \
    "$(readlink "$CASE_HOME/.config/rex/init.lua")" \
    "Rex config link target"
  assert_eq file \
    "$(manifest_value "$manifest" .config/rex/init.lua 4)" \
    "Rex config original kind"
  [[ ! -L "$CASE_HOME/.config/rex" ]] || fail "Rex config directory was linked into the repository"

  uninstall_case >/dev/null
  assert_eq original-rex-config \
    "$(<"$CASE_HOME/.config/rex/init.lua")" \
    "original Rex config was not restored"
}

test_uninstall_dry_run_explains_restore_paths() {
  local install_dir=""
  local output=""

  new_case uninstall-dry-run
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  install_case >/dev/null
  install_dir="$(active_install_dir)"

  output="$(HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" "$REPO_ROOT/uninstall.sh" --dry-run)"
  [[ "$output" == *"Uninstall dry-run"* ]] || fail "uninstall dry-run heading is missing"
  [[ "$output" == *"$CASE_HOME/.zshrc"* ]] || fail "uninstall dry-run destination is missing"
  [[ "$output" == *"$REPO_ROOT/sh/.zshrc"* ]] || fail "uninstall dry-run source is missing"
  [[ "$output" == *"remove managed symlink, then restore original"* ]] ||
    fail "uninstall dry-run restore method is missing"
  [[ "$output" == *"$install_dir/originals/.zshrc"* ]] ||
    fail "uninstall dry-run backup source is missing"
  [[ "$output" == *"destination will be absent"* ]] ||
    fail "uninstall dry-run removal result is missing"
  assert_eq original "$(<"$install_dir/originals/.zshrc")" "uninstall dry-run changed the backup"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "uninstall dry-run removed a managed link"

  uninstall_case >/dev/null
}

test_adopts_existing_repository_symlink() {
  local manifest=""

  new_case adopted
  ln -s "$REPO_ROOT/sh/.zshrc" "$CASE_HOME/.zshrc"
  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  assert_eq adopted "$(manifest_value "$manifest" .zshrc 4)" "existing repository link was not adopted"
  assert_eq - "$(manifest_value "$manifest" .zshrc 5)" "adopted link should not have a backup"

  uninstall_case >/dev/null
  [[ ! -e "$CASE_HOME/.zshrc" ]] || fail "adopted link was not removed"
}

test_modules_accumulate_and_reinstall_is_idempotent() {
  local manifest=""
  local manifest_hash=""
  local original_count=""

  new_case modules
  install_case --module terminal --module terminal >/dev/null
  [[ -L "$CASE_HOME/.config/ghostty/config" ]] || fail "terminal module was not linked"
  manifest="$(active_install_dir)/manifest.tsv"
  manifest_hash="$(shasum -a 256 "$manifest" | awk '{print $1}')"
  original_count="$(find "$(active_install_dir)/originals" -mindepth 1 -print | wc -l | tr -d ' ')"

  install_case --module terminal >/dev/null
  assert_eq "$manifest_hash" "$(shasum -a 256 "$manifest" | awk '{print $1}')" "idempotent install rewrote manifest"
  assert_eq "$original_count" "$(find "$(active_install_dir)/originals" -mindepth 1 -print | wc -l | tr -d ' ')" "idempotent install changed backups"

  install_case --module gnupg --module brew >/dev/null
  [[ -L "$CASE_HOME/.gnupg/gpg-agent.conf" ]] || fail "gnupg module was not linked"
  [[ -L "$CASE_HOME/Brewfile" ]] || fail "brew module was not linked"
  assert_eq 700 "$(stat -f '%Lp' "$CASE_HOME/.gnupg")" ".gnupg permissions"
  assert_eq "$ALL_LINK_COUNT" "$(awk 'END { print NR - 1 }' "$manifest")" "module manifest row count"

  uninstall_case >/dev/null
  [[ ! -e "$CASE_HOME/.config/ghostty/config" ]] || fail "terminal module was not uninstalled"
  [[ ! -e "$CASE_HOME/.gnupg" ]] || fail "installer-created .gnupg parent was not removed"
  [[ ! -e "$CASE_HOME/Brewfile" ]] || fail "brew module was not uninstalled"
}

test_all_is_the_union_of_modules() {
  local manifest=""

  new_case all-modules
  install_case --all --module terminal >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  assert_eq "$ALL_LINK_COUNT" "$(awk 'END { print NR - 1 }' "$manifest")" "--all did not install each mapping once"
  uninstall_case >/dev/null
}

test_repository_relocation_repairs_only_owned_links() {
  local moved_repo="$TEST_ROOT/moved-repo"
  local manifest=""
  local backup_hash=""

  new_case relocation
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  install_case --module terminal >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  backup_hash="$(shasum -a 256 "$(active_install_dir)/originals/.zshrc" | awk '{print $1}')"
  ln -s "$REPO_ROOT" "$moved_repo"

  PATH="$CASE_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOTFILES_TEST_BREW_STATE="$CASE_BREW_STATE" \
    DOTFILES_TEST_TOOL_BIN="$CASE_BIN" \
    HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" \
    "$moved_repo/install.sh" --module terminal >/dev/null
  assert_eq "$moved_repo/sh/.zshrc" "$(readlink "$CASE_HOME/.zshrc")" "repository relocation did not repair default link"
  assert_eq "$moved_repo/editor/ghostty" "$(readlink "$CASE_HOME/.config/ghostty/config")" "repository relocation did not repair module link"
  assert_eq "$backup_hash" "$(shasum -a 256 "$(active_install_dir)/originals/.zshrc" | awk '{print $1}')" "relocation changed the original backup"
  assert_eq "$moved_repo" "$(<"$(active_install_dir)/repository-path")" "repository path receipt was not updated"

  HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" "$moved_repo/uninstall.sh" >/dev/null
  assert_eq original "$(<"$CASE_HOME/.zshrc")" "relocated uninstall did not restore original"
}

test_install_failure_rolls_back_the_whole_run() {
  local receipt=""

  new_case install-rollback
  printf '%s\n' one >"$CASE_HOME/.zshrc"
  printf '%s\n' two >"$CASE_HOME/.zshenv"
  if PATH="$CASE_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOTFILES_TEST_BREW_STATE="$CASE_BREW_STATE" \
    DOTFILES_TEST_TOOL_BIN="$CASE_BIN" \
    HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" DOTFILES_TEST_FAIL_AFTER=2 \
    "$REPO_ROOT/install.sh" >/dev/null 2>&1; then
    fail "injected install failure should fail"
  fi
  assert_eq one "$(<"$CASE_HOME/.zshrc")" "rollback did not restore .zshrc"
  assert_eq two "$(<"$CASE_HOME/.zshenv")" "rollback did not restore .zshenv"
  [[ ! -e "$CASE_BACKUP/active" ]] || fail "failed install activated a receipt"
  receipt="$(find "$CASE_BACKUP/installations" -type f -path '*/runs/*.tsv' -print -quit)"
  assert_eq rolled_back "$(awk -F '\t' '$1 == "# result" { print $2 }' "$receipt")" "rollback receipt result"
}

test_failed_link_preserves_path_created_by_another_process() {
  local receipt=""

  new_case link-conflict
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  cat >"$CASE_BIN/ln" <<'EOF'
#!/bin/sh
if [ "$3" = "$HOME/.grok/config.toml" ]; then
  printf '%s\n' concurrent >"$3"
fi
exec /bin/ln "$@"
EOF
  chmod +x "$CASE_BIN/ln"
  if install_case >/dev/null 2>&1; then
    fail "install should fail when the link destination appears"
  fi
  assert_eq concurrent "$(<"$CASE_HOME/.grok/config.toml")" "rollback changed the concurrent file"
  assert_eq original "$(<"$CASE_HOME/.zshrc")" "rollback did not restore the original zshrc"
  receipt="$(find "$CASE_BACKUP/installations" -type f -path '*/runs/*.tsv' -print -quit)"
  assert_eq rolled_back "$(awk -F '\t' '$1 == "# result" { print $2 }' "$receipt")" \
    "rollback should only account for mutations the installer performed"
}

test_incomplete_rollback_preserves_recovery_data() {
  local receipt=""

  new_case recovery-required
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  if PATH="$CASE_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
    DOTFILES_TEST_BREW_STATE="$CASE_BREW_STATE" \
    DOTFILES_TEST_TOOL_BIN="$CASE_BIN" \
    HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" \
    DOTFILES_TEST_FAIL_AFTER=1 DOTFILES_TEST_FAIL_ROLLBACK=1 \
    "$REPO_ROOT/install.sh" >/dev/null 2>&1; then
    fail "incomplete rollback should fail"
  fi
  receipt="$(find "$CASE_BACKUP/installations" -type f -path '*/runs/*.tsv' -print -quit)"
  assert_eq recovery-required "$(awk -F '\t' '$1 == "# result" { print $2 }' "$receipt")" "recovery-required receipt result"
  [[ -e "$receipt" ]] || fail "recovery receipt was removed"
  if install_case --dry-run >/dev/null 2>&1; then
    fail "new install should block on recovery-required receipt"
  fi
}

test_uninstall_conflict_is_zero_mutation() {
  local install_dir=""
  local backup_hash=""
  local other_target=""

  new_case uninstall-conflict
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  install_case >/dev/null
  install_dir="$(active_install_dir)"
  backup_hash="$(shasum -a 256 "$install_dir/originals/.zshrc" | awk '{print $1}')"
  other_target="$(readlink "$CASE_HOME/.zshenv")"
  unlink "$CASE_HOME/.zshrc"
  printf '%s\n' user-change >"$CASE_HOME/.zshrc"

  if uninstall_case >/dev/null 2>&1; then
    fail "uninstall conflict should fail"
  fi
  assert_eq user-change "$(<"$CASE_HOME/.zshrc")" "conflict file was changed"
  assert_eq "$other_target" "$(readlink "$CASE_HOME/.zshenv")" "zero-mutation preflight changed another link"
  assert_eq "$backup_hash" "$(shasum -a 256 "$install_dir/originals/.zshrc" | awk '{print $1}')" "zero-mutation preflight changed backup"
  [[ -L "$CASE_BACKUP/active" ]] || fail "conflict removed active receipt"

  rm "$CASE_HOME/.zshrc"
  ln -s "$(manifest_value "$install_dir/manifest.tsv" .zshrc 6)" "$CASE_HOME/.zshrc"
  uninstall_case >/dev/null
}

test_uninstall_failure_restores_active_installation() {
  local receipt=""

  new_case uninstall-rollback
  printf '%s\n' original >"$CASE_HOME/.zshrc"
  install_case >/dev/null
  if HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_BACKUP" DOTFILES_TEST_UNINSTALL_FAIL_AFTER=2 \
    "$REPO_ROOT/uninstall.sh" >/dev/null 2>&1; then
    fail "injected uninstall failure should fail"
  fi
  [[ -L "$CASE_HOME/.zshrc" && -L "$CASE_HOME/.zshenv" ]] || fail "uninstall rollback did not restore links"
  [[ -L "$CASE_BACKUP/active" ]] || fail "uninstall rollback removed active receipt"
  receipt="$(find "$(active_install_dir)/runs" -type f -name 'uninstall-*.tsv' -print -quit)"
  assert_eq rolled_back "$(awk -F '\t' '$1 == "# result" { print $2 }' "$receipt")" "uninstall rollback receipt result"
  uninstall_case >/dev/null
  assert_eq original "$(<"$CASE_HOME/.zshrc")" "final uninstall did not restore original"
}

test_live_stale_locks_and_incomplete_receipts_block() {
  new_case lock-live
  mkdir -p "$CASE_BACKUP/lock"
  printf '%s\n' "$$" >"$CASE_BACKUP/lock/pid"
  if install_case --dry-run >/dev/null 2>&1; then
    fail "live lock should block install"
  fi

  rm -rf "$CASE_BACKUP/lock"
  mkdir "$CASE_BACKUP/lock"
  printf '%s\n' 99999999 >"$CASE_BACKUP/lock/pid"
  if install_case --dry-run >/dev/null 2>&1; then
    fail "stale lock should block install"
  fi
  [[ -d "$CASE_BACKUP/lock" ]] || fail "stale lock was deleted automatically"

  new_case incomplete-receipt
  mkdir -p "$CASE_BACKUP/installations/broken/runs"
  printf '%s\n' 'module\tsource\tdestination' >"$CASE_BACKUP/installations/broken/runs/run.tsv"
  if install_case --dry-run >/dev/null 2>&1; then
    fail "incomplete receipt should block install"
  fi
  [[ -f "$CASE_BACKUP/installations/broken/runs/run.tsv" ]] || fail "incomplete receipt was deleted"
}

test_unsafe_backup_roots_are_rejected() {
  new_case unsafe-root
  if HOME="$CASE_HOME" DOTFILES_BACKUP_DIR=relative "$REPO_ROOT/install.sh" --dry-run >/dev/null 2>&1; then
    fail "relative backup root should fail"
  fi
  if HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_HOME/.config/nvim/backup" \
    "$REPO_ROOT/install.sh" --dry-run >/dev/null 2>&1; then
    fail "backup root nested in a managed target should fail"
  fi
  [[ ! -e "$CASE_HOME/.config" ]] || fail "unsafe backup preflight mutated HOME"

  mkdir -p "$CASE_HOME/.config/nvim"
  ln -s "$CASE_HOME/.config/nvim" "$CASE_ROOT/backup-alias"
  if HOME="$CASE_HOME" DOTFILES_BACKUP_DIR="$CASE_ROOT/backup-alias/receipt" \
    "$REPO_ROOT/install.sh" --dry-run >/dev/null 2>&1; then
    fail "physically overlapping backup root should fail"
  fi
  [[ ! -e "$CASE_HOME/.config/nvim/receipt" ]] || fail "overlap check created a backup root"
}

test_reinstall_retires_corporate_gitconfig() {
  local kind="$1" install_dir="" destination="" backup_path="-" before="" output=""

  new_case "retired-corporate-gitconfig-$kind"
  install_case >/dev/null
  install_dir="$(active_install_dir)"
  destination="$CASE_HOME/.gitconfig-corp"

  if [[ "$kind" == file ]]; then
    printf '%s\n' 'local corporate config' >"$destination"
    chmod 0600 "$destination"
    before="$(stat -f '%i:%Lp' "$destination")"
    backup_path=originals/.gitconfig-corp
    printf '%s\n' 'original corporate config' >"$install_dir/$backup_path"
  fi
  printf 'default\tgit/.gitconfig-corp\t.gitconfig-corp\t%s\t%s\t%s\tlinked\n' \
    "$kind" "$backup_path" "$REPO_ROOT/git/.gitconfig-corp" >>"$install_dir/manifest.tsv"

  output="$(DOTFILES_AUTO_UPDATE_RUN=1 install_case 2>&1 >/dev/null)" ||
    fail "reinstall with a retired corporate Git config ($kind) failed ($output)"
  assert_eq "" "$(manifest_value "$(active_install_dir)/manifest.tsv" .gitconfig-corp 3)" \
    "active manifest still manages the retired corporate Git config ($kind)"

  if [[ "$kind" == file ]]; then
    [[ -f "$destination" && ! -L "$destination" ]] || fail "reinstall replaced the local corporate config"
    assert_eq "$before" "$(stat -f '%i:%Lp' "$destination")" "reinstall changed the local corporate config metadata"
    assert_eq 'local corporate config' "$(<"$destination")" "reinstall changed the local corporate config contents"
    assert_eq 'original corporate config' "$(<"$install_dir/$backup_path")" "reinstall changed the original corporate config backup"
  else
    [[ ! -e "$destination" && ! -L "$destination" ]] || fail "reinstall created the retired corporate config"
  fi
}

test_reinstall_with_external_codex_parent() {
  local mode="${1:-apply}"
  local external="" leaf="" target="" before="" leaf_inode="" output="" state=""

  new_case "external-codex-parent-$mode"
  install_case >/dev/null
  external="$CASE_ROOT/outside-codex"
  leaf="$external/AGENTS.md"
  mv "$CASE_HOME/.codex" "$external"
  ln -s "$external" "$CASE_HOME/.codex"
  target="$(readlink "$leaf")"
  assert_eq "$REPO_ROOT/agents/codex/AGENTS.md" "$target" "initial Codex link target"
  leaf_inode="$(stat -f '%i' "$leaf")"
  printf '%s\n' 'external file' >"$external/marker"
  touch -t 200001010000 "$external"
  before="$(stat -f '%i:%m' "$external")"

  output="$(DOTFILES_AUTO_UPDATE_RUN=1 install_case "$@" 2>&1 >/dev/null)" ||
    fail "reinstall ($mode) rejected the unchanged external Codex link ($output)"
  assert_eq "$external" "$(readlink "$CASE_HOME/.codex")" "reinstall changed the Codex parent link"
  assert_eq "$target" "$(readlink "$leaf")" "reinstall changed the external Codex link target"
  assert_eq "$leaf_inode" "$(stat -f '%i' "$leaf")" "reinstall recreated the external Codex link"
  assert_eq "$before" "$(stat -f '%i:%m' "$external")" "reinstall modified the external Codex directory"

  for state in changed missing; do
    unlink "$leaf"
    if [[ "$state" == changed ]]; then
      ln -s "$external/marker" "$leaf"
    fi
    touch -t 200001010000 "$external"
    if output="$(DOTFILES_AUTO_UPDATE_RUN=1 install_case "$@" 2>&1)"; then
      fail "reinstall ($mode) accepted a $state external Codex link"
    fi
    [[ "$output" == *'.codex/AGENTS.md'* ]] || fail "reinstall did not report the $state Codex link"
    assert_eq "$before" "$(stat -f '%i:%m' "$external")" "refusal modified the external Codex directory"
    if [[ "$state" == changed ]]; then
      assert_eq "$external/marker" "$(readlink "$leaf")" "refusal changed the external Codex link"
    else
      [[ ! -e "$leaf" && ! -L "$leaf" ]] || fail "refusal recreated the external Codex link"
    fi
  done
  assert_eq 'external file' "$(<"$external/marker")" "reinstall changed a file in the external Codex directory"
}

test_restore_rejects_external_parent() {
  local install_dir=""

  new_case external-destination-parent
  mkdir -p "$CASE_ROOT/outside/nvim"
  ln -s "$CASE_ROOT/outside" "$CASE_HOME/.config"
  if install_case >/dev/null 2>&1; then
    fail "install accepted a destination outside HOME"
  fi
  [[ ! -e "$CASE_BACKUP" && -d "$CASE_ROOT/outside/nvim" ]] || fail "install mutated an external path"

  unlink "$CASE_HOME/.config"
  mkdir -p "$CASE_HOME/.config/nvim"
  printf '%s\n' original >"$CASE_HOME/.config/nvim/marker"
  install_case >/dev/null
  install_dir="$(active_install_dir)"
  mv "$CASE_HOME/.config" "$CASE_ROOT/moved-config"
  ln -s "$CASE_ROOT/moved-config" "$CASE_HOME/.config"
  if uninstall_case >/dev/null 2>&1; then
    fail "uninstall accepted a destination outside HOME"
  fi
  [[ -L "$CASE_ROOT/moved-config/nvim" && -L "$CASE_BACKUP/active" ]] || fail "uninstall mutated an external path"
  assert_eq original "$(<"$install_dir/originals/.config/nvim/marker")" "backup was changed"
}

test_uninstall_without_active_receipt_is_idempotent() {
  new_case no-active
  uninstall_case >/dev/null
  [[ ! -e "$CASE_BACKUP" ]] || fail "idempotent uninstall created backup root"
}

test_existing_zsh_welcome_is_left_in_place() {
  local output=""
  local manifest=""
  local custom=""

  new_case welcome-exists
  printf '%s\n' 'local welcome' >"$CASE_HOME/.zsh-welcome"

  output="$(install_case --dry-run)"
  [[ "$output" == *"PASS"* ]] || fail "dry-run did not pass an existing welcome file"
  [[ "$output" == *"$CASE_HOME/.zsh-welcome"* ]] || fail "dry-run omitted the welcome path"
  [[ "$output" == *"leave the existing path unchanged"* ]] || fail "dry-run welcome method is missing"
  [[ "$output" != *"originals/.zsh-welcome"* ]] || fail "dry-run planned a welcome backup"
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "dry-run changed an existing welcome file"
  [[ ! -e "$CASE_BACKUP" ]] || fail "welcome dry-run created the backup root"

  output="$(install_case)"
  manifest="$(active_install_dir)/manifest.tsv"
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "install replaced an existing welcome file"
  [[ ! -L "$CASE_HOME/.zsh-welcome" ]] || fail "install linked over an existing welcome file"
  [[ "$output" == *"$CASE_HOME/.zsh-welcome already exists"* ]] || fail "install did not skip the existing welcome file"
  assert_eq "" "$(manifest_value "$manifest" .zsh-welcome 3)" "existing welcome was recorded as managed"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "skipping welcome stopped the other links"
  [[ ! -e "$(active_install_dir)/originals/.zsh-welcome" ]] || fail "existing welcome was backed up"

  output="$(install_case)"
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "second install replaced the welcome file"
  [[ "$output" == *"$CASE_HOME/.zsh-welcome already exists"* ]] || fail "second install did not skip welcome"

  uninstall_case >/dev/null
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "uninstall removed an unmanaged welcome file"
  [[ ! -e "$CASE_HOME/.zshrc" ]] || fail "uninstall left a managed link"

  new_case welcome-custom-link
  custom="$CASE_ROOT/custom-welcome"
  printf '%s\n' custom >"$custom"
  ln -s "$custom" "$CASE_HOME/.zsh-welcome"
  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  assert_eq "$custom" "$(readlink "$CASE_HOME/.zsh-welcome")" "install replaced a custom welcome symlink"
  assert_eq "" "$(manifest_value "$manifest" .zsh-welcome 3)" "custom welcome symlink was managed"

  new_case welcome-adopt
  ln -s "$REPO_ROOT/sh/.zsh-welcome" "$CASE_HOME/.zsh-welcome"
  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  assert_eq adopted "$(manifest_value "$manifest" .zsh-welcome 4)" "repository welcome symlink was not adopted"
  assert_eq "$REPO_ROOT/sh/.zsh-welcome" "$(readlink "$CASE_HOME/.zsh-welcome")" "adopted welcome target changed"
}

test_replaced_managed_zsh_welcome_does_not_stop_install() {
  local output=""
  local status=0
  local manifest=""
  local welcome_target=""

  new_case welcome-replaced
  install_case >/dev/null
  manifest="$(active_install_dir)/manifest.tsv"
  welcome_target="$(readlink "$CASE_HOME/.zsh-welcome")"
  unlink "$CASE_HOME/.zsh-welcome"
  printf '%s\n' 'local welcome' >"$CASE_HOME/.zsh-welcome"

  output="$(install_case)" || status=$?
  assert_eq 0 "$status" "an existing welcome file stopped install"
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "install overwrote the replaced welcome file"
  [[ ! -L "$CASE_HOME/.zsh-welcome" ]] || fail "install replaced the welcome file with a symlink"
  [[ "$output" == *"$CASE_HOME/.zsh-welcome already exists"* ]] || fail "install did not skip the replaced welcome file"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "skipping welcome disturbed another managed link"
  assert_eq "$welcome_target" "$(manifest_value "$manifest" .zsh-welcome 6)" "skipping welcome rewrote its receipt"

  install_case --module terminal >/dev/null
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "module install replaced the welcome file"
  [[ -L "$CASE_HOME/.config/ghostty/config" ]] || fail "module install did not continue after welcome"
  assert_eq "$welcome_target" "$(manifest_value "$manifest" .zsh-welcome 6)" "module install rewrote the welcome receipt"

  unlink "$CASE_HOME/.zshrc"
  printf '%s\n' 'user zshrc' >"$CASE_HOME/.zshrc"
  if install_case >/dev/null 2>&1; then
    fail "a replaced managed zshrc should still fail"
  fi
  assert_eq 'user zshrc' "$(<"$CASE_HOME/.zshrc")" "failed install overwrote zshrc"
  assert_eq 'local welcome' "$(<"$CASE_HOME/.zsh-welcome")" "failed install overwrote welcome"
}

test_replaced_nvim_is_overwritten_with_the_managed_link() {
  local output=""
  local manifest=""
  local install_dir=""

  new_case nvim-replaced
  install_case >/dev/null
  [[ -L "$CASE_HOME/.config/nvim" ]] || fail "nvim was not linked on a clean install"
  unlink "$CASE_HOME/.config/nvim"
  mkdir "$CASE_HOME/.config/nvim"
  printf '%s\n' 'local nvim' >"$CASE_HOME/.config/nvim/marker"

  output="$(install_case --dry-run)"
  [[ "$output" == *"BACKUP + LINK"* ]] || fail "dry-run did not plan to back up and link nvim"
  [[ "$output" == *"$CASE_HOME/.config/nvim"* ]] || fail "dry-run omitted the nvim path"
  [[ "$output" == *"move current directory, then create symlink"* ]] ||
    fail "dry-run nvim method is missing"
  [[ "$output" == *"originals/.config/nvim"* ]] || fail "dry-run omitted the nvim backup"
  [[ -d "$CASE_HOME/.config/nvim" && ! -L "$CASE_HOME/.config/nvim" ]] ||
    fail "dry-run replaced the nvim directory"
  assert_eq 'local nvim' "$(<"$CASE_HOME/.config/nvim/marker")" "dry-run changed the nvim marker"

  output="$(install_case)"
  install_dir="$(active_install_dir)"
  manifest="$install_dir/manifest.tsv"
  [[ "$output" == *"backup and link ~/.config/nvim"* ]] ||
    fail "install did not report the nvim backup"
  [[ -L "$CASE_HOME/.config/nvim" ]] || fail "replaced nvim was not relinked"
  assert_eq "$REPO_ROOT/editor/nvim" "$(readlink "$CASE_HOME/.config/nvim")" "nvim link target"
  assert_eq directory "$(manifest_value "$manifest" .config/nvim 4)" "replaced nvim kind was not recorded"
  assert_eq originals/.config/nvim "$(manifest_value "$manifest" .config/nvim 5)" "replaced nvim backup path"
  assert_eq 'local nvim' "$(<"$install_dir/originals/.config/nvim/marker")" "replaced nvim was not backed up"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "nvim overwrite disturbed another managed link"

  uninstall_case >/dev/null
  assert_eq 'local nvim' "$(<"$CASE_HOME/.config/nvim/marker")" "uninstall did not restore the replaced nvim directory"

  new_case nvim-missing
  install_case >/dev/null
  unlink "$CASE_HOME/.config/nvim"
  install_case >/dev/null
  [[ -L "$CASE_HOME/.config/nvim" ]] || fail "a removed nvim link was not restored"
  assert_eq "$REPO_ROOT/editor/nvim" "$(readlink "$CASE_HOME/.config/nvim")" "restored nvim link target"

  new_case nvim-rollback
  install_case >/dev/null
  unlink "$CASE_HOME/.config/nvim"
  mkdir "$CASE_HOME/.config/nvim"
  printf '%s\n' 'rollback nvim' >"$CASE_HOME/.config/nvim/marker"
  if DOTFILES_TEST_FAIL_AFTER=1 install_case >/dev/null 2>&1; then
    fail "injected nvim overwrite failure should fail"
  fi
  [[ ! -L "$CASE_HOME/.config/nvim" ]] || fail "rollback left the nvim symlink"
  assert_eq 'rollback nvim' "$(<"$CASE_HOME/.config/nvim/marker")" "rollback did not restore the replaced nvim directory"
  [[ -L "$CASE_HOME/.zshrc" ]] || fail "nvim rollback disturbed another managed link"

  new_case nvim-keep-original
  mkdir -p "$CASE_HOME/.config/nvim"
  printf '%s\n' 'original nvim' >"$CASE_HOME/.config/nvim/marker"
  install_case >/dev/null
  install_dir="$(active_install_dir)"
  manifest="$install_dir/manifest.tsv"
  assert_eq directory "$(manifest_value "$manifest" .config/nvim 4)" "original nvim directory was not recorded"
  assert_eq 'original nvim' "$(<"$install_dir/originals/.config/nvim/marker")" "original nvim backup changed"
  unlink "$CASE_HOME/.config/nvim"
  mkdir "$CASE_HOME/.config/nvim"
  printf '%s\n' 'replacement nvim' >"$CASE_HOME/.config/nvim/marker"
  install_case >/dev/null
  [[ -L "$CASE_HOME/.config/nvim" ]] || fail "nvim with an original backup was not relinked"
  assert_eq "$REPO_ROOT/editor/nvim" "$(readlink "$CASE_HOME/.config/nvim")" "nvim target changed"
  assert_eq 'original nvim' "$(<"$install_dir/originals/.config/nvim/marker")" "overwrite replaced the original nvim backup"
  assert_eq directory "$(manifest_value "$manifest" .config/nvim 4)" "overwrite changed the recorded nvim kind"
  [[ ! -e "$install_dir/displaced" ]] || fail "overwrite kept the replacement nvim directory"
  uninstall_case >/dev/null
  assert_eq 'original nvim' "$(<"$CASE_HOME/.config/nvim/marker")" "uninstall did not restore the original nvim directory"
}

test_install_sources_zshrc_once() {
  local output=""
  local count=0

  new_case source-zshrc
  cat >"$CASE_BIN/zsh" <<'EOF'
#!/bin/sh
printf 'ZSH_ARGV %s\n' "$*"
EOF
  chmod +x "$CASE_BIN/zsh"

  output="$(DOTFILES_TEST_SOURCE_ZSHRC=1 install_case)"
  [[ "$output" == *"source $CASE_HOME/.zshrc"* ]] || fail "install did not report sourcing zshrc"
  [[ "$output" == *'ZSH_ARGV -dfc source "$HOME/.zshrc"'* ]] ||
    fail "install did not source zshrc once in a new zsh"
  count="$(printf '%s\n' "$output" | grep -c 'ZSH_ARGV')"
  assert_eq 1 "$count" "install sourced zshrc more than once"

  output="$(DOTFILES_TEST_SOURCE_ZSHRC=1 install_case --dry-run)"
  [[ "$output" != *"ZSH_ARGV"* ]] || fail "dry-run sourced zshrc"

  output="$(DOTFILES_TEST_SOURCE_ZSHRC=1 DOTFILES_AUTO_UPDATE_RUN=1 install_case)"
  [[ "$output" != *"ZSH_ARGV"* ]] || fail "scheduled install sourced zshrc"
}

test_dry_run_and_invalid_module_do_not_mutate
test_install_configures_claude_attribution
test_signing_key_is_found_by_fingerprint_and_preserved
test_signing_key_import_rejects_wrong_private_key
test_signing_key_import_bootstraps_op_only_when_needed
test_installs_only_missing_zsh_plugins_and_is_idempotent
test_tool_failure_keeps_linking_and_reports_the_log
test_scheduled_update_defers_vendor_scripts
test_zsh_plugin_dry_run_does_not_install
test_old_git_is_reported
test_dry_run_colors_only_for_terminals
test_default_install_restores_every_original_kind
test_default_install_links_zed_keymap
test_default_install_manages_grok_config
test_grok_install_creates_config_before_linking
test_grok_reinstall_preserves_managed_config_on_failure
test_default_install_manages_herdr_config
test_default_install_manages_rex_config
test_uninstall_dry_run_explains_restore_paths
test_adopts_existing_repository_symlink
test_modules_accumulate_and_reinstall_is_idempotent
test_all_is_the_union_of_modules
test_repository_relocation_repairs_only_owned_links
test_install_failure_rolls_back_the_whole_run
test_failed_link_preserves_path_created_by_another_process
test_incomplete_rollback_preserves_recovery_data
test_uninstall_conflict_is_zero_mutation
test_uninstall_failure_restores_active_installation
test_live_stale_locks_and_incomplete_receipts_block
test_unsafe_backup_roots_are_rejected
test_reinstall_retires_corporate_gitconfig file
test_reinstall_retires_corporate_gitconfig absent
test_reinstall_with_external_codex_parent --dry-run
test_reinstall_with_external_codex_parent
test_restore_rejects_external_parent
test_uninstall_without_active_receipt_is_idempotent
test_existing_zsh_welcome_is_left_in_place
test_replaced_managed_zsh_welcome_does_not_stop_install
test_replaced_nvim_is_overwritten_with_the_managed_link
test_install_sources_zshrc_once

printf '%s\n' 'PASS: transactional install and uninstall preserve every managed state'
