<p align="center">
  <img src="https://github.com/channprj/dotfiles-macOS/raw/main/assets/img/terminal.png" alt="Terminal screenshot" width="600">
</p>

# Dotfiles

macOS용 개인 설정 저장소입니다. 기존 설정을 설치 영수증과 함께 백업한 뒤 저장소
파일을 심링크하며, 언인스톨할 때 설치 전 상태로 되돌립니다. 설정이 바로 호출하는
명령과 코딩 CLI만 없을 때 설치합니다. 나머지 Homebrew 패키지, GUI 앱, 브라우저
설정은 자동 설치하지 않습니다.

구현 계약과 안전 기준은 [PRD](docs/prd/2026-08-04-dotfiles-management-prd.md)에
정리되어 있습니다.

## 빠른 시작

부트스트랩은 GitHub에서 HTTPS로 다운로드한 뒤 실행합니다.

```sh
(
  bootstrap="$(mktemp)" || exit 1
  trap 'rm -f -- "$bootstrap"' EXIT
  curl -q --fail --silent --show-error --location \
    --proto '=https' --proto-redir '=https' --output "$bootstrap" \
    https://raw.githubusercontent.com/channprj/dotfiles-macOS/main/install.sh &&
    /bin/bash "$bootstrap"
)
```

미리 보려면 위의 `/bin/bash "$bootstrap"` 뒤에 `--dry-run`을 붙이세요.

저장소 밖에서 실행된 `install.sh`는 `~/dotfiles`가 없으면 clone하고, 이미 있으면
로컬 변경이 없는 `main`만 fast-forward합니다. 새로 받아 실행할 커밋은 checkout 전에
SSH 서명을 검증합니다. 검증을 통과하면 checkout의 `install.sh`를 같은 옵션으로
실행합니다. git이 없으면 Xcode Command Line Tools 설치 창을 띄우고 멈추니,
설치를 마친 뒤 다시 실행하세요. 위치와 원격은 `DOTFILES_TARGET`,
`DOTFILES_REPO_URL`로 바꿀 수 있습니다.

직접 clone해도 됩니다.

```sh
git clone https://github.com/channprj/dotfiles-macOS.git ~/dotfiles
cd ~/dotfiles

./install.sh --dry-run
./install.sh
```

설치기는 없는 명령만 설치합니다. 이미 있으면 다시 설치하지 않습니다.

| 명령 | 없을 때 |
| --- | --- |
| Zsh 플러그인 3종 | `brew install` |
| `delta`, `git-lfs` | `brew install git-delta`, `brew install git-lfs` |
| `fzf` | `brew install fzf` |
| `nvim`, `tree-sitter`, `rg`, `fd`, `git` | `brew install neovim`, `tree-sitter-cli`, `ripgrep`, `fd`, `git` |
| `claude`, `codex`, `grok`, `opencode`, `agy` | 각 프로젝트의 공식 설치 스크립트 |

Git 설정은 `pager = delta`와 Git LFS filter를 쓰므로 이 둘이 없으면 `git diff`와
LFS checkout이 바로 실패합니다. LazyVim이 쓰는 `nvim`, `tree-sitter`, `fzf`,
`rg`, `fd`가 없으면 같은 방식으로 설치합니다. `tree-sitter` 명령은
`tree-sitter-cli` 포뮬러입니다. `curl`과 C 컴파일러는 경고만 합니다. `curl`은
Homebrew에서 keg-only이고, C 컴파일러는 Xcode Command Line Tools에 있습니다.
`brew bundle`도 실행하지 않습니다.
선택된 Git이 보안 점검 기준인 `2.56.1`보다 낮으면 설치 중 경고를 표시합니다.

`install.sh`는 `~/.claude/settings.json`의 기존 모델과 훅 설정을 보존하면서 Claude의
자동 커밋 표기와 세션 링크를 끕니다. 에이전트 기여는 `Assisted-By`로 기록하며,
Git 2.54 이상에서는 커밋 훅이 `Co-authored-by`를 제거합니다.

수동 설치가 끝나면 새 zsh 프로세스에서 `~/.zshrc`를 한 번 읽습니다. `install.sh`를
실행한 셸의 환경은 바뀌지 않습니다. 예약 업데이트에서는 권한 요청을 기다리며
멈추지 않도록 이 단계를 건너뜁니다.

