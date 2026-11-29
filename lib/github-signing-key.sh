# shellcheck shell=bash

GITHUB_SSH_KEY="$HOME/.ssh/id_ed25519-github"
GITHUB_SSH_FINGERPRINT="${DOTFILES_GITHUB_SSH_FINGERPRINT:-SHA256:Jgif6ev+unIYD8PHk0lBd3e76qQM/6Km6ES/oiEQQdo}"

github_signing_key_present() {
  [[ -f "$GITHUB_SSH_KEY" && -f "$GITHUB_SSH_KEY.pub" ]]
}

github_signing_key_needed() {
  [[ "${DOTFILES_SKIP_GITHUB_SIGNING_KEY:-0}" != 1 &&
    "${DOTFILES_AUTO_UPDATE_RUN:-0}" != 1 ]] && ! github_signing_key_present
}

github_signing_fingerprint() {
  local key=""

  key="$(/usr/bin/ssh-keygen -lf "$1" 2>/dev/null)" || return 1
  awk '{print $2}' <<<"$key"
}

check_existing_github_signing_key() {
  local mode="" public_fingerprint="" private_fingerprint=""

  if [[ -L "$GITHUB_SSH_KEY" || -L "$GITHUB_SSH_KEY.pub" || ! -O "$GITHUB_SSH_KEY" ]]; then
    warn "existing GitHub SSH key has unexpected ownership or uses a symlink"
    return
  fi
  if ! mode="$(stat -f '%Lp' "$GITHUB_SSH_KEY")" || (( (8#$mode & 077) != 0 )); then
    warn "existing GitHub SSH private key permissions should be 0600 or stricter"
    return
  fi
  if ! public_fingerprint="$(github_signing_fingerprint "$GITHUB_SSH_KEY.pub")" ||
    [[ "$public_fingerprint" != "$GITHUB_SSH_FINGERPRINT" ]]; then
    warn "existing GitHub SSH public key does not match the expected fingerprint"
    return
  fi
  if ! private_fingerprint="$(/usr/bin/ssh-keygen -y -P '' -f "$GITHUB_SSH_KEY" 2>/dev/null |
    github_signing_fingerprint /dev/stdin)"; then
    warn "could not verify the existing GitHub SSH private key without unlocking it"
  elif [[ "$private_fingerprint" != "$public_fingerprint" ]]; then
    warn "existing GitHub SSH private and public keys do not match"
  fi
}

github_signing_op_supported() {
  local version=""

  [[ -x "$1" ]] && version="$("$1" --version 2>/dev/null)" || return 1
  [[ "$version" =~ ^([0-9]+)\.([0-9]+)\. ]] &&
    (( BASH_REMATCH[1] > 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] >= 22) ))
}

resolve_github_signing_op() {
  local cli="" prefix="" action=install

  cli="$(command -v op)" || cli=""
  if github_signing_op_supported "$cli"; then
    printf '%s\n' "$cli"
    return 0
  fi
  if ! prefix="$(brew --prefix 2>/dev/null)"; then
    err "importing the GitHub SSH key requires 1Password CLI 2.22 or later"
    return 1
  fi
  cli="$prefix/bin/op"
  if ! github_signing_op_supported "$cli"; then
    if brew list --cask 1password-cli >/dev/null 2>&1; then
      action=upgrade
    fi
    info "brew $action --cask 1password-cli" >&2
    brew "$action" --cask 1password-cli >&2 || return 1
    if ! github_signing_op_supported "$cli"; then
      err "Homebrew did not provide a compatible 1Password CLI at $cli"
      return 1
    fi
  fi
  printf '%s\n' "$cli"
}

find_github_signing_key() {
  local op_cli="$1"
  local expected_fingerprint="$2"
  local account="$3"
  local items="" vault="" item="" fingerprint=""

  if ! items="$("$op_cli" item list --account "$account" --categories 'SSH Key' --format=json 2>/dev/null |
    jq -r '.[] | [.vault.id, .id] | @tsv')"; then
    err "could not list SSH keys in 1Password. Unlock the app and enable CLI integration."
    return 1
  fi

  while IFS=$'\t' read -r vault item; do
    [[ -n "$vault" && -n "$item" ]] || continue
    if fingerprint="$("$op_cli" read --account "$account" "op://$vault/$item/public key" 2>/dev/null |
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
  local expected_fingerprint="$GITHUB_SSH_FINGERPRINT"
  local account="${OP_ACCOUNT:-my.1password.com}"
  local op_cli="" reference="" stage="" mode="" private_key=""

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
    if ! command -v jq >/dev/null; then
      err "importing the GitHub SSH key requires jq"
      return 1
    fi
    op_cli="$(resolve_github_signing_op)" || return 1
    export OP_BIOMETRIC_UNLOCK_ENABLED="${OP_BIOMETRIC_UNLOCK_ENABLED:-true}"
    reference="$(find_github_signing_key "$op_cli" "$expected_fingerprint" "$account")" || return 1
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
    if ! "$op_cli" read --account "$account" "$reference" >"$private_key" 2>/dev/null; then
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
