# shellcheck shell=bash

run_vendor_installer() (
  local url="$1" launcher="$2" script=""
  shift 2

  umask 077
  script="$(mktemp "${TMPDIR:-/tmp}/dotfiles-vendor.XXXXXX")" || return 1
  trap 'rm -f -- "$script"' EXIT
  trap 'exit 130' INT TERM
  curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --output "$script" -- "$url" || return 1
  if [[ ! -s "$script" ]]; then
    printf '%s\n' 'error: the vendor installer download was empty' >&2
    return 1
  fi
  "$launcher" "$@" <"$script"
)