한 도구가 실패해도 나머지 설치와 심링크는 계속합니다. 끝난 뒤 실패한 도구 이름,
로그 경로, 로그 내용을 출력하고 종료 코드는 1입니다. dry-run은 설치 예정 목록만
보여 줍니다. 이렇게 설치된 명령은 dotfiles 백업 트랜잭션에 포함되지 않고
언인스톨할 때 제거되지 않습니다. Homebrew가 없으면 brew 항목만 실패로 기록합니다.
도구 설치가 끝난 뒤 현재 파일을 기준으로 링크 계획을 다시 세웁니다. Grok 설치
중에는 기존 `~/.grok/config.toml`을 임시 보관하고, 링크를 적용하기 전에 되돌립니다.
공식 CLI 설치 스크립트는 HTTPS로 끝까지 다운로드한 뒤 실행합니다. 예약 업데이트는
이 스크립트를 실행하지 않으므로 누락된 CLI는 수동 설치에서 채웁니다.

`--dry-run`은 각 대상의 절대 경로, 저장소 원본, 적용 방식, 현재 파일 종류,
백업 예정 경로를 출력하며 파일, 디렉터리, 백업을 만들지 않습니다. 실제 설치 전
항상 먼저 실행하는 것을 권장합니다. 터미널에서는 작업 종류와 주요 경로를 자동으로
컬러 하이라이트하며, `NO_COLOR=1 ./install.sh --dry-run`으로 색상을 끌 수 있습니다.

## GitHub 커밋 서명 키

`./install.sh`는 `~/.ssh/id_ed25519-github`가 없으면 1Password 개인 계정의
SSH 키를 공개 키 지문으로 찾아 OpenSSH 형식으로 가져옵니다. 1Password 데스크톱
앱의 CLI 연동과 `jq`가 필요하며 앱에서 접근 승인을 요청할 수 있습니다. 이때
`op`가 없거나 2.22 미만이면 Homebrew로 1Password CLI를 설치하거나 업데이트합니다.
키 이름이나 보관함 이름을 바꿔도 지문이 같으면 찾을 수 있습니다. 기존 파일은
보존하고, 공개 키만 없으면 로컬 개인 키에서 생성합니다.
기존 키 쌍의 권한이나 지문에 문제가 있으면 파일을 건드리지 않고 경고합니다.

다른 계정은 `OP_ACCOUNT`, 교체한 키의 지문은 `DOTFILES_GITHUB_SSH_FINGERPRINT`로
지정할 수 있습니다. vault 접근을 건너뛰려면 `DOTFILES_SKIP_GITHUB_SIGNING_KEY=1`을
사용하세요. dry-run과 예약 자동 업데이트도 vault에 접근하지 않습니다. 가져온
키는 `~/.ssh`에 보관되며 dotfiles 언인스톨 후에도 사용할 수 있습니다.

## 자동 업데이트

`./install.sh`는 LaunchAgent `com.chann.dotfiles.auto-update`를 함께 등록합니다.
매일 09:00, 21:00(로컬 시간)에 [utilities/auto-update.sh](utilities/auto-update.sh)가
`origin/main`을 fast-forward로만 받아 `./install.sh`를 다시 실행합니다. 그 시각에
잠자기 중이었다면 깨어난 뒤 한 번 실행합니다. 일정은 이 스크립트에 있으므로 다른
컴퓨터도 `git pull` 후 install을 한 번 돌리면 같은 일정을 받습니다.

- `sh/.zprofile`, `agents/codex/AGENTS.md`에 스테이징하지 않은 수정만 있고
  원격에서 해당 파일을 바꾸지 않았다면 로컬 수정을 유지한 채 업데이트합니다.
  다른 추적 파일의 변경, 스테이징한 변경, 같은 파일의 원격 변경이 있으면 건너뜁니다.
  자동 커밋이나 푸시는 하지 않습니다. `main`에서만 한 번에 하나씩 실행합니다.
- `~/.gitconfig-corp`는 기기별 파일입니다. 설치 기록에 남아 있으면 관리 목록에서만
  제외하고 현재 파일과 원본 백업은 보존합니다. 홈 밖으로 옮긴 폴더에서는 설치 기록과
  현재 저장소를 모두 가리키는 기존 링크만 유지합니다. 외부 경로에 새로 쓰지 않습니다.
