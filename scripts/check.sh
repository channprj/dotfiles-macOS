#!/usr/bin/env bash

set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

DOTFILES_REQUIRE_SHELLCHECK=1 ./tests/run.sh
./scripts/check-secrets.sh
