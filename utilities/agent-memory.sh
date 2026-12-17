#!/usr/bin/env bash
# Install or update the shared coding-memory CLI from channprj/memory.
# An existing ~/.local/bin/agent-memory symlink selects its checkout.
# Otherwise the checkout is ~/.local/share/agent-memory/checkout.
# Usage: utilities/agent-memory.sh [--remove]

set -euo pipefail

canonical="${AGENT_MEMORY_CHECKOUT:-$HOME/.local/share/agent-memory/checkout}"
link="$HOME/.local/bin/agent-memory"

origin_ok() {
  local url="" status=1
  url="$(git -C "$1" config --local --get remote.origin.url 2>/dev/null || true)"
  shopt -s nocasematch
  if [[ "$url" =~ ^(https://github\.com/|ssh://git@github\.com/|git@github\.com:)channprj/memory(\.git)?/?$ ]]; then
    status=0
  fi
  shopt -u nocasematch
  return "$status"
}

checkout_of() {
  local snapshot=""
  snapshot="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1")"
  dirname -- "$snapshot"
}

if [[ "${1:-}" == "--remove" ]]; then
  if [[ ! -L "$link" ]]; then
    exit 0
  fi
  python3 -I "$(checkout_of "$link")/install.py" --remove
  exit 0
fi

if [[ -n "${DOTFILES_TEST_BREW_STATE:-}" || "${DOTFILES_SKIP_AGENT_MEMORY:-0}" == 1 ]]; then
  exit 0
fi

repo=""
if [[ -L "$link" ]]; then
  repo="$(checkout_of "$link")"
elif [[ -d "$canonical/.git" || -f "$canonical/.git" ]]; then
  repo="$canonical"
else
  if ! command -v gh >/dev/null 2>&1; then
    printf 'agent-memory: GitHub CLI is required\n' >&2
    exit 1
  fi
  mkdir -p -- "$(dirname -- "$canonical")"
  gh repo clone channprj/memory "$canonical" -- --branch main --single-branch
  repo="$canonical"
fi

if ! origin_ok "$repo"; then
  printf 'agent-memory: %s is not channprj/memory\n' "$repo" >&2
  exit 1
fi

branch="$(git -C "$repo" symbolic-ref --quiet --short HEAD || true)"
changes="$(git -C "$repo" -c color.ui=false status --porcelain --untracked-files=no)"
if [[ "$branch" != main ]]; then
  printf 'agent-memory: not updating %s (%s)\n' "$repo" "${branch:-detached}" >&2
elif [[ -n "$changes" ]]; then
  printf 'agent-memory: not updating %s (local changes)\n' "$repo" >&2
elif ! GIT_TERMINAL_PROMPT=0 git -C "$repo" fetch --quiet origin refs/heads/main; then
  printf 'agent-memory: could not fetch; installing the current checkout\n' >&2
elif ! git -C "$repo" merge --ff-only --quiet FETCH_HEAD; then
  printf 'agent-memory: could not fast-forward; installing the current checkout\n' >&2
fi

python3 -I "$repo/install.py"