- 업데이트할 커밋의 SSH 서명을 검증한 후 checkout을 갱신합니다. 기본 허용 서명자
  파일은 `~/.local/state/dotfiles/update-allowed-signers`에 처음 한 번 만듭니다.
  포크나 서명 키 교체에는 checkout 밖의 본인 소유 allowed-signers 파일을 사용하세요.
  `DOTFILES_UPDATE_SIGNERS_FILE`을 지정하면 그 경로를 우선합니다.
  `~/.local`이 심링크인 Mac에서 외장 디스크 권한 요청을 피하려면 허용 서명자 파일을
  `~/Library/Application Support/dotfiles/update-allowed-signers`에 권한 `600`으로
  복사하세요. 예약 업데이트는 이 파일이 있으면 기본 경로 대신 사용합니다.
  키를 교체할 때 두 파일을 함께 갱신하세요.
- 로그: `~/Library/Logs/dotfiles/auto-update.log`

```sh
utilities/auto-update.sh --run                                   # 지금 바로 업데이트
launchctl kickstart gui/$(id -u)/com.chann.dotfiles.auto-update  # launchd로 한 번 실행
utilities/auto-update.sh --uninstall                             # 끄기
DOTFILES_SKIP_AUTO_UPDATE=1 ./install.sh                         # 등록 없이 설치
```

`--uninstall`로 끈 뒤에도 다음 `./install.sh`가 다시 등록하므로, 계속 끄려면
`DOTFILES_SKIP_AUTO_UPDATE=1`로 설치하세요. `./uninstall.sh`도 이 LaunchAgent를
제거합니다.

### 원격 Mac의 연결 복구

[자동 업데이트 스크립트](utilities/auto-update.sh)의 `recovery_host`에 지정한 Mac만
로그인 세션에서 복구 작업을 실행합니다. 예약 업데이트에서는 서명 검증과
fast-forward를 마친 뒤 다른 링크를 처리하기 전에 등록합니다.

- 외부 전원을 쓰는 동안 `caffeinate -s`로 잠자기를 방지합니다. 이미 잠든 Mac을
  깨우거나 인터넷 연결이 끊긴 Mac에 업데이트를 전달할 수는 없습니다.
- 등록 직후와 5분마다 [Tailscale 상태](utilities/tailscale-recovery.sh)를 확인합니다.
  `Stopped`이면 기존 설정으로 `tailscale up`을 실행합니다. 앱이 실행 중이지 않고
  상태를 읽을 수 없으면 백그라운드 실행을 요청합니다. 로그인과 승인은 자동화하지 않습니다.
- 상태가 바뀌면 `~/Library/Logs/dotfiles/tailscale-recovery.log`에 기록합니다.
  수동으로 연결을 끊기 전에는 `touch ~/Library/Logs/dotfiles/disable-recovery` 후
  `utilities/auto-update.sh --ensure-recovery`로 복구 작업을 해제하세요.
  다시 켜려면 해당 파일을 지우고 같은 명령을 실행하세요.

## 설치 범위

인자 없는 기본 설치는 다음 설정을 관리합니다.

| 그룹 | 저장소 원본 | 홈 대상 |
| --- | --- | --- |
| Zsh | `.zshrc`, `.zshenv`, `.zprofile`, `.zshalias`, `.zshfunc`, `.zshexec`, `.zsh-welcome` | `~/`의 같은 이름 |
| Markdowner 실행 명령 | `bin/mdner` | `~/.local/bin/mdner` |
| Direnv | `sh/.direnvrc` | `~/.direnvrc` |
| Git | `.gitconfig`, `.gitignore_global`, `.tigrc` | `~/`의 같은 이름 |
| Vim | `editor/.vimrc`, `editor/.vim` | `~/.vimrc`, `~/.vim` |
| LazyVim | `editor/nvim` | `~/.config/nvim` |
| Herdr | `herdr/config.toml` | `~/.config/herdr/config.toml` |
| Rex | `rex/init.lua` | `~/.config/rex/init.lua` |
| Grok | `grok/config.toml`, `grok/statusline.sh` | `~/.grok/config.toml`, `~/.grok/statusline.sh` |

전체 매핑은 [lib/links.sh](lib/links.sh)에 있습니다.

Zsh는 `EDITOR`와 `VISUAL`을 `mdner --wait`로 설정합니다. 외부 편집기를 쓰려면
`/Applications/Markdowner.app`을 별도로 설치하세요. Git의 `core.editor`는 `nvim`입니다.

선택 설정은 모듈을 명시해야 설치합니다.

```sh
./install.sh --module terminal
./install.sh --module terminal --module gnupg
./install.sh --all
```

