#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d /tmp/dotfiles-agent-memory.XXXXXX)
trap 'rm -rf -- "$TEST_ROOT"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

new_case() {
  local name="$1"
  CASE="$TEST_ROOT/$name"
  CASE_HOME="$CASE/home"
  CASE_BIN="$CASE/bin"
  LOG="$CASE/log"
  mkdir -p "$CASE_HOME" "$CASE_BIN"
  : >"$LOG"
  cat >"$CASE_BIN/git" <<'EOF'
#!/bin/bash
printf 'git' >>"$LOG"
for arg in "$@"; do printf ' %q' "$arg" >>"$LOG"; done
printf '\n' >>"$LOG"
while [[ ${1:-} == -C || ${1:-} == -c ]]; do
  shift 2
done
case "${1:-}" in
  status)
    if [[ -n ${DIRTY_FILE:-} && -f ${DIRTY_FILE:-} ]]; then
      printf ' M README.md\n'
    fi
    ;;
  symbolic-ref) printf 'main\n' ;;
  config)
    if [[ -n ${BAD_ORIGIN_FILE:-} && -f ${BAD_ORIGIN_FILE:-} ]]; then
      printf 'https://github.com/other/memory.git\n'
    else
      printf 'https://github.com/channprj/memory.git\n'
    fi
    ;;
  fetch|merge) ;;
  *) printf 'unexpected git %s\n' "${1:-}" >&2; exit 1 ;;
esac
EOF
  cat >"$CASE_BIN/gh" <<'EOF'
#!/bin/bash
printf 'gh' >>"$LOG"
for arg in "$@"; do printf ' %q' "$arg" >>"$LOG"; done
printf '\n' >>"$LOG"
[[ ${1:-} == repo && ${2:-} == clone && ${3:-} == channprj/memory ]] || exit 1
mkdir -p -- "$4/.git"
EOF
  cat >"$CASE_BIN/python3" <<'EOF'
#!/bin/bash
printf 'python' >>"$LOG"
for arg in "$@"; do printf ' %q' "$arg" >>"$LOG"; done
printf '\n' >>"$LOG"
if [[ ${1:-} == -c ]]; then
  exec /usr/bin/python3 "$@"
fi
exit 0
EOF
  chmod +x "$CASE_BIN/git" "$CASE_BIN/gh" "$CASE_BIN/python3"
}

run_script() {
  PATH="$CASE_BIN:/usr/bin:/bin" \
    HOME="$CASE_HOME" \
    LOG="$LOG" \
    AGENT_MEMORY_CHECKOUT="${AGENT_MEMORY_CHECKOUT:-$CASE_HOME/.local/share/agent-memory/checkout}" \
    "$REPO_ROOT/utilities/agent-memory.sh" "$@"
}

test_clone_then_update_without_cloning_again() {
  new_case clone
  run_script
  grep -q 'gh repo clone channprj/memory' "$LOG" || fail "first run did not clone"
  : >"$LOG"
  run_script
  grep -q 'gh ' "$LOG" && fail "second run cloned again"
  grep -q 'git -C' "$LOG" || fail "second run did not update the checkout"
  grep -q 'fetch' "$LOG" || fail "second run did not fetch"
  grep -q 'python -I' "$LOG" || fail "installer did not run"
}

test_reuses_linked_checkout() {
  new_case linked
  local repo="$CASE/existing"
  mkdir -p "$repo" "$CASE_HOME/.local/bin"
  : >"$repo/.agent-memory"
  ln -s "$repo/.agent-memory" "$CASE_HOME/.local/bin/agent-memory"
  run_script
  grep -q 'gh ' "$LOG" && fail "linked checkout was cloned"
  grep -F "$repo" "$LOG" >/dev/null || fail "linked checkout was not updated"
}

test_dirty_checkout_is_not_fetched() {
  new_case dirty
  mkdir -p "$CASE_HOME/.local/share/agent-memory/checkout/.git"
  : >"$CASE/dirty"
  DIRTY_FILE="$CASE/dirty" run_script
  grep -q 'fetch' "$LOG" && fail "dirty checkout was fetched"
  grep -q 'python -I' "$LOG" || fail "dirty checkout skipped install"
}

test_rejects_other_origin() {
  new_case origin
  mkdir -p "$CASE_HOME/.local/share/agent-memory/checkout/.git"
  : >"$CASE/bad"
  if BAD_ORIGIN_FILE="$CASE/bad" run_script; then
    fail "accepted a checkout of another repository"
  fi
}

test_remove_without_install_is_a_noop() {
  new_case remove
  run_script --remove
  [[ ! -s "$LOG" ]] || fail "remove without a symlink invoked a tool"
}

test_test_harness_skips_install() {
  new_case harness
  DOTFILES_TEST_BREW_STATE="$CASE/state" run_script
  [[ ! -s "$LOG" ]] || fail "test harness ran the installer"
}

test_clone_then_update_without_cloning_again
test_reuses_linked_checkout
test_dirty_checkout_is_not_fetched
test_rejects_other_origin
test_remove_without_install_is_a_noop
test_test_harness_skips_install
printf 'PASS: agent-memory installer\n'
