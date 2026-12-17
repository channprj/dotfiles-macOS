#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RECOVERY="$REPO_ROOT/utilities/tailscale-recovery.sh"
TEST_ROOT=$(mktemp -d /tmp/dotfiles-tailscale-recovery.XXXXXX)
trap 'rm -rf -- "$TEST_ROOT"' EXIT

# shellcheck source=utilities/tailscale-recovery.sh
source "$RECOVERY"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/empty" "$TEST_ROOT/home"
cat >"$TEST_ROOT/bin/tailscale" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$FAKE_CALLS"
[[ "${TAILSCALE_BE_CLI:-}" == 1 ]] || exit 90
if read -r input; then exit 91; fi
printf 'https://login.example.invalid/private\n' >&2
case "$*" in
  'status --json')
    if [[ "$FAKE_STATUS_RESULT" == hang ]]; then
      exec /bin/sleep 60
    fi
    printf '%s\n' "$FAKE_STATUS"
    exit "$FAKE_STATUS_RESULT"
    ;;
  up)
    printf 'https://login.example.invalid/private\n'
    exit "$FAKE_UP_RESULT"
    ;;
  *) exit 92 ;;
esac
EOF
cat >"$TEST_ROOT/bin/pgrep" <<'EOF'
#!/bin/bash
printf 'pgrep %s\n' "$*" >>"$FAKE_CALLS"
exit "$FAKE_PGREP_RESULT"
EOF
cat >"$TEST_ROOT/bin/open" <<'EOF'
#!/bin/bash
printf 'open %s\n' "$*" >>"$FAKE_CALLS"
printf 'https://login.example.invalid/private\n' >&2
exit "$FAKE_OPEN_RESULT"
EOF
chmod +x "$TEST_ROOT/bin/"{tailscale,pgrep,open}
cp "$TEST_ROOT/bin/tailscale" "$TEST_ROOT/fake-app-cli"

run_case() {
  local name="$1" expected_result="$2" expected_message="$3" expected_calls="$4"
  local output result=0

  : >"$TEST_ROOT/calls"
  output=$(
    export HOME="$TEST_ROOT/home" PATH="${FAKE_PATH:-$TEST_ROOT/bin}"
    export FAKE_CALLS="$TEST_ROOT/calls" FAKE_STATUS="${FAKE_STATUS-}"
    export FAKE_STATUS_RESULT="${FAKE_STATUS_RESULT:-0}" FAKE_UP_RESULT="${FAKE_UP_RESULT:-0}"
    export FAKE_PGREP_RESULT="${FAKE_PGREP_RESULT:-1}" FAKE_OPEN_RESULT="${FAKE_OPEN_RESULT:-0}"
    if [[ "${FAKE_ENTRYPOINT:-0}" == 1 ]]; then
      /bin/bash "$RECOVERY"
    else
      recover_tailscale "${FAKE_APP_CLI:-$TEST_ROOT/fake-app-cli}" \
        "$TEST_ROOT/bin/open" "$TEST_ROOT/bin/pgrep"
    fi 2>&1 <<< 'this input must never reach the CLI'
  ) || result=$?
  [[ "$result" == "$expected_result" ]] || fail "$name returned $result"
  [[ "$output" == "Tailscale recovery: $expected_message" ]] || fail "$name logged an unexpected message"
  [[ "$(<"$TEST_ROOT/calls")" == "$expected_calls" ]] || fail "$name ran unexpected commands"
}

status='status --json'
status_then_up="$status"$'\nup'
status_then_pgrep="$status"$'\n'"pgrep -u $UID -x Tailscale"
status_then_open="$status_then_pgrep"$'\nopen -gj -a Tailscale'

FAKE_ENTRYPOINT=1 FAKE_STATUS='{"BackendState":"Running","AuthURL":"https://login.example.invalid/private"}' \
  run_case running 0 'already running' "$status"
FAKE_STATUS='{"BackendState":"Stopped"}' run_case stopped 0 'client brought up' "$status_then_up"
FAKE_PATH="$TEST_ROOT/empty" FAKE_STATUS='{"BackendState":"Stopped"}' \
  run_case bundle-fallback 0 'client brought up' "$status_then_up"
FAKE_PATH="$TEST_ROOT/empty" FAKE_APP_CLI="$TEST_ROOT/absent" \
  run_case missing-cli 1 'CLI unavailable' ''
FAKE_STATUS='{"BackendState":"Starting"}' run_case starting 0 'client state is pending' "$status"
for state in NeedsLogin NeedsMachineAuth; do
  FAKE_STATUS="{\"BackendState\":\"$state\",\"AuthURL\":\"https://login.example.invalid/private\"}" \
    run_case "$state" 0 'sign-in or device approval required' "$status"
done
for malformed in '{}' '[]' '{"BackendState":true}' '{"BackendState":"Stopped"} extra' \
  '{"BackendState":"Stopped"} {"BackendState":"Running"}'; do
  FAKE_STATUS="$malformed" run_case invalid 1 'invalid status response' "$status"
done
FAKE_STATUS='{"BackendState":"Stopped\n"}' run_case unexpected 1 'unrecognized backend state' "$status"
FAKE_STATUS='{"BackendState":"Stopped"}' FAKE_STATUS_RESULT=1 \
  run_case failed-with-state 1 'status unavailable' "$status"
FAKE_STATUS='{"BackendState":"Stopped"}' FAKE_UP_RESULT=1 \
  run_case up-failed 1 'bringing up the client failed or timed out' "$status_then_up"
FAKE_STATUS_RESULT=hang run_case status-hung 1 'status timed out' "$status"
FAKE_STATUS_RESULT=1 FAKE_APP_CLI="$TEST_ROOT/absent" \
  run_case absent-app 1 'status unavailable' "$status"
FAKE_STATUS_RESULT=1 FAKE_PGREP_RESULT=0 run_case app-running 1 'status unavailable' "$status_then_pgrep"
FAKE_STATUS_RESULT=1 FAKE_PGREP_RESULT=2 run_case process-check-failed 1 'status unavailable' "$status_then_pgrep"
FAKE_STATUS_RESULT=1 run_case app-launch 0 'requested app launch' "$status_then_open"
FAKE_STATUS_RESULT=1 FAKE_OPEN_RESULT=1 run_case launch-failed 1 'app launch failed or timed out' "$status_then_open"

printf '%s\n' 'PASS: Tailscale recovery'