| 모듈 | 관리 대상 |
| --- | --- |
| `terminal` | Ghostty 설정, `dpoggi-timestamp` Oh My Zsh 테마 |
| `gnupg` | `~/.gnupg/gpg-agent.conf` |
| `brew` | `~/Brewfile` 심링크 |

`--module`은 반복할 수 있고 중복 지정은 한 번만 처리됩니다. 나중에 모듈을
추가하면 기존 활성 설치 영수증에 누적됩니다. `--all`은 세 모듈의 합집합이며
`brew bundle`을 실행하지 않습니다.

## 백업과 설치 영수증

기존 일반 파일, 디렉터리, 외부 심링크는 기본적으로
`~/.dotfiles-backup` 아래로 이동합니다. 이미 이 저장소의 올바른 원본을 가리키는
심링크는 원본이 없는 `adopted` 항목으로 인수합니다.

```text
~/.dotfiles-backup/
├── active -> installations/<installation-id>
└── installations/<installation-id>/
    ├── manifest.tsv
    ├── repository-path
    ├── parents.tsv
    ├── originals/
    └── runs/*.tsv
```

백업 디렉터리는 권한 `0700`, 영수증 파일은 `0600`으로 생성합니다. 저장소를
옮긴 뒤 새 위치에서 `install.sh`를 다시 실행하면 영수증이 소유한 링크만 새
절대 경로로 갱신합니다. 같은 위치에서 반복 실행하면 백업과 링크를 바꾸지
않습니다.

백업 위치를 바꾸려면 설치와 언인스톨에 같은 값을 사용하세요.

```sh
DOTFILES_BACKUP_DIR=/secure/path ./install.sh --dry-run
DOTFILES_BACKUP_DIR=/secure/path ./install.sh
DOTFILES_BACKUP_DIR=/secure/path ./uninstall.sh
```

상대 경로, 심링크인 백업 루트, 관리 대상 내부의 백업 루트는 거부됩니다.
상위 심링크를 따라간 실제 경로에서 겹치거나 관리 대상의 상위 디렉터리가 홈 밖에
있어도 설치와 복원을 중단합니다.

## 언인스톨과 복구

```sh
./uninstall.sh --dry-run
./uninstall.sh
```

언인스톨 dry-run도 제거할 심링크, 복원할 원본 종류, 활성 영수증과 실제 백업
원본 경로, 복구 후 결과를 항목별로 보여줍니다.

언인스톨은 활성 영수증의 기본·선택 모듈 전체를 한 트랜잭션으로 복구합니다.
모든 대상이 기록된 심링크인지 먼저 검사하며, 하나라도 일반 파일로 바뀌었거나
링크 대상이 달라졌으면 아무것도 변경하지 않고 중단합니다. `--force`는
의도적으로 지원하지 않습니다.

충돌이 발생하면 사용자 변경을 별도 경로로 옮긴 뒤 `manifest.tsv`의
`installed_link_target`을 가리키는 심링크를 복원하고 dry-run을 다시 실행하세요.
실패 영수증의 결과가 `recovery-required`이면 `runs/*.tsv`와 `originals/`를
삭제하지 말고 먼저 남은 상태를 확인해야 합니다. 성공한 언인스톨은 소비한 활성
설치만 제거하며 기존 `vim-*`, `latest` 등 무관한 백업은 보존합니다.

## LazyVim과 패키지 준비

