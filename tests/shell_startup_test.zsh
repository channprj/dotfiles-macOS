#!/bin/zsh

emulate -L zsh
setopt errexit nounset pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-shell.XXXXXX")"
TEST_HOME="$TEST_ROOT/home"

cleanup() {
  command rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

fail() {
  print -u2 -- "FAIL: $*"
  exit 1
}

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3 (expected '$1', got '$2')"
}

for config in .zshenv .zprofile .zshrc .zshalias .zshexec .zshfunc .zsh-welcome; do
  /bin/zsh -n "$REPO_ROOT/sh/$config"
done

mkdir -p "$TEST_HOME"
ln -s "$REPO_ROOT/sh/.zshenv" "$TEST_HOME/.zshenv"

noninteractive="$({
  env -i \
    HOME="$TEST_HOME" \
    ZDOTDIR="$TEST_HOME" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/bin" \
    /bin/zsh -c '
      source "$ZDOTDIR/.zshenv"
      unique_path=("${(u)path[@]}")
      integer path_index=1 pyenv_bin_index=0 pyenv_shims_index=0 homebrew_index=0
      typeset path_entry
      for path_entry in "${path[@]}"; do
        [[ "$path_entry" == "$HOME/.pyenv/bin" ]] && pyenv_bin_index=$path_index
        [[ "$path_entry" == "$HOME/.pyenv/shims" ]] && pyenv_shims_index=$path_index
        [[ "$path_entry" == "/opt/homebrew/bin" ]] && homebrew_index=$path_index
        (( path_index++ ))
      done
      print -r -- __DOTFILES_MARKER__
      print -r -- "$ANDROID_HOME"
      print -r -- "${PYENV_ROOT-__UNSET__}"
      print -r -- "${#path}:${#unique_path}"
      print -r -- "$pyenv_bin_index:$pyenv_shims_index:$homebrew_index"
    '
} 2>&1)"
noninteractive_lines=("${(@f)noninteractive}")

assert_eq 5 "${#noninteractive_lines}" ".zshenv emitted unexpected output"
assert_eq __DOTFILES_MARKER__ "$noninteractive_lines[1]" ".zshenv changed command output"
assert_eq "$TEST_HOME/Library/Android/sdk" "$noninteractive_lines[2]" "Android path is not HOME-relative"
path_counts=("${(@s/:/)noninteractive_lines[4]}")
assert_eq "$path_counts[1]" "$path_counts[2]" "PATH contains duplicate entries"
path_order=("${(@s/:/)noninteractive_lines[5]}")
(( path_order[1] > 0 )) || fail "pyenv bin is missing from PATH"
(( path_order[2] > 0 )) || fail "pyenv shims are missing from PATH"
(( path_order[3] > 0 )) || fail "Homebrew bin is missing from PATH"
(( path_order[1] < path_order[2] )) || fail "pyenv bin does not precede pyenv shims"
(( path_order[2] < path_order[3] )) || fail "pyenv shims do not precede Homebrew bin"
assert_eq "$TEST_HOME/.pyenv" "$noninteractive_lines[3]" "PYENV_ROOT is not HOME-relative"

mkdir -p "$TEST_HOME/.grok/bin" "$TEST_HOME/.local/bin"
ln -s "$REPO_ROOT/bin/mdner" "$TEST_HOME/.local/bin/mdner"
ln -s "$REPO_ROOT/sh/.zprofile" "$TEST_HOME/.zprofile"
/bin/sh -n "$REPO_ROOT/bin/mdner"
login="$({
  env -i \
    HOME="$TEST_HOME" \
    ZDOTDIR="$TEST_HOME" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    /bin/zsh -lc '
      integer path_index=1 local_bin_index=0 pyenv_bin_index=0 grok_bin_index=0 usr_bin_index=0
      typeset path_entry
      for path_entry in "${path[@]}"; do
        [[ "$path_entry" == "$HOME/.local/bin" ]] && local_bin_index=$path_index
        [[ "$path_entry" == "$HOME/.pyenv/bin" ]] && pyenv_bin_index=$path_index
        [[ "$path_entry" == "$HOME/.grok/bin" ]] && grok_bin_index=$path_index
        [[ "$path_entry" == "/usr/bin" ]] && usr_bin_index=$path_index
        (( path_index++ ))
      done
      print -r -- "__LOGIN_PATH__|$local_bin_index|$pyenv_bin_index|$grok_bin_index|$usr_bin_index|$EDITOR|$VISUAL|$(command -v mdner)"
    '
} 2>&1)"
login_line="${login##*$'\n'}"
[[ "$login_line" == __LOGIN_PATH__\|* ]] || fail "login shell did not report PATH: $login"
login_order=("${(@s/|/)login_line}")
(( login_order[2] > 0 )) || fail "login shell lost ~/.local/bin"
(( login_order[3] > 0 )) || fail "login shell lost pyenv bin"
(( login_order[4] > 0 )) || fail "login shell lost ~/.grok/bin"
(( login_order[5] > 0 )) || fail "login shell lost /usr/bin"
assert_eq 'mdner --wait' "$login_order[6]" "login shell did not set EDITOR for coding agents"
assert_eq 'mdner --wait' "$login_order[7]" "login shell did not set VISUAL for coding agents"
assert_eq "$TEST_HOME/.local/bin/mdner" "$login_order[8]" "login shell did not find mdner"
(( login_order[2] < login_order[3] && login_order[3] < login_order[5] )) ||
  fail "login shell did not keep user paths ahead of /usr/bin: $login_line"
