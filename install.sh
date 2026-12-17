#!/usr/bin/env bash
#
# install.sh - Transactionally link managed dotfiles into $HOME.
#
# Usage:
#   ./install.sh [-n|--dry-run] [--module <terminal|gnupg|brew>]... [--all]
#   ./install.sh [-h|--help]
#   /bin/bash <install.sh downloaded over HTTPS> [<options>]
#
# Run outside a checkout (for example piped from curl), it clones
# $DOTFILES_REPO_URL into ${DOTFILES_TARGET:-~/dotfiles}, or fast-forwards an
# existing clean main checkout there, and then runs that checkout's
# install.sh with the same options.
#
# A real install also applies the iTerm2 session-restoration preferences in
# utilities/iterm-session-restore.sh. Installer tests set
# DOTFILES_TEST_BREW_STATE and skip that step so they do not change the
# login user's preferences.
#
# A manual install sources ~/.zshrc once in a new zsh process. The shell
# that launched install.sh keeps its old environment.

set -o pipefail
umask 077

verify_dotfiles_update() (
  local checkout="$1" commit="$2"
  local signers="${DOTFILES_UPDATE_SIGNERS_FILE:-$HOME/.local/state/dotfiles/update-allowed-signers}"
  local checkout_path="" signers_parent="" mode=""

  [[ "$commit" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && "$signers" == /* ]] || return 1
  checkout_path="$(CDPATH='' cd -P -- "$checkout" && pwd)" || return 1
  if [[ ! -e "$signers" && ! -L "$signers" && -z "${DOTFILES_UPDATE_SIGNERS_FILE:-}" ]]; then
    mkdir -p -- "$(dirname -- "$signers")" || return 1
  fi
  signers_parent="$(CDPATH='' cd -P -- "$(dirname -- "$signers")" && pwd)" || return 1
  if [[ "$signers_parent/" == "$checkout_path/"* ]]; then
    printf '%s\n' 'error: update signers must be stored outside the checkout' >&2
    return 1
  fi
  if [[ ! -e "$signers" && ! -L "$signers" && -z "${DOTFILES_UPDATE_SIGNERS_FILE:-}" ]]; then
    set -o noclobber
    printf '%s\n' 'channprj namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOh+5JQWiI/1XEvMphsob+EePwp9LVthsLVvJ6RqVDYp' >"$signers" || return 1
  fi
  if [[ ! -f "$signers" || -L "$signers" || ! -O "$signers" ]] ||
    ! mode="$(stat -f '%Lp' "$signers")" || (( (8#$mode & 022) != 0 )); then
    printf 'error: unsafe update signers file %s\n' "$signers" >&2
    return 1
  fi
  git -C "$checkout" \
    -c gpg.ssh.allowedSignersFile="$signers" -c gpg.ssh.program=/usr/bin/ssh-keygen \
    -c gpg.minTrustLevel=fully -c gpg.openpgp.program=/usr/bin/false \
    -c gpg.x509.program=/usr/bin/false verify-commit "$commit"
)

if [[ "${1:-}" == --verify-update ]]; then
  [[ "$#" == 3 ]] || exit 2
  verify_dotfiles_update "$2" "$3"
  exit $?
fi

bootstrap_clone() (
  local repo_url="$1" target="$2" staging="" commit=""

  mkdir -p -- "$(dirname -- "$target")" || return 1
  staging="$(mktemp -d "$target.bootstrap.XXXXXX")" || return 1
  trap 'if [[ -d "$staging" ]]; then rm -rf -- "$staging"; fi' EXIT
  git clone --quiet --no-checkout --branch main -- "$repo_url" "$staging" </dev/null || return 1
  commit="$(git -C "$staging" rev-parse --verify HEAD)" || return 1
  verify_dotfiles_update "$staging" "$commit" || return 1
  git -C "$staging" checkout --quiet --force main || return 1
  mv -hn "$staging" "$target" && [[ ! -d "$staging" ]]
)

bootstrap_checkout() {
  local here=""
  local repo_url="${DOTFILES_REPO_URL:-https://github.com/channprj/dotfiles-macOS.git}"
  local target="${DOTFILES_TARGET:-$HOME/dotfiles}"
  local commit=""

  if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    here="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    [[ -f "$here/lib/links.sh" && -f "$here/lib/transaction.sh" ]] && return 0
  fi

  printf '==> dotfiles bootstrap: %s -> %s\n' "$repo_url" "$target"
  if [[ "$(uname -s)" != Darwin ]]; then
    printf 'error: this installer currently supports macOS only\n' >&2
    exit 1
  fi
  for here in /opt/homebrew/bin /usr/local/bin; do
    [[ -x "$here/brew" && ":$PATH:" != *":$here:"* ]] && PATH="$here:$PATH"
  done
  if ! git --version >/dev/null 2>&1; then
    xcode-select --install >/dev/null 2>&1 || true
    printf 'error: git is missing. Finish the Xcode Command Line Tools install, then rerun.\n' >&2
    exit 1
  fi

  export GIT_TERMINAL_PROMPT=0
  if [[ -d "$target/.git" ]]; then
    if [[ "$(git -C "$target" symbolic-ref --quiet --short HEAD)" != main ||
      -n "$(git -C "$target" status --porcelain)" ]]; then
      printf 'error: %s must be a clean main checkout to bootstrap\n' "$target" >&2
      exit 1
    fi
    git -C "$target" fetch --quiet origin refs/heads/main </dev/null || exit 1
    commit="$(git -C "$target" rev-parse --verify 'FETCH_HEAD^{commit}')" || exit 1
    git -C "$target" merge-base --is-ancestor HEAD "$commit" || exit 1
    verify_dotfiles_update "$target" "$commit" || exit 1
    git -C "$target" merge --ff-only --quiet "$commit" || exit 1
  elif [[ -e "$target" || -L "$target" ]]; then
    printf 'error: %s exists but is not a git checkout\n' "$target" >&2
    exit 1
  else
    bootstrap_clone "$repo_url" "$target" || exit 1
  fi

  # Piped from curl, stdin is the rest of this script; never hand it on.
  if [[ -t 0 ]]; then
    exec /bin/bash "$target/install.sh" "$@"
  fi
  exec /bin/bash "$target/install.sh" "$@" </dev/null
}
bootstrap_checkout "$@"

DOTFILES_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR_PHYSICAL="$(CDPATH='' cd -P -- "$DOTFILES_DIR" && pwd)"
BACKUP_ROOT="${DOTFILES_BACKUP_DIR:-$HOME/.dotfiles-backup}"
DRY_RUN=0
INSTALL_TERMINAL=0
INSTALL_GNUPG=0
INSTALL_BREW=0
ACTIVE_INSTALL_DIR=""
ACTIVE_INSTALL_ID=""
INSTALL_DIR=""
INSTALL_ID=""
RUN_ID=""
RUN_RECEIPT=""
MANIFEST_BACKUP=""
MUTATION_COUNT=0
PLAN_CHANGE_COUNT=0
RECEIPT_CHANGED=0
ACTIVE_POINTER_CREATED=0

SELECTED_MODULES=()
SELECTED_SOURCES=()
SELECTED_DESTINATIONS=()
ACTIVE_MODULES=()
ACTIVE_SOURCES=()
ACTIVE_DESTINATIONS=()
ACTIVE_KINDS=()
ACTIVE_BACKUPS=()
ACTIVE_LINK_TARGETS=()
ACTIVE_STATUSES=()
PLAN_MODULES=()
PLAN_SOURCES=()
PLAN_DESTINATIONS=()
PLAN_ACTIONS=()
PLAN_KINDS=()
PLAN_BACKUPS=()
PLAN_OLD_TARGETS=()
PLAN_NEW_TARGETS=()
MUTATION_TYPES=()
MUTATION_DESTINATIONS=()
MUTATION_BACKUPS=()
MUTATION_OLD_TARGETS=()
MUTATION_NEW_TARGETS=()
RUN_CREATED_PARENTS=()
MANAGED_PARENTS=()
ZSH_PLUGIN_FORMULAE=(
  zsh-completions
  zsh-autosuggestions
  zsh-syntax-highlighting
)
# Commands the linked config runs directly. Homebrew formula names differ
# from the binary names for delta, Neovim, ripgrep, and the tree-sitter CLI.
# curl is keg-only and cc comes from the Xcode CLT, so those stay warnings.
BREW_COMMANDS=(
  "delta|git-delta"
  "git-lfs|git-lfs"
  "fzf|fzf"
  "nvim|neovim"
  "git|git"
  "tree-sitter|tree-sitter-cli"
  "rg|ripgrep"
  "fd|fd"
)
# Same first-time installers as update-agents. A present command is left alone.
SCRIPT_COMMANDS=(
  "claude|https://claude.ai/install.sh|bash"
  "codex|https://chatgpt.com/codex/install.sh|sh"
  "grok|https://x.ai/cli/install.sh|bash"
  "opencode|https://opencode.ai/install|bash"
  "agy|https://antigravity.google/cli/install.sh|bash"
)
MISSING_ZSH_PLUGIN_FORMULAE=()
MISSING_BREW_NAMES=()
MISSING_BREW_FORMULAE=()
MISSING_SCRIPT_NAMES=()
MISSING_SCRIPT_URLS=()
MISSING_SCRIPT_SHELLS=()
TOOL_FAILURE_NAMES=()
TOOL_FAILURE_LOGS=()
TOOL_LOG_DIR=""
GROK_CONFIG_SAVE_DIR=""
BREW_MISSING=0

# shellcheck source=lib/links.sh
source "$DOTFILES_DIR/lib/links.sh"
# shellcheck source=lib/transaction.sh
source "$DOTFILES_DIR/lib/transaction.sh"
# shellcheck source=lib/github-signing-key.sh
source "$DOTFILES_DIR/lib/github-signing-key.sh"
# shellcheck source=lib/vendor-installer.sh
source "$DOTFILES_DIR/lib/vendor-installer.sh"
dotfiles_init_colors

usage() {
  sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

cleanup() {
  restore_grok_config
  dotfiles_release_lock
}
trap cleanup EXIT
trap 'exit 130' INT TERM

selected_index_for() {
  local destination="$1"
  local index=0

  while (( index < ${#SELECTED_DESTINATIONS[@]} )); do
    if [[ "${SELECTED_DESTINATIONS[$index]}" == "$destination" ]]; then
      printf '%s' "$index"
      return 0
    fi
    index=$((index + 1))
  done
  printf '%s' '-1'
}

active_index_for() {
  local destination="$1"
  local index=0

  while (( index < ${#ACTIVE_DESTINATIONS[@]} )); do
    if [[ "${ACTIVE_DESTINATIONS[$index]}" == "$destination" ]]; then
      printf '%s' "$index"
      return 0
    fi
    index=$((index + 1))
  done
  printf '%s' '-1'
}

parent_is_managed() {
  local path="$1"
  local existing=""

  for existing in "${MANAGED_PARENTS[@]}" "${RUN_CREATED_PARENTS[@]}"; do
    [[ "$existing" == "$path" ]] && return 0
  done
  return 1
}

managed_parent_exists() {
  local path="$1"
  local existing=""

  for existing in "${MANAGED_PARENTS[@]}"; do
    [[ "$existing" == "$path" ]] && return 0
  done
  return 1
}

add_selected_group() {
  local module="$1"
  shift
  local entry=""
  local source=""
  local destination=""
  local existing_index=0

  for entry in "$@"; do
    source="${entry%%:*}"
    destination="${entry#*:}"
    existing_index="$(selected_index_for "$destination")"
    if (( existing_index >= 0 )); then
      if [[ "${SELECTED_SOURCES[$existing_index]}" != "$source" ]]; then
        err "duplicate destination has different sources: ~/$destination"
        return 1
      fi
      continue
    fi
    SELECTED_MODULES+=("$module")
    SELECTED_SOURCES+=("$source")
    SELECTED_DESTINATIONS+=("$destination")
  done
}

parse_args() {
  local module=""

  while (( $# > 0 )); do
    case "$1" in
      -n | --dry-run)
        DRY_RUN=1
        shift
        ;;
      --module)
        if (( $# < 2 )); then
          err "--module requires terminal, gnupg, or brew"
          return 2
        fi
        module="$2"
        case "$module" in
          terminal) INSTALL_TERMINAL=1 ;;
          gnupg) INSTALL_GNUPG=1 ;;
          brew) INSTALL_BREW=1 ;;
          *)
            err "unknown module: $module"
            return 2
            ;;
        esac
        shift 2
        ;;
      --all)
        INSTALL_TERMINAL=1
        INSTALL_GNUPG=1
        INSTALL_BREW=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        err "unknown argument: $1"
        return 2
        ;;
    esac
  done
}

load_active_manifest() {
  local module=""
  local source=""
  local destination=""
  local original_kind=""
  local backup_path=""
  local installed_target=""
  local status=""
  local duplicate_index=0

  [[ -n "$ACTIVE_INSTALL_DIR" ]] || return 0
  while IFS=$'\t' read -r module source destination original_kind backup_path installed_target status; do
    [[ "$module" == module ]] && continue
    [[ -n "$module" ]] || continue
    dotfiles_validate_field module "$module" || return 1
    dotfiles_validate_relative_path source "$source" || return 1
    dotfiles_validate_relative_path destination "$destination" || return 1
    dotfiles_validate_field original_kind "$original_kind" || return 1
    dotfiles_validate_field installed_link_target "$installed_target" || return 1
    [[ "$installed_target" == /* ]] || {
      err "installed link target must be absolute: $installed_target"
      return 1
    }
    case "$module" in
      default | terminal | gnupg | brew) ;;
      *) err "invalid module in active manifest: $module"; return 1 ;;
    esac
    case "$original_kind" in
      absent | file | directory | symlink | adopted) ;;
      *) err "invalid original kind in active manifest: $original_kind"; return 1 ;;
    esac
    [[ "$status" == linked ]] || {
      err "invalid active manifest status for ~/$destination: $status"
      return 1
    }
    if [[ "$backup_path" != - ]]; then
      dotfiles_validate_relative_path backup_path "$backup_path" || return 1
      [[ "$backup_path" == originals/* ]] || {
        err "unsafe backup path in manifest: $backup_path"
        return 1
      }
    fi
    duplicate_index="$(active_index_for "$destination")"
    (( duplicate_index < 0 )) || {
      err "duplicate destination in active manifest: ~/$destination"
      return 1
    }
    # The corporate identity belongs to the machine. Keep both the local file
    # and any original backup, but release the destination from management.
    if [[ "$source" == git/.gitconfig-corp && "$destination" == .gitconfig-corp ]]; then
      RECEIPT_CHANGED=1
      continue
    fi
    ACTIVE_MODULES+=("$module")
    ACTIVE_SOURCES+=("$source")
    ACTIVE_DESTINATIONS+=("$destination")
    ACTIVE_KINDS+=("$original_kind")
    ACTIVE_BACKUPS+=("$backup_path")
    ACTIVE_LINK_TARGETS+=("$installed_target")
    ACTIVE_STATUSES+=("$status")
  done <"$ACTIVE_INSTALL_DIR/manifest.tsv"

  (( ${#ACTIVE_DESTINATIONS[@]} > 0 || RECEIPT_CHANGED )) || {
    err "active manifest has no managed targets: $ACTIVE_INSTALL_DIR/manifest.tsv"
    return 1
  }

  if [[ -f "$ACTIVE_INSTALL_DIR/parents.tsv" ]]; then
    while IFS= read -r destination; do
      [[ -n "$destination" ]] || continue
      dotfiles_validate_relative_path parent "$destination" || return 1
      MANAGED_PARENTS+=("$destination")
    done <"$ACTIVE_INSTALL_DIR/parents.tsv"
  fi
}

merge_active_inventory() {
  local index=0
  local selected_index=0

  while (( index < ${#ACTIVE_DESTINATIONS[@]} )); do
    selected_index="$(selected_index_for "${ACTIVE_DESTINATIONS[$index]}")"
    if (( selected_index < 0 )); then
      SELECTED_MODULES+=("${ACTIVE_MODULES[$index]}")
      SELECTED_SOURCES+=("${ACTIVE_SOURCES[$index]}")
      SELECTED_DESTINATIONS+=("${ACTIVE_DESTINATIONS[$index]}")
    fi
    index=$((index + 1))
  done
}

validate_source() {
  local relative_source="$1"
  local source="$DOTFILES_DIR/$relative_source"
  local source_parent=""

  dotfiles_validate_relative_path source "$relative_source" || return 1
  if ! dotfiles_path_exists "$source"; then
    err "missing source in repository: $relative_source"
    return 1
  fi
  source_parent="$(CDPATH='' cd -P -- "$(dirname -- "$source")" && pwd)" || return 1
  case "$source_parent/" in
    "$DOTFILES_DIR_PHYSICAL/"*) ;;
    *)
      err "source escapes repository: $relative_source"
      return 1
      ;;
  esac
}

# ~/.zsh-welcome is often a local file. Leave an existing path alone.
leave_existing_welcome() {
  local destination="$1"
  local destination_absolute="$2"

  [[ "$destination" == .zsh-welcome ]] && dotfiles_path_exists "$destination_absolute"
}

build_plan() {
  local index=0
  local active_index=0
  local module=""
  local source=""
  local destination=""
  local source_absolute=""
  local destination_absolute=""
  local current_target=""
  local action=""
  local original_kind=""
  local backup_path="-"
  local old_target="-"

  PLAN_MODULES=()
  PLAN_SOURCES=()
  PLAN_DESTINATIONS=()
  PLAN_ACTIONS=()
  PLAN_KINDS=()
  PLAN_BACKUPS=()
  PLAN_OLD_TARGETS=()
  PLAN_NEW_TARGETS=()
  PLAN_CHANGE_COUNT=0

  while (( index < ${#SELECTED_DESTINATIONS[@]} )); do
    module="${SELECTED_MODULES[$index]}"
    source="${SELECTED_SOURCES[$index]}"
    destination="${SELECTED_DESTINATIONS[$index]}"
    source_absolute="$DOTFILES_DIR/$source"
    destination_absolute="$HOME/$destination"

    dotfiles_validate_field module "$module" || return 1
    dotfiles_validate_relative_path destination "$destination" || return 1
    validate_source "$source" || return 1
    active_index="$(active_index_for "$destination")"
    if (( active_index >= 0 )) && [[ "${ACTIVE_LINK_TARGETS[$active_index]}" == "$source_absolute" ]]; then
      dotfiles_check_backup_overlap "$destination_absolute" "$source_absolute" || return 1
    else
      dotfiles_check_backup_overlap "$destination_absolute" || return 1
    fi
    action=""
    backup_path="-"
    old_target="-"

    if (( active_index >= 0 )); then
      original_kind="${ACTIVE_KINDS[$active_index]}"
      backup_path="${ACTIVE_BACKUPS[$active_index]}"
      old_target="${ACTIVE_LINK_TARGETS[$active_index]}"
      if [[ ! -L "$destination_absolute" ]]; then
        if leave_existing_welcome "$destination" "$destination_absolute"; then
          action="pass"
        elif [[ "$destination" == .config/nvim ]]; then
          if ! dotfiles_path_exists "$destination_absolute"; then
            action="link"
          elif [[ "$backup_path" == - ]] || ! dotfiles_path_exists "$ACTIVE_INSTALL_DIR/$backup_path"; then
            action="backup-link"
            if [[ -d "$destination_absolute" ]]; then
              original_kind="directory"
            else
              original_kind="file"
            fi
            backup_path="originals/$destination"
          else
            action="overwrite"
          fi
          PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
        else
          err "managed target was replaced; refusing to overwrite: ~/$destination"
          return 1
        fi
      else
        current_target="$(readlink "$destination_absolute")" || return 1
        if [[ "$current_target" != "$old_target" ]]; then
          if leave_existing_welcome "$destination" "$destination_absolute"; then
            action="pass"
          else
            err "managed symlink changed outside the installer: ~/$destination"
            return 1
          fi
        elif [[ "$old_target" == "$source_absolute" ]]; then
          action="unchanged"
        else
          action="relink"
          PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
        fi
      fi
    elif [[ -L "$destination_absolute" ]]; then
      current_target="$(readlink "$destination_absolute")" || return 1
      if [[ "$current_target" == "$source_absolute" ]]; then
        action="adopt"
        original_kind="adopted"
        PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
      elif leave_existing_welcome "$destination" "$destination_absolute"; then
        action="pass"
        original_kind="symlink"
        old_target="$current_target"
      else
        action="backup-link"
        original_kind="symlink"
        backup_path="originals/$destination"
        old_target="$current_target"
        PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
      fi
    elif [[ -d "$destination_absolute" ]]; then
      if leave_existing_welcome "$destination" "$destination_absolute"; then
        action="pass"
        original_kind="directory"
      else
        action="backup-link"
        original_kind="directory"
        backup_path="originals/$destination"
        PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
      fi
    elif [[ -e "$destination_absolute" ]]; then
      if leave_existing_welcome "$destination" "$destination_absolute"; then
        action="pass"
        original_kind="file"
      else
        action="backup-link"
        original_kind="file"
        backup_path="originals/$destination"
        PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
      fi
    else
      action="link"
      original_kind="absent"
      PLAN_CHANGE_COUNT=$((PLAN_CHANGE_COUNT + 1))
    fi

    PLAN_MODULES+=("$module")
    PLAN_SOURCES+=("$source")
    PLAN_DESTINATIONS+=("$destination")
    PLAN_ACTIONS+=("$action")
    PLAN_KINDS+=("$original_kind")
    PLAN_BACKUPS+=("$backup_path")
    PLAN_OLD_TARGETS+=("$old_target")
    PLAN_NEW_TARGETS+=("$source_absolute")
    index=$((index + 1))
  done

}

print_apply_plan() {
  local index=0
  local action=""

  while (( index < ${#PLAN_DESTINATIONS[@]} )); do
    action="${PLAN_ACTIONS[$index]}"
    case "$action" in
      unchanged) skip "$HOME/${PLAN_DESTINATIONS[$index]} already managed" ;;
      pass) skip "$HOME/${PLAN_DESTINATIONS[$index]} already exists" ;;
      adopt) info "adopt ~/${PLAN_DESTINATIONS[$index]}" ;;
      relink) info "repair ~/${PLAN_DESTINATIONS[$index]} for repository relocation" ;;
      backup-link) info "backup and link ~/${PLAN_DESTINATIONS[$index]}" ;;
      overwrite) info "overwrite ~/${PLAN_DESTINATIONS[$index]}" ;;
      link) info "link ~/${PLAN_DESTINATIONS[$index]}" ;;
    esac
    index=$((index + 1))
  done
}

planned_installation_dir() {
  if [[ -n "$ACTIVE_INSTALL_DIR" ]]; then
    printf '%s' "$ACTIVE_INSTALL_DIR"
  else
    printf '%s/installations/<new-installation-id>' "$BACKUP_ROOT"
  fi
}

print_dry_run_plan() {
  local index=0
  local action=""
  local destination=""
  local backup=""
  local installation_dir=""

  installation_dir="$(planned_installation_dir)"
  dotfiles_plan_heading "Install dry-run"
  dotfiles_plan_detail repository "$DOTFILES_DIR" "$c_magenta"
  dotfiles_plan_detail "backup root" "$BACKUP_ROOT" "$c_yellow"
  dotfiles_plan_detail receipt "$installation_dir/manifest.tsv"
  dotfiles_plan_detail changes "$PLAN_CHANGE_COUNT of ${#PLAN_DESTINATIONS[@]} managed targets"
  if (( RECEIPT_CHANGED )); then
    dotfiles_plan_detail receipt "stop managing ~/.gitconfig-corp without modifying it"
  fi
  log ""

  while (( index < ${#PLAN_DESTINATIONS[@]} )); do
    action="${PLAN_ACTIONS[$index]}"
    destination="$HOME/${PLAN_DESTINATIONS[$index]}"
    backup="${PLAN_BACKUPS[$index]}"

    case "$action" in
      unchanged)
        dotfiles_plan_item "$c_dim" UNCHANGED "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "keep existing managed symlink"
        dotfiles_plan_detail current "${PLAN_KINDS[$index]}"
        if [[ "$backup" == - ]]; then
          dotfiles_plan_detail backup "not required (original: ${PLAN_KINDS[$index]})"
        else
          dotfiles_plan_detail backup "retained at $installation_dir/$backup" "$c_yellow"
        fi
        ;;
      pass)
        dotfiles_plan_item "$c_dim" PASS "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "leave the existing path unchanged"
        dotfiles_plan_detail current "existing path kept"
        dotfiles_plan_detail backup "not required"
        ;;
      adopt)
        dotfiles_plan_item "$c_cyan" ADOPT "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "record existing symlink without replacing it"
        dotfiles_plan_detail current "symlink already points to source"
        dotfiles_plan_detail backup "not required (existing repository symlink)"
        ;;
      relink)
        dotfiles_plan_item "$c_yellow" RELINK "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "replace owned symlink after repository relocation"
        dotfiles_plan_detail previous "${PLAN_OLD_TARGETS[$index]}"
        if [[ "$backup" == - ]]; then
          dotfiles_plan_detail backup "not required (original: ${PLAN_KINDS[$index]})"
        else
          dotfiles_plan_detail backup "retained at $installation_dir/$backup" "$c_yellow"
        fi
        ;;
      backup-link)
        dotfiles_plan_item "$c_yellow" "BACKUP + LINK" "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "move current ${PLAN_KINDS[$index]}, then create symlink"
        dotfiles_plan_detail current "${PLAN_KINDS[$index]}"
        dotfiles_plan_detail backup "$installation_dir/$backup" "$c_yellow"
        ;;
      overwrite)
        dotfiles_plan_item "$c_yellow" OVERWRITE "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "replace the current path with the managed symlink"
        dotfiles_plan_detail current "replaced path"
        dotfiles_plan_detail backup "not required"
        ;;
      link)
        dotfiles_plan_item "$c_green" LINK "$destination"
        dotfiles_plan_detail module "${PLAN_MODULES[$index]}"
        dotfiles_plan_detail source "${PLAN_NEW_TARGETS[$index]}" "$c_magenta"
        dotfiles_plan_detail method "create symlink (destination -> source)"
        dotfiles_plan_detail current absent
        dotfiles_plan_detail backup "not required (destination is absent)"
        ;;
    esac
    index=$((index + 1))
  done
}

resolve_missing_tools() {
  local formula=""
  local entry=""
  local name=""
  local rest=""
  local url=""
  local shell_name=""

  MISSING_ZSH_PLUGIN_FORMULAE=()
  MISSING_BREW_NAMES=()
  MISSING_BREW_FORMULAE=()
  MISSING_SCRIPT_NAMES=()
  MISSING_SCRIPT_URLS=()
  MISSING_SCRIPT_SHELLS=()
  BREW_MISSING=0

  if ! command -v brew >/dev/null 2>&1; then
    BREW_MISSING=1
  fi

  if (( BREW_MISSING )); then
    MISSING_ZSH_PLUGIN_FORMULAE=("${ZSH_PLUGIN_FORMULAE[@]}")
  else
    for formula in "${ZSH_PLUGIN_FORMULAE[@]}"; do
      if ! brew list --formula "$formula" >/dev/null 2>&1; then
        MISSING_ZSH_PLUGIN_FORMULAE+=("$formula")
      fi
    done
  fi

  for entry in "${BREW_COMMANDS[@]}"; do
    name="${entry%%|*}"
    formula="${entry#*|}"
    if ! command -v "$name" >/dev/null 2>&1; then
      MISSING_BREW_NAMES+=("$name")
      MISSING_BREW_FORMULAE+=("$formula")
    fi
  done

  [[ "${DOTFILES_AUTO_UPDATE_RUN:-0}" != 1 ]] || return 0
  for entry in "${SCRIPT_COMMANDS[@]}"; do
    name="${entry%%|*}"
    rest="${entry#*|}"
    url="${rest%%|*}"
    shell_name="${rest#*|}"
    if ! command -v "$name" >/dev/null 2>&1; then
      MISSING_SCRIPT_NAMES+=("$name")
      MISSING_SCRIPT_URLS+=("$url")
      MISSING_SCRIPT_SHELLS+=("$shell_name")
    fi
  done
}

print_tool_plan() {
  local index=0

  if (( ${#MISSING_ZSH_PLUGIN_FORMULAE[@]} == 0 )); then
    skip "Zsh completion, autosuggestion, and highlighting plugins already installed"
  elif (( DRY_RUN )); then
    info "would install: ${MISSING_ZSH_PLUGIN_FORMULAE[*]}"
  else
    info "brew install ${MISSING_ZSH_PLUGIN_FORMULAE[*]}"
  fi

  if [[ "${DOTFILES_AUTO_UPDATE_RUN:-0}" == 1 ]]; then
    skip "vendor CLI setup runs during manual installs"
  elif (( ${#MISSING_BREW_NAMES[@]} == 0 && ${#MISSING_SCRIPT_NAMES[@]} == 0 )); then
    skip "Homebrew commands and coding CLIs already installed"
  fi
  while (( index < ${#MISSING_BREW_NAMES[@]} )); do
    if (( DRY_RUN )); then
      info "would install: ${MISSING_BREW_NAMES[$index]} (brew install ${MISSING_BREW_FORMULAE[$index]})"
    else
      info "brew install ${MISSING_BREW_FORMULAE[$index]}"
    fi
    index=$((index + 1))
  done
  index=0
  while (( index < ${#MISSING_SCRIPT_NAMES[@]} )); do
    if (( DRY_RUN )); then
      info "would install: ${MISSING_SCRIPT_NAMES[$index]} (${MISSING_SCRIPT_URLS[$index]})"
    else
      info "install ${MISSING_SCRIPT_NAMES[$index]} from ${MISSING_SCRIPT_URLS[$index]}"
    fi
    index=$((index + 1))
  done
  if (( DRY_RUN && BREW_MISSING && (${#MISSING_ZSH_PLUGIN_FORMULAE[@]} + ${#MISSING_BREW_NAMES[@]} > 0) )); then
    warn "Homebrew is not installed; those brew installs would fail and linking would continue"
  fi
}

ensure_tool_log_dir() {
  if [[ -n "$TOOL_LOG_DIR" ]]; then
    return 0
  fi
  TOOL_LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-tool-logs.XXXXXX")" || return 1
  chmod 0700 "$TOOL_LOG_DIR" || return 1
}

record_tool_failure() {
  TOOL_FAILURE_NAMES+=("$1")
  TOOL_FAILURE_LOGS+=("$2")
}

install_one_brew_tool() {
  local name="$1"
  local formula="$2"
  local log="$3"

  if (( BREW_MISSING )); then
    printf '%s\n' "Homebrew is not installed" >"$log"
    record_tool_failure "$name" "$log"
    return 0
  fi
  if DOTFILES_TOOL_NAME="$name" brew install "$formula" >"$log" 2>&1; then
    cat "$log"
    return 0
  fi
  record_tool_failure "$name" "$log"
}

save_grok_config() {
  local config="$HOME/.grok/config.toml"

  if [[ -f "$config" || -L "$config" ]]; then
    # The Grok installer rewrites its config, including when it is a symlink.
    GROK_CONFIG_SAVE_DIR="$(mktemp -d "$HOME/.grok/.dotfiles-install.XXXXXX")" || return 1
    mv -h "$config" "$GROK_CONFIG_SAVE_DIR/original" || return 1
  fi
}

restore_grok_config() {
  local config="$HOME/.grok/config.toml"
  local original="$GROK_CONFIG_SAVE_DIR/original"

  [[ -n "$GROK_CONFIG_SAVE_DIR" ]] || return 0
  if dotfiles_path_exists "$original"; then
    if [[ -d "$config" && ! -L "$config" ]] || ! mv -fh "$original" "$config"; then
      err "could not restore Grok config; original saved at $original"
      return 1
    fi
  fi
  rmdir "$GROK_CONFIG_SAVE_DIR" || return 1
  GROK_CONFIG_SAVE_DIR=""
}

install_one_script_tool() {
  local name="$1"
  local url="$2"
  local shell_name="$3"
  local log="$4"
  local status=0
  local installer_env=("DOTFILES_TOOL_NAME=$name")
  local installer_args=()

  if ! command -v curl >/dev/null 2>&1; then
    printf '%s\n' "curl is not installed" >"$log"
    record_tool_failure "$name" "$log"
    return 0
  fi
  if ! command -v "$shell_name" >/dev/null 2>&1; then
    printf '%s\n' "$shell_name is not installed" >"$log"
    record_tool_failure "$name" "$log"
    return 0
  fi
  case "$name" in
    grok)
      save_grok_config || return 1
      # Dotfiles already set up Grok's PATH and completions.
      installer_env+=("SHELL=")
      ;;
    codex)
      # The default bin directory is already in the managed shell's PATH.
      if [[ -z "${CODEX_INSTALL_DIR:-}" ]]; then
        installer_env+=("PATH=$PATH:$HOME/.local/bin")
      fi
      ;;
    opencode) installer_args=(-s -- --no-modify-path) ;;
  esac
  (
    export "${installer_env[@]}"
    run_vendor_installer "$url" "$shell_name" "${installer_args[@]}"
  ) >>"$log" 2>&1 || status=$?
  if [[ "$name" == grok ]]; then
    restore_grok_config || return 1
  fi
  if (( status == 0 )); then
    cat "$log"
    return 0
  fi
  record_tool_failure "$name" "$log"
}

install_missing_tools() {
  local index=0
  local pending=0

  pending=$((${#MISSING_ZSH_PLUGIN_FORMULAE[@]} + ${#MISSING_BREW_NAMES[@]} + ${#MISSING_SCRIPT_NAMES[@]}))
  (( pending > 0 )) || return 0
  ensure_tool_log_dir || return 1

  while (( index < ${#MISSING_ZSH_PLUGIN_FORMULAE[@]} )); do
    install_one_brew_tool \
      "${MISSING_ZSH_PLUGIN_FORMULAE[$index]}" \
      "${MISSING_ZSH_PLUGIN_FORMULAE[$index]}" \
      "$TOOL_LOG_DIR/${MISSING_ZSH_PLUGIN_FORMULAE[$index]}.log"
    index=$((index + 1))
  done
  index=0
  while (( index < ${#MISSING_BREW_NAMES[@]} )); do
    install_one_brew_tool \
      "${MISSING_BREW_NAMES[$index]}" \
      "${MISSING_BREW_FORMULAE[$index]}" \
      "$TOOL_LOG_DIR/${MISSING_BREW_NAMES[$index]}.log"
    index=$((index + 1))
  done
  index=0
  while (( index < ${#MISSING_SCRIPT_NAMES[@]} )); do
    install_one_script_tool \
      "${MISSING_SCRIPT_NAMES[$index]}" \
      "${MISSING_SCRIPT_URLS[$index]}" \
      "${MISSING_SCRIPT_SHELLS[$index]}" \
      "$TOOL_LOG_DIR/${MISSING_SCRIPT_NAMES[$index]}.log" || return 1
    index=$((index + 1))
  done
}

source_zshrc_once() {
  local zshrc="$HOME/.zshrc"

  # A background agent cannot answer prompts from interactive shell plugins.
  if (( DRY_RUN )) || [[ "${DOTFILES_AUTO_UPDATE_RUN:-0}" == 1 ]]; then
    return 0
  fi
  if [[ -n "${DOTFILES_TEST_BREW_STATE:-}" && "${DOTFILES_TEST_SOURCE_ZSHRC:-0}" != 1 ]]; then
    return 0
  fi
  [[ -r "$zshrc" ]] || return 0
  if ! command -v zsh >/dev/null 2>&1; then
    warn "zsh is missing; skipped source $zshrc"
    return 0
  fi
  info "source $zshrc"
  # -f skips the automatic rc files, so this is the one source.
  zsh -dfc 'source "$HOME/.zshrc"' </dev/null || warn "could not source $zshrc"
}

report_tool_failures() {
  local index=0
  local line=""

  (( ${#TOOL_FAILURE_NAMES[@]} > 0 )) || return 0
  err "tool install failed (${#TOOL_FAILURE_NAMES[@]})"
  while (( index < ${#TOOL_FAILURE_NAMES[@]} )); do
    err "install failed: ${TOOL_FAILURE_NAMES[$index]}"
    err "log: ${TOOL_FAILURE_LOGS[$index]}"
    if [[ -f "${TOOL_FAILURE_LOGS[$index]}" ]]; then
      while IFS= read -r line; do
        printf '    %s\n' "$line" >&2
      done <"${TOOL_FAILURE_LOGS[$index]}"
    fi
    index=$((index + 1))
  done
  return 1
}

record_created_parent() {
  local parent_relative="$1"

  if parent_is_managed "$parent_relative"; then
    return 0
  fi
  RUN_CREATED_PARENTS+=("$parent_relative")
  printf '# parent\t%s\n' "$parent_relative" >>"$RUN_RECEIPT"
}

ensure_home_parent() {
  local destination="$1"
  local parent=""
  local candidate=""
  local relative=""
  local missing=()
  local index=0

  parent="$(dirname -- "$destination")" || return 1
  candidate="$parent"
  case "$parent/" in
    "$HOME/"*) ;;
    *) err "destination parent escapes HOME: $parent"; return 1 ;;
  esac

  while [[ "$candidate" != "$HOME" && ! -d "$candidate" ]]; do
    if dotfiles_path_exists "$candidate"; then
      err "destination parent is not a directory: $candidate"
      return 1
    fi
    missing+=("$candidate")
    candidate="$(dirname -- "$candidate")"
  done

  index=$((${#missing[@]} - 1))
  while (( index >= 0 )); do
    candidate="${missing[$index]}"
    mkdir "$candidate" || return 1
    relative="${candidate#"$HOME/"}"
    if [[ "$relative" == .gnupg ]]; then
      chmod 0700 "$candidate" || return 1
    else
      chmod 0755 "$candidate" || return 1
    fi
    record_created_parent "$relative" || return 1
    index=$((index - 1))
  done
}

record_mutation() {
  MUTATION_TYPES+=("$1")
  MUTATION_DESTINATIONS+=("$2")
  MUTATION_BACKUPS+=("$3")
  MUTATION_OLD_TARGETS+=("$4")
  MUTATION_NEW_TARGETS+=("$5")
}

maybe_inject_failure() {
  local fail_after="${DOTFILES_TEST_FAIL_AFTER:-}"

  MUTATION_COUNT=$((MUTATION_COUNT + 1))
  if [[ -n "$fail_after" && "$fail_after" =~ ^[0-9]+$ ]] && (( MUTATION_COUNT == fail_after )); then
    err "injected install failure after mutation $MUTATION_COUNT"
    return 1
  fi
}

apply_plan() {
  local index=0
  local action=""
  local destination_absolute=""
  local backup_absolute=""
  local backup_parent=""

  while (( index < ${#PLAN_DESTINATIONS[@]} )); do
    action="${PLAN_ACTIONS[$index]}"
    destination_absolute="$HOME/${PLAN_DESTINATIONS[$index]}"
    if [[ "$action" == unchanged ]]; then
      dotfiles_check_backup_overlap "$destination_absolute" "${PLAN_NEW_TARGETS[$index]}" || return 1
    else
      dotfiles_check_backup_overlap "$destination_absolute" || return 1
    fi
    backup_absolute="-"
    if [[ "${PLAN_BACKUPS[$index]}" != - ]]; then
      backup_absolute="$INSTALL_DIR/${PLAN_BACKUPS[$index]}"
    fi

    case "$action" in
      unchanged | adopt | pass)
        ;;
      backup-link)
        dotfiles_check_backup_parent "$INSTALL_DIR/originals" "$backup_absolute" || return 1
        backup_parent="$(dirname -- "$backup_absolute")"
        mkdir -p "$backup_parent" || return 1
        chmod 0700 "$INSTALL_DIR/originals" "$backup_parent" 2>/dev/null || true
        if dotfiles_path_exists "$backup_absolute"; then
          err "backup path already exists: $backup_absolute"
          return 1
        fi
        mv "$destination_absolute" "$backup_absolute" || return 1
        record_mutation backup "$destination_absolute" "$backup_absolute" "${PLAN_OLD_TARGETS[$index]}" "${PLAN_NEW_TARGETS[$index]}"
        ensure_home_parent "$destination_absolute" || return 1
        ln -s "${PLAN_NEW_TARGETS[$index]}" "$destination_absolute" || return 1
        maybe_inject_failure || return 1
        ;;
      link)
        ensure_home_parent "$destination_absolute" || return 1
        if dotfiles_path_exists "$destination_absolute"; then
          err "destination appeared during install: $destination_absolute"
          return 1
        fi
        ln -sh "${PLAN_NEW_TARGETS[$index]}" "$destination_absolute" || return 1
        record_mutation link "$destination_absolute" - - "${PLAN_NEW_TARGETS[$index]}"
        maybe_inject_failure || return 1
        ;;
      relink)
        unlink "$destination_absolute" || return 1
        record_mutation relink "$destination_absolute" - "${PLAN_OLD_TARGETS[$index]}" "${PLAN_NEW_TARGETS[$index]}"
        ln -s "${PLAN_NEW_TARGETS[$index]}" "$destination_absolute" || return 1
        maybe_inject_failure || return 1
        ;;
      overwrite)
        backup_absolute="$INSTALL_DIR/displaced/${PLAN_DESTINATIONS[$index]}"
        dotfiles_check_backup_parent "$INSTALL_DIR/displaced" "$backup_absolute" || return 1
        backup_parent="$(dirname -- "$backup_absolute")"
        mkdir -p "$backup_parent" || return 1
        chmod 0700 "$INSTALL_DIR/displaced" "$backup_parent" 2>/dev/null || true
        if dotfiles_path_exists "$backup_absolute"; then
          err "displaced path already exists: $backup_absolute"
          return 1
        fi
        mv "$destination_absolute" "$backup_absolute" || return 1
        record_mutation backup "$destination_absolute" "$backup_absolute" "${PLAN_OLD_TARGETS[$index]}" "${PLAN_NEW_TARGETS[$index]}"
        ensure_home_parent "$destination_absolute" || return 1
        ln -s "${PLAN_NEW_TARGETS[$index]}" "$destination_absolute" || return 1
        maybe_inject_failure || return 1
        ;;
      *)
        err "unknown install action: $action"
        return 1
        ;;
    esac

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tapplied\n' \
      "${PLAN_MODULES[$index]}" "${PLAN_SOURCES[$index]}" "${PLAN_DESTINATIONS[$index]}" \
      "$action" "${PLAN_KINDS[$index]}" "${PLAN_BACKUPS[$index]}" \
      "${PLAN_OLD_TARGETS[$index]}" "${PLAN_NEW_TARGETS[$index]}" >>"$RUN_RECEIPT"
    index=$((index + 1))
  done
}

rollback_install() {
  local index=$((${#MUTATION_TYPES[@]} - 1))
  local mutation_type=""
  local destination=""
  local backup=""
  local old_target=""
  local new_target=""
  local current_target=""
  local rollback_failed=0
  local parent_relative=""
  local parent_absolute=""

  warn "install failed; rolling back this run"
  while (( index >= 0 )); do
    mutation_type="${MUTATION_TYPES[$index]}"
    destination="${MUTATION_DESTINATIONS[$index]}"
    backup="${MUTATION_BACKUPS[$index]}"
    old_target="${MUTATION_OLD_TARGETS[$index]}"
    new_target="${MUTATION_NEW_TARGETS[$index]}"

    if [[ "${DOTFILES_TEST_FAIL_ROLLBACK:-0}" == 1 ]]; then
      rollback_failed=1
      index=$((index - 1))
      continue
    fi

    if [[ -L "$destination" ]]; then
      current_target="$(readlink "$destination")" || current_target=""
      if [[ "$current_target" == "$new_target" ]]; then
        unlink "$destination" || rollback_failed=1
      elif [[ "$mutation_type" != relink || "$current_target" != "$old_target" ]]; then
        rollback_failed=1
      fi
    elif dotfiles_path_exists "$destination"; then
      rollback_failed=1
    fi

    case "$mutation_type" in
      backup)
        if ! dotfiles_path_exists "$destination" && dotfiles_path_exists "$backup"; then
          mv "$backup" "$destination" || rollback_failed=1
        elif ! dotfiles_path_exists "$destination"; then
          rollback_failed=1
        fi
        ;;
      relink)
        if ! dotfiles_path_exists "$destination"; then
          ln -s "$old_target" "$destination" || rollback_failed=1
        fi
        ;;
      link)
        ;;
    esac
    index=$((index - 1))
  done

  index=$((${#RUN_CREATED_PARENTS[@]} - 1))
  while (( index >= 0 )); do
    parent_relative="${RUN_CREATED_PARENTS[$index]}"
    parent_absolute="$HOME/$parent_relative"
    rmdir "$parent_absolute" 2>/dev/null || true
    index=$((index - 1))
  done

  if [[ -n "$MANIFEST_BACKUP" && -f "$MANIFEST_BACKUP" ]]; then
    mv "$MANIFEST_BACKUP" "$INSTALL_DIR/manifest.tsv" || rollback_failed=1
  fi
  if (( ACTIVE_POINTER_CREATED )) && [[ -L "$BACKUP_ROOT/active" ]]; then
    if [[ "$(readlink "$BACKUP_ROOT/active")" == "installations/$INSTALL_ID" ]]; then
      unlink "$BACKUP_ROOT/active" || rollback_failed=1
    else
      rollback_failed=1
    fi
  fi

  if (( rollback_failed )); then
    dotfiles_receipt_result "$RUN_RECEIPT" recovery-required
    err "rollback is incomplete; preserve and inspect: $RUN_RECEIPT"
    return 1
  fi

  dotfiles_receipt_result "$RUN_RECEIPT" rolled_back
  ok "install rollback restored the previous state"
  return 0
}

discard_overwritten_paths() {
  local displaced="$INSTALL_DIR/displaced"

  if [[ -d "$displaced" ]]; then
    rm -rf -- "$displaced" || warn "could not remove overwritten copy: $displaced"
  fi
}

update_active_arrays() {
  local index=0
  local active_index=0

  while (( index < ${#PLAN_DESTINATIONS[@]} )); do
    if [[ "${PLAN_ACTIONS[$index]}" == pass ]]; then
      index=$((index + 1))
      continue
    fi
    active_index="$(active_index_for "${PLAN_DESTINATIONS[$index]}")"
    if (( active_index >= 0 )); then
      ACTIVE_MODULES[$active_index]="${PLAN_MODULES[$index]}"
      ACTIVE_SOURCES[$active_index]="${PLAN_SOURCES[$index]}"
      ACTIVE_LINK_TARGETS[$active_index]="${PLAN_NEW_TARGETS[$index]}"
      ACTIVE_STATUSES[$active_index]=linked
      if [[ "${PLAN_ACTIONS[$index]}" == backup-link ]]; then
        ACTIVE_KINDS[$active_index]="${PLAN_KINDS[$index]}"
        ACTIVE_BACKUPS[$active_index]="${PLAN_BACKUPS[$index]}"
      fi
    else
      ACTIVE_MODULES+=("${PLAN_MODULES[$index]}")
      ACTIVE_SOURCES+=("${PLAN_SOURCES[$index]}")
      ACTIVE_DESTINATIONS+=("${PLAN_DESTINATIONS[$index]}")
      ACTIVE_KINDS+=("${PLAN_KINDS[$index]}")
      ACTIVE_BACKUPS+=("${PLAN_BACKUPS[$index]}")
      ACTIVE_LINK_TARGETS+=("${PLAN_NEW_TARGETS[$index]}")
      ACTIVE_STATUSES+=(linked)
    fi
    index=$((index + 1))
  done

  for index in "${!RUN_CREATED_PARENTS[@]}"; do
    if ! managed_parent_exists "${RUN_CREATED_PARENTS[$index]}"; then
      MANAGED_PARENTS+=("${RUN_CREATED_PARENTS[$index]}")
    fi
  done
}

commit_active_receipt() {
  local manifest_tmp="$INSTALL_DIR/manifest.tsv.tmp-$$"
  local repository_tmp="$INSTALL_DIR/repository-path.tmp-$$"
  local parents_tmp="$INSTALL_DIR/parents.tsv.tmp-$$"
  local active_tmp="$BACKUP_ROOT/active.tmp-$$"
  local index=0

  update_active_arrays
  dotfiles_write_manifest_header >"$manifest_tmp" || return 1
  while (( index < ${#ACTIVE_DESTINATIONS[@]} )); do
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "${ACTIVE_MODULES[$index]}" "${ACTIVE_SOURCES[$index]}" "${ACTIVE_DESTINATIONS[$index]}" \
      "${ACTIVE_KINDS[$index]}" "${ACTIVE_BACKUPS[$index]}" \
      "${ACTIVE_LINK_TARGETS[$index]}" "${ACTIVE_STATUSES[$index]}" >>"$manifest_tmp"
    index=$((index + 1))
  done
  printf '%s\n' "$DOTFILES_DIR" >"$repository_tmp" || return 1
  : >"$parents_tmp" || return 1
  for index in "${!MANAGED_PARENTS[@]}"; do
    printf '%s\n' "${MANAGED_PARENTS[$index]}" >>"$parents_tmp"
  done
  chmod 0600 "$manifest_tmp" "$repository_tmp" "$parents_tmp" || return 1

  if [[ -f "$INSTALL_DIR/manifest.tsv" ]]; then
    MANIFEST_BACKUP="$INSTALL_DIR/manifest.tsv.before-$RUN_ID"
    cp "$INSTALL_DIR/manifest.tsv" "$MANIFEST_BACKUP" || return 1
    chmod 0600 "$MANIFEST_BACKUP" || return 1
  fi

  mv "$repository_tmp" "$INSTALL_DIR/repository-path" || return 1
  mv "$parents_tmp" "$INSTALL_DIR/parents.tsv" || return 1
  mv "$manifest_tmp" "$INSTALL_DIR/manifest.tsv" || return 1

  if [[ -z "$ACTIVE_INSTALL_ID" ]]; then
    ln -s "installations/$INSTALL_ID" "$active_tmp" || return 1
    mv -f "$active_tmp" "$BACKUP_ROOT/active" || return 1
    ACTIVE_POINTER_CREATED=1
  fi

  dotfiles_receipt_result "$RUN_RECEIPT" complete || return 1
  if [[ -n "$MANIFEST_BACKUP" ]]; then
    rm -f "$MANIFEST_BACKUP"
    MANIFEST_BACKUP=""
  fi
}

prepare_transaction() {
  local index=0

  if [[ -n "$ACTIVE_INSTALL_DIR" ]]; then
    INSTALL_DIR="$ACTIVE_INSTALL_DIR"
    INSTALL_ID="$ACTIVE_INSTALL_ID"
  else
    INSTALL_ID="$(dotfiles_new_id install "$BACKUP_ROOT/installations")"
    INSTALL_DIR="$BACKUP_ROOT/installations/$INSTALL_ID"
    mkdir "$INSTALL_DIR" || return 1
    chmod 0700 "$INSTALL_DIR" || return 1
    mkdir "$INSTALL_DIR/originals" "$INSTALL_DIR/runs" || return 1
    chmod 0700 "$INSTALL_DIR/originals" "$INSTALL_DIR/runs" || return 1
  fi

  [[ -d "$INSTALL_DIR/runs" ]] || mkdir "$INSTALL_DIR/runs" || return 1
  chmod 0700 "$INSTALL_DIR" "$INSTALL_DIR/runs" || return 1
  RUN_ID="$(dotfiles_new_id run "$INSTALL_DIR/runs")"
  RUN_RECEIPT="$INSTALL_DIR/runs/$RUN_ID.tsv"
  dotfiles_write_run_header >"$RUN_RECEIPT" || return 1
  while (( index < ${#PLAN_DESTINATIONS[@]} )); do
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tplanned\n' \
      "${PLAN_MODULES[$index]}" "${PLAN_SOURCES[$index]}" "${PLAN_DESTINATIONS[$index]}" \
      "${PLAN_ACTIONS[$index]}" "${PLAN_KINDS[$index]}" "${PLAN_BACKUPS[$index]}" \
      "${PLAN_OLD_TARGETS[$index]}" "${PLAN_NEW_TARGETS[$index]}" >>"$RUN_RECEIPT"
    index=$((index + 1))
  done
  chmod 0600 "$RUN_RECEIPT" || return 1
}

apply_claude_attribution() {
  local settings="$HOME/.claude/settings.json"

  if (( DRY_RUN )); then
    info "would disable Claude's automatic commit attribution in $settings"
    return 0
  fi
  dotfiles_check_backup_overlap "$settings" || return 1
  python3 "$DOTFILES_DIR/utilities/claude-attribution.py" "$settings"
}

apply_iterm_session_restore() {
  local script="$DOTFILES_DIR/utilities/iterm-session-restore.sh"

  if [[ -n "${DOTFILES_TEST_BREW_STATE:-}" || "${DOTFILES_SKIP_APP_PREFS:-0}" == 1 ]]; then
    return 0
  fi
  if (( DRY_RUN )); then
    "$script" --dry-run
    return 0
  fi
  "$script"
}

apply_agent_memory() {
  local script="$DOTFILES_DIR/utilities/agent-memory.sh"

  if (( DRY_RUN )); then
    info "would install or update shared coding memory"
    return 0
  fi
  if [[ -n "${DOTFILES_TEST_BREW_STATE:-}" || "${DOTFILES_SKIP_AGENT_MEMORY:-0}" == 1 ]]; then
    return 0
  fi
  "$script" || warn "could not install shared coding memory"
}

apply_auto_update_agent() {
  local script="$DOTFILES_DIR/utilities/auto-update.sh"

  if [[ -n "${DOTFILES_TEST_BREW_STATE:-}" || "${DOTFILES_SKIP_AUTO_UPDATE:-0}" == 1 ]]; then
    return 0
  fi
  if (( DRY_RUN )); then
    "$script" --dry-run
    return 0
  fi
  "$script" || warn "could not load the auto-update LaunchAgent"
}

ensure_tool_path() {
  local dir=""

  if [[ -z "${DOTFILES_TEST_BREW_STATE:-}" ]]; then
    for dir in /opt/homebrew/bin /usr/local/bin; do
      if [[ -d "$dir" && ":$PATH:" != *":$dir:"* ]]; then
        PATH="$dir:$PATH"
      fi
    done
  fi
  for dir in "$HOME/.local/bin" "$HOME/.opencode/bin" "$HOME/.grok/bin"; do
    if [[ -d "$dir" && ":$PATH:" != *":$dir:"* ]]; then
      PATH="$PATH:$dir"
    fi
  done
}

warn_if_old_git() {
  local version=""

  version="$(git --version 2>/dev/null)" || return 0
  if [[ "$version" =~ ^git\ version\ ([0-9]+)\.([0-9]+)\.([0-9]+) ]] &&
    (( BASH_REMATCH[1] < 2 || (BASH_REMATCH[1] == 2 &&
      (BASH_REMATCH[2] < 56 || (BASH_REMATCH[2] == 56 && BASH_REMATCH[3] < 1))) )); then
    warn "$version is below the checked security baseline (2.56.1). Update the Git selected by PATH."
  fi
}

main() {
  local index=0
  local status=0

  parse_args "$@" || {
    usage >&2
    return 2
  }
  ensure_tool_path
  dotfiles_validate_platform || return 1
  warn_if_old_git
  [[ -d "$HOME" && "$HOME" == /* ]] || {
    err "HOME must be an existing absolute directory: $HOME"
    return 1
  }
  dotfiles_validate_backup_root || return 1

  # A signed update must be able to restore connectivity even if an
  # unrelated managed link prevents the rest of the install.
  if (( ! DRY_RUN )) && [[ "${DOTFILES_AUTO_UPDATE_RUN:-0}" == 1 &&
    "${DOTFILES_SKIP_AUTO_UPDATE:-0}" != 1 && -z "${DOTFILES_TEST_BREW_STATE:-}" ]]; then
    "$DOTFILES_DIR/utilities/auto-update.sh" --ensure-recovery || return 1
  fi

  add_selected_group default "${LINKS_DEFAULT[@]}" || return 1
  if (( INSTALL_TERMINAL )); then
    add_selected_group terminal "${LINKS_TERMINAL[@]}" || return 1
  fi
  if (( INSTALL_GNUPG )); then
    add_selected_group gnupg "${LINKS_GNUPG[@]}" || return 1
  fi
  if (( INSTALL_BREW )); then
    add_selected_group brew "${LINKS_BREW[@]}" || return 1
  fi

  if (( DRY_RUN )); then
    dotfiles_lock_status || return 1
  else
    # The lock lives in the backup root. Check overlap before creating it.
    for index in "${!SELECTED_DESTINATIONS[@]}"; do
      dotfiles_check_backup_overlap "$HOME/${SELECTED_DESTINATIONS[$index]}" \
        "$DOTFILES_DIR/${SELECTED_SOURCES[$index]}" || return 1
    done
    dotfiles_acquire_lock install || return 1
  fi
  dotfiles_check_incomplete_receipts || return 1
  dotfiles_resolve_active_installation || return 1
  load_active_manifest || return 1
  merge_active_inventory || return 1

  build_plan || return 1
  resolve_missing_tools || return 1
  if (( DRY_RUN )); then
    print_dry_run_plan
    print_tool_plan
    if github_signing_key_needed; then
      info "would complete the GitHub SSH key pair in ~/.ssh"
    fi
    dotfiles_warn_lazyvim_dependencies "${MISSING_BREW_NAMES[@]}"
    apply_claude_attribution
    apply_iterm_session_restore || return 1
    apply_auto_update_agent
    apply_agent_memory
    warn "dry-run mode: no filesystem changes were made"
    return 0
  fi

  info "dotfiles repo: $DOTFILES_DIR"
  info "backup root: $BACKUP_ROOT"
  print_tool_plan
  install_missing_tools || return 1
  dotfiles_warn_lazyvim_dependencies

  # Upstream installers can create files that the transaction will manage.
  build_plan || {
    report_tool_failures || true
    return 1
  }
  print_apply_plan
  if (( PLAN_CHANGE_COUNT == 0 && ! RECEIPT_CHANGED )); then
    ok "install already matches the active receipt"
  else
    if ! prepare_transaction; then
      if [[ -n "$RUN_RECEIPT" && -f "$RUN_RECEIPT" ]]; then
        dotfiles_receipt_result "$RUN_RECEIPT" recovery-required
        err "transaction setup is incomplete; inspect: $RUN_RECEIPT"
      fi
      report_tool_failures || true
      return 1
    fi
    if ! apply_plan; then
      rollback_install || true
      report_tool_failures || true
      return 1
    fi
    if ! commit_active_receipt; then
      err "could not commit active receipt"
      rollback_install || true
      report_tool_failures || true
      return 1
    fi
    discard_overwritten_paths
    ok "install complete: $INSTALL_ID"
  fi

  if github_signing_key_needed; then
    install_github_signing_key || status=1
  elif [[ "${DOTFILES_SKIP_GITHUB_SIGNING_KEY:-0}" != 1 ]] && github_signing_key_present; then
    check_existing_github_signing_key
  fi
  apply_claude_attribution || status=1
  apply_iterm_session_restore || status=1
  apply_auto_update_agent
  apply_agent_memory
  source_zshrc_once
  report_tool_failures || status=1
  return "$status"
}

main "$@"
