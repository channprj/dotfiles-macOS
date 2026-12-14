#!/usr/bin/env zsh

emulate -L zsh
setopt errexit nounset pipefail

typeset -a calls=()

tccutil() {
  calls+=("$*")
}

source "${0:A:h:h}/sh/.zshfunc"

if (( ! $+functions[reset-iterm2-permissions] )); then
  print -u2 "reset-iterm2-permissions is not defined"
  exit 1
fi

reset-iterm2-permissions

typeset -a expected=(
  "reset SystemPolicyRemovableVolumes com.googlecode.iterm2"
  "reset SystemPolicyAllFiles com.googlecode.iterm2"
)

if [[ "${(j:\n:)calls}" != "${(j:\n:)expected}" ]]; then
  print -u2 "unexpected tccutil calls"
  print -u2 "expected: ${(j: | :)expected}"
  print -u2 "actual:   ${(j: | :)calls}"
  exit 1
fi

test_tmp="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-zshfunc-test.XXXXXX")"
trap '/bin/rm -rf -- "$test_tmp"' EXIT

(
  mkdir "$test_tmp/updaters"
  cp "${0:A:h}/fixtures/fake-curl" "$test_tmp/updaters/curl"
  chmod +x "$test_tmp/updaters/curl"
  for tool in claude codex grok opencode npm; do
    ln -s /usr/bin/true "$test_tmp/updaters/$tool"
  done
  export PATH="$test_tmp/updaters:/usr/bin:/bin"
  output="$(update-agents)"
  [[ "$output" == *"FAKE_CURL_INSTALL https://antigravity.google/cli/install.sh"* ]]
)

print "PASS: Zsh functions reset iTerm2 permissions and run vendor installers"
