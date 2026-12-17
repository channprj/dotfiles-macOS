#!/bin/bash

log() {
  printf 'Tailscale recovery: %s\n' "$1"
}

run_bounded() {
  # Keep the deadline outside the CLI so that `up` can run without flags.
  /usr/bin/perl -MPOSIX=setpgid -e '
    my $seconds = shift @ARGV;
    my $pid = fork();
    exit 125 unless defined $pid;
    if ($pid == 0) {
      setpgid(0, 0) == 0 or exit 125;
      exec { $ARGV[0] } @ARGV or exit 125;
    }
    my $timed_out = 0;
    $SIG{ALRM} = sub {
      $timed_out = 1;
      kill "KILL", -$pid, $pid;
    };
    alarm $seconds;
    my $reaped = waitpid($pid, 0);
    my $status = $?;
    alarm 0;
    if ($timed_out) {
      waitpid($pid, 0) if $reaped < 0;
      exit 124;
    }
    exit 125 if $reaped < 0 || ($status & 127);
    exit($status >> 8);
  ' -- "$@" </dev/null 2>/dev/null
}

read_status() {
  local -a results
  TAILSCALE_BE_CLI=1 run_bounded 8 "$1" status --json |
    "$2" -ces 'select(length == 1) | .[0] | objects | .BackendState | strings' 2>/dev/null
  results=("${PIPESTATUS[@]}")
  [[ "${results[0]}" == 0 ]] || return "${results[0]}"
  [[ "${results[1]}" == 0 ]] || return 65
}

recover_tailscale() {
  local app_cli="$1" open_app="$2" find_process="$3"
  local cli parser state result

  cli=$(type -P tailscale) || cli="$app_cli"
  if [[ ! -x "$cli" ]]; then
    log 'CLI unavailable'
    return 1
  fi

  for parser in /usr/bin/jq /opt/homebrew/bin/jq /usr/local/bin/jq; do
    [[ ! -x "$parser" ]] || break
  done
  if [[ ! -x "$parser" ]]; then
    log 'JSON parser unavailable'
    return 1
  fi

  if state=$(read_status "$cli" "$parser"); then
    case "$state" in
      '"Running"') log 'already running' ;;
      '"NeedsLogin"'|'"NeedsMachineAuth"') log 'sign-in or device approval required' ;;
      '"Starting"'|'"NoState"') log 'client state is pending' ;;
      '"Stopped"')
        if TAILSCALE_BE_CLI=1 run_bounded 25 "$cli" up >/dev/null; then
          log 'client brought up'
        else
          log 'bringing up the client failed or timed out'
          return 1
        fi
        ;;
      *) log 'unrecognized backend state'; return 1 ;;
    esac
    return 0
  else
    result=$?
  fi

  case "$result" in
    65) log 'invalid status response'; return 1 ;;
    124) log 'status timed out'; return 1 ;;
  esac
  if [[ "$result" == 1 && -z "$state" && -x "$app_cli" ]]; then
    if run_bounded 3 "$find_process" -u "$UID" -x Tailscale >/dev/null; then
      log 'status unavailable'
      return 1
    elif [[ "$?" == 1 ]]; then
      if run_bounded 5 "$open_app" -gj -a Tailscale >/dev/null; then
        log 'requested app launch'
        return 0
      fi
      log 'app launch failed or timed out'
      return 1
    fi
  fi
  log 'status unavailable'
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  recover_tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale /usr/bin/open /usr/bin/pgrep
fi
