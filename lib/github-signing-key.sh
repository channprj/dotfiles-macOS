# shellcheck shell=bash

GITHUB_SSH_KEY="$HOME/.ssh/id_ed25519-github"

github_signing_key_needed() {
  [[ "${DOTFILES_SKIP_GITHUB_SIGNING_KEY:-0}" != 1 &&
    "${DOTFILES_AUTO_UPDATE_RUN:-0}" != 1 &&
    ! ( -f "$GITHUB_SSH_KEY" && -f "$GITHUB_SSH_KEY.pub" ) ]]
}

github_signing_fingerprint() {
  local key=""

  key="$(/usr/bin/ssh-keygen -lf "$1" 2>/dev/null)" || return 1
  awk '{print $2}' <<<"$key"
}

find_github_signing_key() {
  local expected_fingerprint="$1"
  local account="$2"
  local items="" vault="" item="" fingerprint=""

  if ! items="$(op item list --account "$account" --categories 'SSH Key' --format=json 2>/dev/null |
    jq -r '.[] | [.vault.id, .id] | @tsv')"; then
    err "could not list SSH keys in 1Password; unlock the app and enable CLI integration"
    return 1
  fi

  while IFS=$'\t' read -r vault item; do
    [[ -n "$vault" && -n "$item" ]] || continue
    if fingerprint="$(op read --account "$account" "op://$vault/$item/public key" 2>/dev/null |
      github_signing_fingerprint /dev/stdin)" && [[ "$fingerprint" == "$expected_fingerprint" ]]; then
      printf 'op://%s/%s/private key?ssh-format=openssh\n' "$vault" "$item"
      return 0
    fi
  done <<<"$items"
  err "1Password has no accessible SSH key with fingerprint $expected_fingerprint"
  return 1
}

install_github_signing_key() (
  local public_key="$GITHUB_SSH_KEY.pub"
  local ssh_dir="${GITHUB_SSH_KEY%/*}"
  local expected_fingerprint="${DOTFILES_GITHUB_SSH_FINGERPRINT:-SHA256:Jgif6ev+unIYD8PHk0lBd3e76qQM/6Km6ES/oiEQQdo}"
  local account="${OP_ACCOUNT:-my.1password.com}"
  local reference="" stage="" mode="" private_key=""

  umask 077
  if [[ -L "$ssh_dir" || -L "$GITHUB_SSH_KEY" || -L "$public_key" ]] ||
    { dotfiles_path_exists "$GITHUB_SSH_KEY" && [[ ! -f "$GITHUB_SSH_KEY" ]]; } ||
    { dotfiles_path_exists "$public_key" && [[ ! -f "$public_key" ]]; }; then
    err "cannot complete the GitHub SSH key pair at ~/.ssh/id_ed25519-github: unexpected file type"
    return 1
  fi

  private_key="$GITHUB_SSH_KEY"
  if [[ ! -f "$private_key" ]]; then
    if [[ ! "$expected_fingerprint" =~ ^SHA256:[A-Za-z0-9+/]{43}$ ]]; then
      err "invalid DOTFILES_GITHUB_SSH_FINGERPRINT"
      return 1
    fi
    if [[ -f "$public_key" && "$(github_signing_fingerprint "$public_key")" != "$expected_fingerprint" ]]; then
      err "existing ~/.ssh/id_ed25519-github.pub has a different fingerprint"
      return 1
    fi
    if ! command -v op >/dev/null || ! command -v jq >/dev/null; then
      err "importing the GitHub SSH key requires the 1Password CLI (op) and jq"
      return 1
    fi
    export OP_BIOMETRIC_UNLOCK_ENABLED="${OP_BIOMETRIC_UNLOCK_ENABLED:-true}"
    reference="$(find_github_signing_key "$expected_fingerprint" "$account")" || return 1
  fi

  if [[ ! -d "$ssh_dir" ]]; then
    mkdir -m 0700 "$ssh_dir" || return 1
  fi
  mode="$(stat -f '%Lp' "$ssh_dir")" || return 1
  if [[ ! -O "$ssh_dir" ]] || (( (8#$mode & 022) != 0 )); then
    err "cannot write SSH keys to ~/.ssh unless you own it and only you can write to it"
    return 1
  fi

  stage="$(mktemp -d "$ssh_dir/.dotfiles-github-key.XXXXXX")" || return 1
  trap 'rm -f -- "$stage/private" "$stage/public"; rmdir "$stage"' EXIT
  trap 'exit 130' INT TERM
  if [[ -n "$reference" ]]; then
    private_key="$stage/private"
    if ! op read --account "$account" "$reference" >"$private_key" 2>/dev/null; then
      err "could not export the GitHub SSH key in OpenSSH format from 1Password"
      return 1
    fi
  fi
  if ! /usr/bin/ssh-keygen -y -P '' -f "$private_key" >"$stage/public" 2>/dev/null; then
    err "could not derive the public key for ~/.ssh/id_ed25519-github"
    return 1
  fi
  if [[ -n "$reference" && "$(github_signing_fingerprint "$stage/public")" != "$expected_fingerprint" ]]; then
    err "exported 1Password private key did not match $expected_fingerprint"
    return 1
  fi

  # link(1) publishes each file without ever replacing an existing path.
  if ! dotfiles_path_exists "$public_key"; then
    chmod 0644 "$stage/public" && /bin/link "$stage/public" "$public_key" || return 1
  fi
  if [[ -n "$reference" ]]; then
    [[ "$(github_signing_fingerprint "$public_key")" == "$expected_fingerprint" ]] || return 1
    /bin/link "$private_key" "$GITHUB_SSH_KEY" || return 1
    ok "installed the GitHub SSH signing key from 1Password"
  else
    ok "restored the public key for ~/.ssh/id_ed25519-github"
  fi
)
