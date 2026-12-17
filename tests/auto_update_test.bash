#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d /tmp/dotfiles-auto-update.XXXXXX)
trap 'rm -rf -- "$TEST_ROOT"' EXIT
LABEL="com.chann.dotfiles.auto-update"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

git_quiet() {
  git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false \
    -c gpg.format=ssh -c gpg.ssh.program=/usr/bin/ssh-keygen \
    -c user.signingkey="$CASE/signing" "$@" >/dev/null
}

# A bare origin plus a clone whose install.sh only records that it ran.
new_repo() {
  local name="$1"

  CASE="$TEST_ROOT/$name"
  mkdir -p "$CASE/seed/utilities" "$CASE/seed/lib" "$CASE/home" "$CASE/bin"
  cp "$REPO_ROOT/utilities/auto-update.sh" "$CASE/seed/utilities/"
  mkdir -p "$CASE/seed/sh" "$CASE/seed/agents/codex"
  printf 'profile\n' >"$CASE/seed/sh/.zprofile"
  printf 'rules\n' >"$CASE/seed/agents/codex/AGENTS.md"
  : >"$CASE/seed/lib/links.sh"
  : >"$CASE/seed/lib/transaction.sh"
  /usr/bin/ssh-keygen -qt ed25519 -N '' -f "$CASE/signing"
  printf 'test namespaces="git" %s\n' "$(<"$CASE/signing.pub")" >"$CASE/signers"
  export DOTFILES_UPDATE_SIGNERS_FILE="$CASE/signers" VERIFY_INSTALL="$REPO_ROOT/install.sh"
  cat >"$CASE/seed/install.sh" <<'STUB'
#!/bin/bash
if [[ "${1:-}" == --verify-update ]]; then
  exec /bin/bash "$VERIFY_INSTALL" "$@"
fi
printf 'install %s stdin=%s\n' "$*" "$(cat | wc -c | tr -d ' ')" >>"$INSTALL_LOG"
STUB
  chmod +x "$CASE/seed/install.sh"
  git_quiet -C "$CASE/seed" init -q -b main
  git_quiet -C "$CASE/seed" add -A
  git_quiet -C "$CASE/seed" commit -q -S -m seed
  git_quiet clone -q --bare "$CASE/seed" "$CASE/origin.git"
  git_quiet clone -q "$CASE/origin.git" "$CASE/home/dotfiles"
  printf '#!/bin/sh\necho fixture-mac\n' >"$CASE/bin/hostname"
  chmod +x "$CASE/bin/hostname"
  cat >"$CASE/bin/launchctl" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >>"$LAUNCHCTL_LOG"
[[ "$1" != print ]] || [[ -f "$LAUNCHCTL_LOG.loaded" ]]
[[ "$1" != bootstrap ]] || : >"$LAUNCHCTL_LOG.loaded"
[[ "$1" != bootout ]] || rm -f "$LAUNCHCTL_LOG.loaded"
STUB
  chmod +x "$CASE/bin/launchctl"
  export INSTALL_LOG="$CASE/install.log" LAUNCHCTL_LOG="$CASE/launchctl.log"
  : >"$INSTALL_LOG"
  : >"$LAUNCHCTL_LOG"
}

auto_update() {
  HOME="$CASE/home" PATH="$CASE/bin:$PATH" /bin/bash "$CASE/home/dotfiles/utilities/auto-update.sh" "$@"
}

push_change() {
  local name="$1"
  shift
  git_quiet -C "$CASE/seed" commit -q --allow-empty -m "$name" "$@"
  git_quiet -C "$CASE/seed" push -q "$CASE/origin.git" main
}

log_contains() {
  grep -q "$1" "$CASE/home/Library/Logs/dotfiles/auto-update.log"
}

test_agent_install_is_idempotent_and_uninstall_removes_it() {
  new_repo agent
  local plist="$CASE/home/Library/LaunchAgents/$LABEL.plist"

  [[ "$(auto_update --dry-run)" == *"would write"* ]] || fail "dry-run did not describe the agent"
  [[ ! -e "$plist" ]] || fail "dry-run wrote the plist"
  auto_update >/dev/null
  [[ -f "$plist" ]] || fail "agent plist was not written"
  if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$plist" >/dev/null || fail "agent plist is invalid"
  fi
  grep -q "<integer>9</integer>" "$plist" || fail "09:00 schedule missing"
  grep -q "<integer>21</integer>" "$plist" || fail "21:00 schedule missing"
  grep -q "$CASE/home/dotfiles/utilities/auto-update.sh" "$plist" || fail "plist does not run this checkout"
  [[ "$(grep -c '^bootstrap' "$LAUNCHCTL_LOG")" == 1 ]] || fail "agent was not bootstrapped once"
  [[ "$(auto_update)" == *"already loaded"* ]] || fail "second install was not a no-op"
  [[ "$(grep -c '^bootstrap' "$LAUNCHCTL_LOG")" == 1 ]] || fail "second install reloaded the agent"
  auto_update --uninstall >/dev/null
  [[ ! -e "$plist" ]] || fail "uninstall left the plist"
  grep -q "^bootout gui/$(id -u)/$LABEL" "$LAUNCHCTL_LOG" || fail "uninstall did not boot out the agent"
}

