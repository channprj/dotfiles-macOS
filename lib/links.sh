# shellcheck shell=bash
#
# Static source-of-truth for managed symlinks.
# Format: "<repo-relative-source>:<HOME-relative-destination>"

# shellcheck disable=SC2034
LINKS_DEFAULT=(
  "sh/.zshrc:.zshrc"
  "sh/.zshenv:.zshenv"
  "sh/.zprofile:.zprofile"
  "sh/.zshalias:.zshalias"
  "sh/.zshfunc:.zshfunc"
  "sh/.zshexec:.zshexec"
  "sh/.zsh-welcome:.zsh-welcome"
  "sh/.direnvrc:.direnvrc"
  "git/.gitconfig:.gitconfig"
  "git/.gitconfig-corp:.gitconfig-corp"
  "git/ssh-signing:.config/git/ssh-signing"
  "git/.gitignore_global:.gitignore_global"
  "git/.tigrc:.tigrc"
  "editor/.vimrc:.vimrc"
  "editor/.vim:.vim"
  "editor/nvim:.config/nvim"
  "editor/zed/keymap.json:.config/zed/keymap.json"
  "herdr/config.toml:.config/herdr/config.toml"
  "rex/init.lua:.config/rex/init.lua"
  "grok/config.toml:.grok/config.toml"
  "grok/statusline.sh:.grok/statusline.sh"
  "agents/codex/AGENTS.md:.agents/AGENTS.md"
  "agents/codex/AGENTS.md:.claude/AGENTS.md"
  "agents/claude/CLAUDE.md:.claude/CLAUDE.md"
  "agents/codex/AGENTS.md:.codex/AGENTS.md"
)

# shellcheck disable=SC2034
LINKS_TERMINAL=(
  "editor/ghostty:.config/ghostty/config"
  "sh/zsh/custom-zsh-theme/dpoggi-timestamp.zsh-theme:.oh-my-zsh/custom/themes/dpoggi-timestamp.zsh-theme"
)

# shellcheck disable=SC2034
LINKS_GNUPG=(
  "sh/gnupg/gpg-agent.conf:.gnupg/gpg-agent.conf"
)

# shellcheck disable=SC2034
LINKS_BREW=(
  "sh/Brewfile:Brewfile"
)