[LazyVim Starter](https://github.com/LazyVim/starter)의 고정 스냅샷과
`lazy-lock.json`, 로컬 `ambiwidth=single` 옵션을 추적합니다. 설치기는 구성을
연결하고, 없는 런타임 명령을 Homebrew로 설치합니다. Neovim이나 플러그인은
실행하지 않습니다.

필요하면 패키지를 수동으로 준비합니다.

```sh
xcode-select --install
brew bundle --file sh/Brewfile
nvim
```

Neovim, Git, tree-sitter CLI, C 컴파일러, curl, fzf, ripgrep, fd가 주요 런타임
도구이며 lazygit은 선택 도구입니다. 자세한 현재 요구사항은
[LazyVim 설치 문서](https://www.lazyvim.org/installation)를 확인하세요.

## Herdr 설정과 세션 정리

기본 설치는 검토된 `herdr/config.toml`을 `~/.config/herdr/config.toml`로 연결합니다.
세션 상태, 로그, lock, backup과 Herdr가 생성·갱신하는 agent integration 파일은
machine-local runtime 자료이므로 추적하지 않습니다.

`hsa`는 현재 디렉터리 이름의 Herdr 세션에 연결합니다. 다음 명령은 같은 세션을
중지한 뒤 삭제합니다.

```sh
hsa delete
hsa delete --force  # 비대화형 실행 또는 확인 생략
hsa delete -f
```

기본 실행은 `y` 또는 `Y` 확인이 필요합니다. 실행 중 세션의 stop이 실패하면
delete를 호출하지 않으며, 이미 없는 세션은 성공으로 처리합니다.

## Grok 설정

기본 설치는 `grok/config.toml`과 `grok/statusline.sh`를 `~/.grok/`로 연결합니다.
상태줄 스크립트는 실행할 때 `~/.grok/auth.json`을 읽습니다. 그 파일과
`mcp_credentials.json`, 세션, 메모리, 로그, `trusted_folders.toml`은 이 저장소에
넣지 않습니다. MCP 헤더나 토큰을 `config.toml`에 적지 마세요.

## iTerm 세션 복원

`./install.sh`는 심링크와 함께 iTerm 탭 복원에 필요한 설정만 넣습니다.
iTerm 전체 설정 파일은 복사하지 않습니다. 심링크가 이미 맞아도 설치를 다시
실행하면 이 설정은 다시 맞춥니다. 언인스톨은 이 값을 되돌리지 않습니다.

- macOS `NSQuitAlwaysKeepsWindows`를 켭니다. 시스템 설정의 "응용 프로그램 종료 시 윈도우 닫기"가 꺼집니다. 이 값은 iTerm만이 아니라 모든 앱에 적용됩니다.
- iTerm은 시스템 윈도우 복원을 따르고, 세션 복원을 켜며, `Cmd-Q`가 실행 중인 작업을 종료하지 않습니다.

설정만 다시 맞추려면 다음을 실행합니다.

```sh
./utilities/iterm-session-restore.sh --dry-run
./utilities/iterm-session-restore.sh
```

iTerm이 켜져 있으면 종료할 때 예전 값을 덮어쓸 수 있습니다. 스크립트는 그때를
위해 종료 뒤에 한 번 더 씁니다. 그 첫 종료는 이미 켜져 있던 작업을 끝낼 수
있습니다. 다음 실행부터 탭이 돌아오고, 그 다음 `Cmd-Q`부터 작업이 유지됩니다.
재부팅하면 작업은 사라지고 탭과 작업 폴더만 돌아옵니다.

## 자동 설치하지 않는 자료

- `browser-extensions/`: Vimium, Safari CSS 등 브라우저에서 수동 가져오기
- `keyboard/`: 키보드 펌웨어와 macOS 키 매핑 자료
- `utilities/`: BetterTouchTool preset과 iTerm 키맵. 세션 복원 값만 설치기가 넣습니다.
- `agents/`: Codex/Claude 설정과 별도의 스킬 설치 자료
- `archive/`: 기본 설치에서 제외한 Vim 테마와 지원 종료 스크립트

`.reviews/`, `.diff-summaries/`, `.zshalias-company`, `.netrwhist` 같은 ignored
로컬 자료는 설치 정리나 언인스톨 대상이 아닙니다.

## 검증과 보안

```sh
brew install shellcheck gitleaks
./scripts/check.sh
```

검증 스크립트는 ShellCheck와 macOS 테스트를 실행합니다. Gitleaks는 추적 중인
파일, Git이 무시하지 않는 새 파일, Git 이력을 검사합니다. Git 2.54 이상에서는
clone마다 pre-push 훅을 등록해 push 전에 현재 체크아웃을 검사할 수 있습니다.
검사가 실패하면 push가 중단됩니다.

```sh
git config --local hook.dotfiles-check.command ./scripts/check.sh
git config --local hook.dotfiles-check.event pre-push
```

시크릿 사고 대응 절차는 [SECURITY.md](SECURITY.md)를 따릅니다.

## 참고

- [Oh My Zsh external themes](https://github.com/ohmyzsh/ohmyzsh/wiki/External-themes#dpoggi-newline-timestamp)
- [dpoggi timestamp discussion](https://github.com/ohmyzsh/ohmyzsh/issues/7688#issuecomment-476947050)
- [simnalamburt/.dotfiles](https://github.com/simnalamburt/.dotfiles)
- [malkoG/dotfiles](https://github.com/malkoG/dotfiles)