(( login_order[2] < login_order[4] )) ||
  fail "login shell did not keep ~/.local/bin ahead of ~/.grok/bin: $login_line"

# Reset PATH after .zshenv so optional tools are absent while .zshrc loads.
rm "$TEST_HOME/.zshenv"
printf 'source %q\npath=(/usr/bin /bin /usr/sbin /sbin)\nexport PATH\n' \
  "$REPO_ROOT/sh/.zshenv" >"$TEST_HOME/.zshenv"
for config in .zshrc .zshalias .zshfunc .zshexec; do
  ln -s "$REPO_ROOT/sh/$config" "$TEST_HOME/$config"
done

interactive="$({
  env -i \
    HOME="$TEST_HOME" \
    ZDOTDIR="$TEST_HOME" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TERM=dumb \
    /bin/zsh -i -c 'print -r -- "$EDITOR|$VISUAL|$ZSH_THEME"'
} 2>&1)"
assert_eq 'mdner --wait|mdner --wait|dpoggi' "$interactive" "minimal interactive shell did not load cleanly"

mkdir -p "$TEST_HOME/.oh-my-zsh/custom/themes"
printf '# installed by the terminal module\n' >"$TEST_HOME/.oh-my-zsh/custom/themes/dpoggi-timestamp.zsh-theme"
theme="$({
  env -i \
    HOME="$TEST_HOME" \
    ZDOTDIR="$TEST_HOME" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TERM=dumb \
    /bin/zsh -i -c 'print -r -- "$ZSH_THEME"'
} 2>&1)"
assert_eq dpoggi-timestamp "$theme" "installed terminal theme was not selected"

plugin_prefix="$TEST_ROOT/homebrew"
plugin_bin="$TEST_ROOT/bin"
mkdir -p \
  "$plugin_bin" \
  "$plugin_prefix/share/zsh-completions" \
  "$plugin_prefix/share/zsh-autosuggestions" \
  "$plugin_prefix/share/zsh-syntax-highlighting"
cat >"$plugin_bin/brew" <<EOF
#!/bin/sh
case "\$1" in
  shellenv) printf '%s\n' 'export HOMEBREW_PREFIX=$plugin_prefix' ;;
  --prefix) printf '%s\n' '$plugin_prefix' ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$plugin_bin/brew"
cat >"$plugin_prefix/share/zsh-autosuggestions/zsh-autosuggestions.zsh" <<'EOF'
typeset -g DOTFILES_TEST_ZSH_PLUGIN_ORDER=autosuggestions
EOF
cat >"$plugin_prefix/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" <<'EOF'
DOTFILES_TEST_ZSH_PLUGIN_ORDER="${DOTFILES_TEST_ZSH_PLUGIN_ORDER},syntax-highlighting"
EOF
cat >"$plugin_bin/fzf" <<'EOF'
#!/bin/sh
case "${1:-}" in
  --zsh) printf '%s\n' 'typeset -g DOTFILES_TEST_FZF_ZSH=1' ;;
esac
EOF
chmod +x "$plugin_bin/fzf"
printf 'source %q\npath=(%q /usr/bin /bin /usr/sbin /sbin)\nexport PATH\n' \
  "$REPO_ROOT/sh/.zshenv" "$plugin_bin" >"$TEST_HOME/.zshenv"

plugin_output="$({
  env -i \
    HOME="$TEST_HOME" \
    ZDOTDIR="$TEST_HOME" \
    PATH="$plugin_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    TERM=dumb \
    /usr/bin/script -q /dev/null /bin/zsh -i -c \
      'print -r -- "__ZSH_PLUGINS__|$fpath[1]|${DOTFILES_TEST_ZSH_PLUGIN_ORDER-}|${DOTFILES_TEST_FZF_ZSH-}"'
} 2>&1)"
[[ "$plugin_output" == *"__ZSH_PLUGINS__|$plugin_prefix/share/zsh-completions|autosuggestions,syntax-highlighting|1"* ]] ||
  fail "Homebrew Zsh plugins did not load in completion/autosuggestion/highlighting order: $plugin_output"

excludes_file="$(HOME="$TEST_HOME" git config --file "$REPO_ROOT/git/.gitconfig" --path --get core.excludesfile)"
assert_eq "$TEST_HOME/.gitignore_global" "$excludes_file" "global Git excludes path is not portable"

if grep -R -n -E 'GREP_OPTIONS|/Users/' "$REPO_ROOT/sh" "$REPO_ROOT/git/.gitconfig" >/dev/null; then
  fail "active shell or Git configuration contains a retired machine-specific setting"
fi
if grep -q 'grok installer' "$REPO_ROOT/sh/.zshrc" "$REPO_ROOT/sh/.zprofile"; then
  fail "Grok installer block is present in shell startup"
fi
if ! grep -q 'path = ~/.config/git/local' "$REPO_ROOT/git/.gitconfig"; then
  fail "machine-local Git include is missing"
fi

print "PASS: shell startup is quiet, portable, guarded, and PATH-idempotent"