test_run_fast_forwards_and_installs() {
  new_repo run
  push_change second -S
  auto_update --run
  [[ "$(git -C "$CASE/home/dotfiles" log -1 --format=%s)" == second ]] || fail "run did not fast-forward"
  grep -q '^install  stdin=0$' "$INSTALL_LOG" || fail "run did not install non-interactively"
  log_contains 'done' || fail "run did not log completion"
}

test_recovery_agent_is_host_scoped() {
  new_repo recovery
  local repo="$CASE/home/dotfiles" fingerprint="" result=""
  local plist="$CASE/home/Library/LaunchAgents/com.chann.dotfiles.tailscale-recovery.plist"
  auto_update >/dev/null
  [[ ! -e "$plist" ]] || fail "registered recovery on a different Mac"
  auto_update --watch-tailscale

  fingerprint="$(printf 'fixture-mac\n' | /usr/bin/shasum -a 256)"
  sed -i '' -E "s/[0-9a-f]{64}/${fingerprint%% *}/" "$repo/utilities/auto-update.sh"
  auto_update --dry-run >/dev/null
  [[ ! -e "$plist" ]] || fail "dry-run installed recovery"
  DOTFILES_AUTO_UPDATE_RUN=1 auto_update --ensure-recovery >/dev/null
  /usr/bin/plutil -lint "$plist" >/dev/null || fail "invalid recovery plist"
  grep -q '<string>-s</string>' "$plist" || fail "missing AC power assertion"
  grep -q -- '--watch-tailscale' "$plist" || fail "recovery program not registered"
  grep -q "bootstrap .*$plist" "$LAUNCHCTL_LOG" || fail "recovery was not loaded"
  auto_update >/dev/null
  [[ "$(grep -c "bootstrap .*$plist" "$LAUNCHCTL_LOG")" == 1 ]] || fail "reloaded unchanged recovery"

  printf 'echo "fixture recovery"\n' >"$repo/utilities/tailscale-recovery.sh"
  printf '#!/bin/sh\ntouch "$HOME/Library/Logs/dotfiles/disable-recovery"\n' >"$CASE/bin/sleep"
  chmod +x "$CASE/bin/sleep"
  result="$(auto_update --watch-tailscale)"
  [[ "$result" == *"fixture recovery"* ]] || fail "watch did not check Tailscale"
  auto_update >/dev/null
  [[ ! -e "$plist" ]] || fail "disabled recovery still registered"
  rm "$CASE/home/Library/Logs/dotfiles/disable-recovery"
  auto_update >/dev/null
  auto_update --uninstall >/dev/null
  [[ ! -e "$plist" ]] || fail "uninstall left the recovery agent"
}

test_run_rejects_untrusted_updates() {
  new_repo untrusted
  push_change unsigned
  if auto_update --run; then fail "unsigned update was accepted"; fi
  log_contains 'fail: untrusted update' || fail "signature refusal was not logged"
  [[ "$(git -C "$CASE/home/dotfiles" log -1 --format=%s)" == seed ]] || fail "unsigned update moved HEAD"
  [[ ! -s "$INSTALL_LOG" ]] || fail "unsigned update invoked the installer"

  /usr/bin/ssh-keygen -qt ed25519 -N '' -f "$CASE/other"
  git_quiet -C "$CASE/seed" -c user.signingkey="$CASE/other" commit -q -S --allow-empty -m other-signer
  git_quiet -C "$CASE/seed" push -q "$CASE/origin.git" main
  if auto_update --run; then fail "signature from an untrusted key was accepted"; fi
  [[ "$(git -C "$CASE/home/dotfiles" log -1 --format=%s)" == seed ]] || fail "untrusted signer moved HEAD"
}

test_run_uses_local_signers_for_relocated_state() {
  new_repo relocated-state
  local local_dir="$CASE/home/Library/Application Support/dotfiles"
  mkdir -p "$CASE/volume/state/dotfiles" "$local_dir"
  ln -s "$CASE/volume" "$CASE/home/.local"
  cp "$CASE/signers" "$local_dir/update-allowed-signers"
  : >"$CASE/volume/state/dotfiles/update-allowed-signers"
  push_change signed -S
  (unset DOTFILES_UPDATE_SIGNERS_FILE; auto_update --run) || fail "local signer selection failed"
  [[ -s "$INSTALL_LOG" ]] || fail "did not install with local signers"
  : >"$INSTALL_LOG"
  cp "$CASE/signers" "$CASE/volume/state/dotfiles/update-allowed-signers"
  chmod 0666 "$local_dir/update-allowed-signers"
  if (unset DOTFILES_UPDATE_SIGNERS_FILE; auto_update --run); then
    fail "unsafe local signers allowed fallback to external storage"
  fi
  [[ ! -s "$INSTALL_LOG" ]] || fail "unsafe signers allowed install"
  auto_update --run || fail "explicit signers did not take priority"
}

test_run_skips_dirty_tree_and_other_branches() {
  new_repo skip
  push_change second -S
  printf 'local\n' >>"$CASE/home/dotfiles/install.sh"
  auto_update --run
  log_contains 'skip: working tree has local changes' || fail "dirty tree was not skipped"
  grep -q 'local' "$CASE/home/dotfiles/install.sh" || fail "local change was clobbered"
  git -C "$CASE/home/dotfiles" checkout -q -- install.sh
  git -C "$CASE/home/dotfiles" checkout -q -b topic
  auto_update --run
  log_contains "skip: HEAD is 'topic'" || fail "non-main branch was not skipped"
  [[ ! -s "$INSTALL_LOG" ]] || fail "skipped runs still installed"
  [[ "$(git -C "$CASE/home/dotfiles" log -1 --format=%s)" == seed ]] || fail "skipped run moved HEAD"
}

test_run_skips_when_another_run_holds_the_lock() {
  new_repo lock
  mkdir -p "$CASE/home/Library/Logs/dotfiles/auto-update.lock"
  printf '%s\n' "$$" >"$CASE/home/Library/Logs/dotfiles/auto-update.lock/pid"
  auto_update --run
  log_contains 'skip: another update is running' || fail "concurrent run was not skipped"
  [[ ! -s "$INSTALL_LOG" ]] || fail "locked run still installed"
}

test_run_preserves_disjoint_local_edits() {
  new_repo local-edits
  local repo="$CASE/home/dotfiles"
  printf 'local\n' >>"$repo/agents/codex/AGENTS.md"
  printf '# local\n' >>"$repo/sh/.zprofile"
  push_change unrelated -S
  auto_update --run
  [[ "$(git -C "$repo" log -1 --format=%s)" == unrelated ]] || fail "unrelated update skipped"
  [[ -s "$INSTALL_LOG" ]] || fail "disjoint edits blocked install"
  grep -qx 'local' "$repo/agents/codex/AGENTS.md" || fail "lost local instructions"
  grep -qx '# local' "$repo/sh/.zprofile" || fail "lost local profile"
  : >"$INSTALL_LOG"
  git -C "$repo" add -- sh/.zprofile
  push_change staged -S
  auto_update --run
  [[ ! -s "$INSTALL_LOG" ]] || fail "staged changes should block update"
  git -C "$repo" restore --staged -- sh/.zprofile
  printf 'remote\n' >>"$CASE/seed/agents/codex/AGENTS.md"
  git -C "$CASE/seed" add -- agents/codex/AGENTS.md
  push_change overlap -S
  auto_update --run
  [[ "$(git -C "$repo" log -1 --format=%s)" == unrelated ]] || fail "conflicting update advanced HEAD"
  [[ ! -s "$INSTALL_LOG" ]] || fail "conflicting changes allowed install"
  grep -qx 'local' "$repo/agents/codex/AGENTS.md" || fail "overwrote local instructions"
}

test_piped_install_clones_then_runs_the_checkout() {
  new_repo bootstrap
  rm -rf "$CASE/home/dotfiles"
  HOME="$CASE/home" DOTFILES_REPO_URL="$CASE/origin.git" \
    /bin/bash -s -- --dry-run <"$REPO_ROOT/install.sh" >/dev/null
  [[ -f "$CASE/home/dotfiles/utilities/auto-update.sh" ]] || fail "bootstrap did not clone into ~/dotfiles"
  grep -q '^install --dry-run stdin=0$' "$INSTALL_LOG" || fail "bootstrap did not exec the checkout with its args"

  push_change second -S
  HOME="$CASE/home" DOTFILES_REPO_URL="$CASE/origin.git" \
    /bin/bash -s <"$REPO_ROOT/install.sh" >/dev/null
  [[ "$(git -C "$CASE/home/dotfiles" log -1 --format=%s)" == second ]] || fail "bootstrap did not update the existing checkout"
}

test_piped_install_rejects_unsigned_clone() {
  new_repo bootstrap-untrusted
  push_change unsigned
  if HOME="$CASE/home" DOTFILES_REPO_URL="$CASE/origin.git" DOTFILES_TARGET="$CASE/new" \
    /bin/bash -s <"$REPO_ROOT/install.sh" >/dev/null 2>&1; then
    fail "bootstrap accepted an unsigned commit"
  fi
  [[ ! -e "$CASE/new" && ! -s "$INSTALL_LOG" ]] || fail "failed clone left a checkout or invoked the installer"
}

test_agent_install_is_idempotent_and_uninstall_removes_it
test_recovery_agent_is_host_scoped
test_run_fast_forwards_and_installs
test_run_rejects_untrusted_updates
test_run_uses_local_signers_for_relocated_state
test_run_skips_dirty_tree_and_other_branches
test_run_preserves_disjoint_local_edits
test_run_skips_when_another_run_holds_the_lock
test_piped_install_clones_then_runs_the_checkout
test_piped_install_rejects_unsigned_clone
printf '%s\n' 'PASS: auto-update tests'
