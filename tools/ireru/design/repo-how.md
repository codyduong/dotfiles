# How the dotfiles repo and the winstate v1 engine work today

Read-only survey, 2026-11-20. Nothing was installed, run, or modified outside this file.

Path shorthand used for citations:
- `D` = `C:\Users\duong\dotfiles` (main worktree, HEAD 6f65917)
- `W` = `C:\Users\duong\dotfiles-winstate\windows\winstate` (git worktree on branch `winstate`; `git status` shows `?? windows/winstate/`, so v1 is wholly uncommitted)
- Line numbers refer to the files as they stand today.

---

## A. The dotfiles repo

### A1. The partition

Tracked files: 95 (`git ls-files`, excluding `.claude/worktrees/`).

| Dir | What is in it | Deployed by |
|---|---|---|
| `shared/home/` | exactly one file: `.claude/CLAUDE.md` (identical to `~/.claude/CLAUDE.md` right now) | all three bootstraps, first |
| `windows/` | PowerShell profile source (`profile.ps1`, `aliases/`, `components/`, `functions/`, `exports.ps1`, ...), `scripts/` (installers), `setup/` (remote entry points), `.files/` (config trees) | `windows/scripts/bootstrap.ps1` |
| `linux/` | `bootstrap.sh`, `install.sh`, `home/` (`.zshrc`, `.tmux.conf`, `.Xresources`, `.config/{i3,i3status,gtk-3.0}`) | `linux/bootstrap.sh` |
| `termux/` | `bootstrap.sh`, `setup/remote.sh`, `README.md`, `home/` (`.zshrc`, `.tmux.conf`, `.termux/termux.properties`) | `termux/bootstrap.sh` |
| `other/` | `surfingkeys.js` only; no script touches it | nothing |

There is no macOS directory, no `darwin`/`brew` reference anywhere in the repo (a repo-wide grep for `darwin|macos|brew|osx|apple` hits only `linux/home/.config/i3/config`). `README.md:2` says "linux/windows"; the Linux section says "For Ubuntu distros... TODO other distros" (`README.md:5`). macOS is a greenfield target.

Also in the repo: `.gitmodules` (one submodule: `windows/.files/%LOCALAPPDATA%/nvim` -> `codyduong/nvim`), `.github/workflows/windows-lint.yml` (PSScriptAnalyzer on `windows/**/*.ps1`, the only CI), `.audit/package-registry.tsv` (untracked decision log from the winstate effort).

### A2. How each platform deploys files

All three deploy by file copy, never symlink. The merge rule is the same everywhere: copy `shared/home/` over `$HOME` first, then the platform tree on top, so the platform wins on conflict.

**Windows** (`D/windows/scripts/bootstrap.ps1`)
- Entry points: `windows/setup/git.ps1` (clone/pull `~/dotfiles`, run bootstrap; `git.ps1:1-10`) and `windows/setup/remote.ps1` (download the GitHub zip to `%TEMP%`, extract, run bootstrap with `$true $sourceFile`; `remote.ps1:66-83`).
- Optionally runs `install.ps1` first (`bootstrap.ps1:43-51`, prompt or `-update`/`-skip`).
- PowerShell profile deploy: deletes then recreates `aliases/ components/ setup/ scripts/ functions/` beside `$PROFILE` (`:59-77`), then copies `windows/*.ps1` (except `bootstrap.ps1`), `aliases/**`, `components/**`, `setup/remote.ps1`, `scripts/utils.ps1`, `functions/**` (`:79-84`).
- Rewrites the deployed `aliases/bootstrap.ps1` to embed the repo path (`:88-99`), and precomputes `oh-my-posh init` and `zoxide init powershell` output into the profile dir (`:105-117`) as a startup-speed trick.
- Shared files: `Copy-Item "$sharedHome\*" -Recurse -Destination $HOME -Force` (`:122-125`).
- `.files/` mapping, where the directory name is a literal env-var placeholder: `.files/%USERPROFILE%/*` -> `$HOME` excluding `*.md` (`:132`), `%LOCALAPPDATA%` -> `$Env:LOCALAPPDATA` (`:164`), `%APPDATA%` -> `$Env:APPDATA` (`:165`). `windows/.files/%SystemRoot%/System32/Tasks/{ButteryTaskbar,Komorebi}` exists in the tree but no script references `SystemRoot`, so it is never deployed (grep of `windows/scripts`, `windows/setup` is empty).
- Post-copy patch: after copying, `bootstrap.ps1:135-159` rewrites `~/.config/komorebi/komorebi.json` to add `app_specific_configuration_path` (picks `.json` vs `.yaml` by komorebic version).
- WSL bridge: with `-linux`, rsyncs `linux/home/` into the WSL home (`:170-176`).
- Self-update: `components/update.ps1` compares the `# version x.y.z` header of `profile.ps1` (`profile.ps1:1`) with the remote and reruns `bootstrap.ps1 -update`.
- Ends by relaunching `pwsh` (`:183-185`).

**Linux** (`D/linux/bootstrap.sh`)
- `install.sh` is the curl-pipe entry: installs git with apt, clones `~/dotfiles`, runs `linux/bootstrap.sh` (`install.sh:1-9`; the `&&`/`||` lines start with a newline, so it is not valid as written).
- Deploy is the last two steps: `sudo cp ~/dotfiles/shared/home/. -r ~/` then `sudo cp ~/dotfiles/linux/home/. -r ~/` (`bootstrap.sh:279-284`). `sudo cp` into `~` creates root-owned files unless cp preserves the invoking owner (it does not).
- `_otherfiles` is a stub (`:286-289`). `is_wsl` gates GUI pieces (`:6-23`).

**Termux** (`D/termux/bootstrap.sh`)
- `setup/remote.sh` installs git if missing, clones/pulls, runs `bootstrap.sh` (`setup/remote.sh:15-32`).
- Deploy: `cp -rv shared/home/. ~/` then `cp -rv termux/home/. ~/` ("platform-specific overrides shared", `bootstrap.sh:186-194`), then `.termux/` again plus `termux-reload-settings` (`:197-202`, redundant with the line above).
- nvim config is a separate `git clone codyduong/nvim ~/.config/nvim` (`:210-220`), not a copy from the repo.

### A3. What each platform installs, and by what means

**Windows: `windows/scripts/install.ps1` (360 lines) + `utils.ps1` (596 lines)**

Mechanisms (all hand-rolled in `utils.ps1`): `Install-Winget` = `winget list`-text parsing then `winget install -e --id` (`utils.ps1:49-257`, parses CLI table output); `Install-PowerShell` = `Install-Module` (`:320-405`); `Install-GitHubRelease` = GitHub API + installer download (`:407-560`); `Invoke-ElevatedScript` = `Start-Process -Verb RunAs` (`:566-596`). Counts in `install.ps1` (grep, uncommented calls): 42 `Install-Winget`, 9 top-level `Install-PowerShell` (plus 3 inside the Terminal-Icons fork block), 4 line-start `Install-GitHubRelease` (plus one inside `$(...)` for EverythingPowerToys).

- winget (`install.ps1:31-330`): Microsoft.Powershell, junegunn.fzf, gerardog.gsudo, ajeetdsouza.zoxide, sharkdp.bat, dandavison.delta, sxyazi.yazi, BurntSushi.ripgrep.MSVC, sharkdp.fd, jqlang.jq, 7zip, Gyan.FFmpeg, ImageMagick, JanDeDobbeleer.OhMyPosh, LGUG2Z.komorebi, wez.wezterm, VS Code, vim, Neovim, PowerToys, Git.Git, GnuWin32.Grep, Docker Desktop, jftuga.less, Sysinternals ProcessExplorer, pulumi, OpenJS.NodeJS.LTS, NVMforWindows, Python 3.13, Rustup, GoLang.Go, DotNet SDK 8, Discord, Steam, Chrome, Chrome Canary, Firefox ESR, Firefox DevEdition, Zoom, Teams, Slack, OBS, ExplorerPatcher (only if build >= 22621, `:328-331`).
- PSGallery (`:34-41,57`): alias-tips, git-aliases-plus, CompletionPredictor, Posh-Git, PSFzf (pinned 2.5.22), PSProfiler, PSReadLine, PSWindowsUpdate, Terminal-Icons, plus a git-cloned Terminal-Icons fork built with psake (`:58-150`).
- GitHub releases (`:31,165,199,282`): winget msixbundle, AutoHotkey, git-credential-manager, msys2; plus the EverythingPowerToys zip (`:187-194`).
- Language-manager and misc steps: `npm install -g npm@latest`, `yarn` (`:217-218`); `pip --upgrade`, poetry via `install.python-poetry.org | py -` (`:223-225`); msys2 `pacman` toolchain via `mingw.sh` (`:284-289`, `mingw.sh:1-3`); Meslo font via `oh-my-posh font install` elevated (`:153-157`); Claude Code via `irm https://claude.ai/install.ps1 | iex` (`:299-304`); `wsl --install` (`:339-346`).
- Not installed by any script in the repo: **mise**. The only mise artefact is `windows/components/mise.ps1:1` (`mise activate pwsh`). The ~50 mise tools on this machine (`W/data/migrate/inventory/mise-ls.txt`) were installed by hand.

**Windows: `uninstall-bloat.ps1` (178 lines)**
- 37 active `Get-AppxPackage -AllUsers | Remove-AppxPackage` + provisioned-package removals; 7 more are commented out (counts by grep). No script references it (repo-wide grep): it is orphaned and run by hand. winstate v1 replaces it with the `appx` provider and group `debloat` (`W/DESIGN.md:71`).

**Linux: `linux/bootstrap.sh` (313 lines) + `install.sh` (9)**
- apt (`sudo apt install`): curl, git, i3, i3lock-fancy (non-WSL), zsh, python3-dev/pip/setuptools/build-essential, nodejs, npm, wget, gpg, ripgrep, pavucontrol, brightnessctl (non-WSL), unzip, neovim (`_nvim`, defined `:270-277` but not in the call list `:291-313`).
- Vendor installers (curl | sh): oh-my-zsh (`:74`), pyenv (`:94`), poetry (`:103`, an obsolete installer URL), deno (`:148`), rustup (`:192`), bun (`:256`, kernel >= 5.1 check), gcloud (`:266`), `n` + `yarn` via npm (`:129,139`), VS Code via Microsoft apt repo (non-WSL, `:177-183`), `thefuck` via pip (`:84`).
- Git-cloned GTK themes into `/usr/share/themes` (`:227-237`).
- Debian/Ubuntu only: every package line is `sudo apt`. Known defects visible in the file: `echo "\033[..."` without `-e` (prints the escape literally), `which ripgrep` checks a binary that is named `rg` (`:197`), `_poetry` tests `which node` (`:99`), `.zshrc` sources `/usr/share/zsh-antigen/antigen.zsh` (`linux/home/.zshrc:20`) which the bootstrap never installs, and `tmux` is configured (`linux/home/.tmux.conf`) but never installed.

**Termux: `termux/bootstrap.sh` (246 lines)**
- `pkg install -y` via an `install_pkg` helper that checks `dpkg -s` first (`:20-29`): git, gh, curl, wget, openssh, tmux, zsh, neovim, python, make, clang, binutils (`:64-76`); ripgrep, fd, fzf, bat, jq, tree, less, diffutils, patch, tar, gzip, unzip (`:83-95`); git-delta, zoxide (`:98-101`); golang (`:123-129`); nodejs-lts (`:135-141`); python-pip (+ `pip install pygments`, `:160-161`).
- Installers: rustup (`:111-117`), MesloLGS Nerd Font download to `~/.termux/font.ttf` (`:48-57`), oh-my-zsh unattended (`:171`), antigen.zsh download (`:179`), `npm install -g @anthropic-ai/claude-code` (`:151`), nvim config clone, `chsh -s zsh` (`:226-232`).
- `termux/README.md:271` says Node comes from nvm; the script installs `nodejs-lts` (`bootstrap.sh:139`). Docs are stale.

### A4. Overlap: what is shared versus platform-only

Rows are tools that appear on two or more platforms. "winstate" = also in the v1 catalog (see B5).

| Tool / config | Windows | Linux | Termux | Note |
|---|---|---|---|---|
| git | winget Git.Git | apt | pkg | |
| ripgrep, fd, fzf, bat, jq, zoxide, delta | winget (7) | ripgrep only (apt) | pkg (all 7; delta = `git-delta`) | winstate already moves 7 of these to mise on Windows |
| less | winget jftuga.less | - | pkg | |
| neovim | winget (+ vim) | apt, defined but not called | pkg | config: Windows submodule, Termux git clone, Linux none |
| Rust | winget Rustup | rustup.rs | rustup.rs | |
| Go | winget GoLang.Go | - | pkg golang | |
| Node | winget LTS + NVM | apt nodejs + npm + `n` + yarn | pkg nodejs-lts | three different strategies |
| Python | winget 3.13 + poetry | apt + pyenv + poetry + thefuck | pkg python + pip | |
| Claude Code | irm installer | - | npm -g | |
| zsh + oh-my-zsh + antigen | - | apt + installer (antigen path assumed) | pkg + installer + antigen.zsh | `.zshrc` exists per platform, 151 vs 93 lines, structurally different themes |
| tmux | - (wezterm instead) | `.tmux.conf` shipped (32 lines), tmux not installed | pkg + `.tmux.conf` (151 lines) | same filename, diverged content |
| gh | not in install.ps1 (winstate has it via mise) | - | pkg | |
| gpg | - (winget GnuPG only in winstate catalog) | apt | - | |
| Shared config | `.gitconfig` (windows only, 40 lines, uses `delta` as pager) | - | - | git config is **not** in `shared/` |
| Shared config | `.claude/settings.json` (windows only; enables the pstack plugin) | - | - | only `CLAUDE.md` is in `shared/` |

Platform-only:
- Windows: wezterm, komorebi, whkd/hitokage configs, AutoHotkey, PowerToys (+2 config trees), oh-my-posh, Terminal-Icons, all PSGallery modules, 7zip, FFmpeg, ImageMagick, yazi, ProcessExplorer, pulumi, Docker Desktop, .NET SDK, msys2/mingw, gsudo, desktop apps (Discord, Steam, browsers, Zoom, Teams, Slack, OBS), ExplorerPatcher, WSL, the debloat list.
- Linux: i3 + i3status + i3lock-fancy + gtk themes + Xresources, pavucontrol, brightnessctl, VS Code apt repo, deno, bun, gcloud, pyenv.
- Termux: openssh, termux.properties, Nerd Font download, `termux-setup-storage`, clang/make/binutils, tar/gzip/diffutils/patch/unzip (base utilities).

The practical "unified core" the repo already implies is: git, ripgrep, fd, fzf, bat, jq, zoxide, delta, less, neovim (+ config), rust, go, node, python, claude-code, gh, plus zsh/tmux where a Unix shell is the daily shell. Windows reaches the same CLI set by a different mechanism per tool.

### A5. mise: what exists and where it is tracked

- Global config `C:\Users\duong\.config\mise\config.toml` is 31 bytes: a `[settings]` table with one key (`experimental`). It contains **no `[env]` table** and no secrets. Beside it sits `age.txt` (189 bytes, an age keypair file whose last line is a secret key; not opened further). Neither file is tracked by `D` (`git ls-files` has nothing under `mise`).
- The `[env]` with credential-style keys that the brief mentions is in a different file: `C:\Users\duong\mise.local.toml.PlumbingFixed.bak` (1422 bytes), a backup of a per-project `mise.local.toml` whose header calls it git-ignored and "secrets & overrides for publishing". So the correction for the design: global mise config is clean; per-project `mise.local.toml` holds secrets. Values were not printed.
- mise binary: 2026.4.0 at `...\WinGet\Links\mise`. `~/.config/mise/` has no `conf.d/`; v1's mise provider would create `conf.d/winstate.toml` (`W/engine/providers/mise/provider.ps1:73-76`).
- Installed-tools inventory (50 lines) lives only in the winstate worktree: `W/data/migrate/inventory/mise-ls.txt`; v1 turned it into 55 `[mise]` catalog entries.
- Already OS-agnostic in the repo: `shared/home/.claude/CLAUDE.md` (copied verbatim everywhere); the tool-neutral commit/PR rules inside it. Everything else is per-OS.

---

## B. winstate v1 (`W`)

### B1. What exists and how a run flows

v1 is a PowerShell 7.4 program (`#requires -Version 7.4` at the top of every engine file) plus data. Layout is `W/DESIGN.md:30-48`: `engine/` (forkable), `data/` (this user's catalog, presets, locks, scripts). Machine-local state (untracked) lives in `%LOCALAPPDATA%\winstate\{selection.toml, ledger.jsonl, revs\}` (`Run.ps1:11`, `DESIGN.md:46`).

Flow of `ws apply` (`Run.ps1:173-179` -> `:103-112`):
1. `ws.ps1:29-37` loads the module, refreshes the process env (`Update-ProcessEnv`), builds a context.
2. `Import-RunContext` (`Run.ps1:15-38`) loads and validates every boundary before probing: provider registry from `engine/providers/*/provider.json` + `winstate.toml [providers]` (`Providers.ps1:53-68`), catalog TOML (`Catalog.ps1:37-45`), the machine `selection.toml` (`Selection.ps1:119-125`), one lock per provider (`Run.ps1:22`), the ledger.
3. `Resolve-Selection` computes the selected set: groups from presets, plus `add`, minus `skip`, then `requires` closure (`Selection.ps1:17-72`).
4. `New-PlanInputs` runs one `probe` call per provider (`Run.ps1:53-66`) as child processes (`Providers.ps1:128-170`).
5. `New-Plan` (pure) turns catalog + selection + locks + probe results into steps and waves (`Plan.ps1:140-213`).
6. Prompt `Apply? [y/N]` unless `-Yes` (`Run.ps1:108`).
7. `Invoke-Waves` runs wave by wave (`Executor.ps1:84-163`): unelevated steps, then one elevated batch, then lock writes, then PATH rebuild (`Update-ProcessEnv -Deltas`) before the next wave.
8. `Complete-Run` freezes a rev and prints the summary (`Run.ps1:86-101`).

CLI surface (`ws.ps1:14`, `DESIGN.md:76`): `init`, `select add|skip|unskip`, `offer [-List]`, `plan`, `apply [-Yes] [-NoCatchUp]`, `upgrade <id..>|-All`, `status` (exit 2 when actionable), `history`, `diff <rev> <rev|live>`.

### B2. Line counts

| Module | Lines | Role |
|---|---:|---|
| `engine/winstate.psm1` | 196 | domain classes (`CatalogEntry`, `Selection`, `Step`, `Plan`, ...) + dot-source list (`:196`) |
| `engine/Run.ps1` | 268 | verbs + context loading |
| `engine/Plan.ps1` | 239 | pure decision core |
| `engine/Providers.ps1` | 220 | wire protocol host side |
| `engine/Catalog.ps1` | 172 | catalog/presets/winstate.toml parse + validate |
| `engine/Executor.ps1` | 163 | wave executor |
| `engine/Selection.ps1` | 133 | selection resolve + mutate |
| `engine/Ledger.ps1` | 124 | ledger, ownership fold, revs |
| `engine/Lock.ps1` | 86 | lock files, digest, freshness |
| `engine/Env.ps1` | 58 | PATH / env refresh |
| `engine/Elevation.ps1` | 53 | UAC batch |
| `engine/Json.ps1` | 47 | canonical JSON, sha256, atomic write |
| `engine/ws.ps1` + `stage0.ps1` | 37 + 63 | CLI entry + fresh-machine bootstrap |
| **Engine core total** | **1,859** | |
| `providers/ProviderHost.ps1` | 56 | provider-side stdio harness |
| providers: mise / winget / psgallery / script / appx | 274 / 219 / 189 / 123 / 77 | **938 with host** |
| `engine/contract/` | 616 schema lines + 119 example lines | `protocol-v1.schema.json` 413, `provider-manifest.schema.json` 203 |
| Pester tests (engine + providers) | 2,086 | 168 passing per `.audit/package-registry.tsv` |
| `DESIGN.md` | 126 | |

### B3. Data files (`W/data/`)

- `winstate.toml` (19 lines): `[ignore] winget = [globs]` hiding runtime packages, and an empty `[providers]` for third-party providers.
- `presets.toml` (29 lines): 5 presets. `base` = core, shell, cli; `dev` extends base + dev, cloud, editors, containers; `server` extends dev + windows-features; `workstation` extends dev + desktop, browsers, comms, windows-features; `personal` extends workstation + gaming, creative, hardware. `3d-printing` and `debloat` are opt-in add-ons (comments at `presets.toml:26-29`).
- `catalog/*.toml`: 16 files, one group each (3d-printing, browsers, cli, cloud, comms, containers, core, creative, debloat, desktop, dev, editors, gaming, hardware, shell, windows-features), 446 lines, **214 entries**: winget 101 (12 declared `state = "absent"` because mise replaces them), mise 55, appx 37, psgallery 15, script 6. Entry shape: `"<native id>" = { group, policy?, state?, requires?, elevate?, note?, <provider keys> }` (`Catalog.ps1:8`, header in `core.toml:1-7`).
- `lock/` is empty (`.gitkeep` only); nothing has been applied.
- `scripts/` (6 dirs, 106 lines): `run.ps1` + mandatory `test.ps1` each: meslo-font, mise-shims-path, msys2, terminal-icons-fork, uv-python-default, wsl.
- `migrate/` (1,749 lines): one-shot generator + inventory snapshots; flagged for deletion after the user reviews groups (`catalog/*.toml` header: "Once the catalog is maintained by hand, delete data/migrate").
- The 55 mise entries are the cross-OS candidate set: actionlint, age, bat, buf, bun, cargo-binstall, cargo:* (8), d2, delta, docker-cli, fd, fzf, gh, github:* (2), gitleaks, go (+gopls), gofumpt, golangci-lint, grpcurl, helm, java, jq, k3d, k6, kubectl, node, npm:/pipx: items, oxipng, protoc, pulumi, ripgrep, sqlc, stylua, tbls, tilt, typst(+typstyle), uv, yarn, yazi, zig, zoxide, aqua:*.

### B4. Concept-by-concept classification

"Reusable" means the idea and algorithm carry to POSIX unchanged; the implementation is still PowerShell and would be a rewrite or a `pwsh` dependency. "Bound" means the concept itself assumes Windows.

| Concept | Where | Verdict | Why |
|---|---|---|---|
| Catalog model (entry id `provider:native`, groups, per-entry `policy/state/requires/elevate`, schema-checked provider keys) | `Catalog.ps1:67-172`, `psm1:14-43` | **Reusable** | Pure data + validation over parsed TOML (`Catalog.ps1:3-4` says TOML enters only via `Read-TomlFile`). Gap: no per-OS applicability key. `CommonKeys` (`Catalog.ps1:8`) has no `os`/`platform`; a Linux/Termux/macOS catalog needs either that key or per-OS catalog dirs. Nothing in the current model lets one entry say "winget on windows, apt on debian". |
| Presets + extends + cycle check | `Catalog.ps1:146-164`, `presets.toml` | **Reusable** | Pure. Presets are named group lists, so "same dev preset on every OS" works if groups are OS-tagged. |
| Selection (add / skip / seen / pending, skip beats add beats preset) | `Selection.ps1:17-72, 87-131`, `DESIGN.md:55` | **Reusable** | Pure set algebra; `selection.toml` is OS-neutral text. Only `Machine = $env:COMPUTERNAME` (`Run.ps1:114-116`) and the state path (`Run.ps1:11`) are Windows. `offer` is interactive (`Read-Host`). `DESIGN.md:94` leaves "track named machine selections in repo" open. |
| Per-provider locks (one JSON file per provider, union of machines, `request_digest` staleness, `pinned/accepted/floating`) | `Lock.ps1`, `DESIGN.md:56` | **Reusable as a data format; the idea is separable** | Canonical JSON (`Json.ps1:27`), no Windows assumption. But `accepted` locks are version strings with no artifact hash (`protocol-v1.schema.json` Resolution description; winget gives none). For the mise-owned tools mise's own `mise.lock` already does a stronger job; `DESIGN.md:18` already stops the engine writing `mise.lock`. |
| Provider protocol (JSON over stdio: `probe`, `resolve`, `apply`, `list`; one batch per call; per-entry results; `env` delta; `diagnostics`) | `Providers.ps1:128-220`, `contract/*.json`, `ProviderHost.ps1` | **Reusable, the most portable piece** | Schemas are JSON Schema and language-neutral (`protocol-v1.schema.json:1-40`); manifest has `host: pwsh | powershell | exe` (`Providers.ps1:140-144`), and `exe` already means "any executable", so a bash or Go provider is allowed by the contract. Only the host-spawn code names `powershell.exe` (`:142`) and `[Environment]::ProcessPath`. Cost to cite honestly: a process start is ~220 ms on pwsh (schema description, measured 2026-11-19). |
| Dependency waves (`requires` graph -> wave k; blocked dependants; stable sort) | `Plan.ps1:140-213` | **Reusable** | Pure graph code with no OS input. The `requires` edge is the only dependency model; it also encodes the "winget package absent only after the mise replacement exists" ordering that `W/DESIGN.md:106` needs. |
| PATH refresh between waves + provider `env` deltas | `Env.ps1:14-50`, `Executor.ps1:51-53, 160` | **Windows-bound** | Rebuilds PATH from the Machine + User registry hives (`Env.ps1:38-45`). Cause: winget never refreshes the running shell. On POSIX a child inherits the parent env and installers drop into known dirs, so the problem mostly disappears; the `env` delta mechanism (`Env.ps1:50-58`) is the only part that translates (a provider says "prepend this dir"). `stage0.ps1` shares `Merge-PathVariable` only because 5.1 needs it. |
| Elevation (batched UAC prompt; entry `elevate = never|auto|always`) | `Elevation.ps1`, `Plan.ps1:12-15`, `Executor.ps1:136-140` | **Windows-bound** | `Start-Process -Verb RunAs -Wait` with request/response files (`:32`). The `elevate` key and "needs-elevation -> retry elevated" protocol outcome are reusable as concept (`sudo` batch on Linux/macOS); the mechanism is not. Termux has no elevation at all, so entries would need to be declared `never` there. |
| Ledger + revs (append-only `ledger.jsonl`, begin/result events, ownership fold, frozen `rN.json`, `history`, `diff`) | `Ledger.ps1` | **Reusable** | Files and folds only. Only the dir (`Get-StateDir`) and `git -C` call are environment-specific. v1 itself calls it a record, never the source of truth (`Ledger.ps1:2-5`). |
| Plan / apply / status CLI semantics (plan is pure, apply prints plan then asks, status exits 2 when actionable) | `Run.ps1:103-247`, `ws.ps1` | **Reusable semantics, PowerShell implementation** | Uses `Write-Host`/`Read-Host` and PowerShell's dynamic-parameter binder to build the CLI (`ws.ps1:19-27`). A POSIX shell cannot call this without `pwsh`. |
| Fresh-machine bootstrap (`stage0.ps1`) | `stage0.ps1` | **Windows-bound** | Windows PowerShell 5.1 + winget, installs pwsh and git, PSToml, Microsoft.WinGet.Client (`:30-48`). Every OS needs its own stage 0 (sh for Linux/macOS/Termux). |
| winget / appx / psgallery providers | `providers/winget`, `appx`, `psgallery` | **Windows-bound** | winget uses `Microsoft.WinGet.Client`; appx uses `Get-AppxPackage -AllUsers`; psgallery uses PSResourceGet (works anywhere pwsh runs, but only matters if pwsh is a dev shell). |
| script provider | `providers/script` + `data/scripts/*/run.ps1` | **Mechanism reusable, scripts bound** | The idea (idempotent `run` + side-effect-free `test`, locked by content hash) is OS-neutral; the six scripts are PowerShell and Windows-specific (registry PATH, WSL, msys2, Meslo). |
| mise provider | `providers/mise/provider.ps1` (274 lines) | **Concept reusable, code PowerShell** | Calls `mise ls --json`, `mise install tool@v`, `mise uninstall`, and rewrites `~/.config/mise/conf.d/winstate.toml` (`provider.ps1:97-108`, `:264-270`). The mise CLI is identical on every OS; the PowerShell shell around it is not. Hard-codes `requires winget:jdx.mise` (`provider.json`). |
| TOML via PSToml | `Catalog.ps1:10-18` | **Bound to PowerShell** | `ConvertFrom-Toml` from the PSToml module (not preinstalled; `DESIGN.md:84`). |

Summary of the cut line: roughly the pure core (Catalog, Selection, Plan, Lock, Ledger, Json, plus schemas) is algorithmically OS-agnostic, about 1,000 engine lines plus 616 schema lines. The Windows-bound residue is Env, Elevation, stage0, Run's state-dir/hostname bits, and four of five providers. The engine language itself (pwsh 7.4) is the dependency that would have to change or be made a prerequisite on every OS.

### B5. Which v1 pieces mise bootstrap would plausibly make redundant (hypothesis only)

This section rests on the docs snapshot at `C:\Users\duong\AppData\Local\Temp\claude\C--Users-duong-dotfiles\b0157be3-5f5b-4b37-91ea-fe96af544644\scratchpad\prev\architect\mise-bootstrap-docs\bootstrap.md` (2026-11-19) and the earlier audit note (`.audit/package-registry.tsv`, row at 2026-11-20T04:35:23Z: "no winget lock, no winget prune/absent"). It is not verified against the real binary; another agent is checking capabilities.

Plausibly redundant if the snapshot is accurate:
1. The whole mise provider (274 lines) and its conf.d fragment writing. `[tools]` + `mise install` + `mise.lock` is exactly what the provider drives indirectly, and `DESIGN.md:18` already made mise own its lock. The 55 mise entries become a plain `[tools]` table.
2. The winget provider's install path, and `install.ps1` + `utils.ps1`'s hand-parsed `Install-Winget` (about 250 lines of table-scraping), if `[bootstrap.packages]` handles `winget:` entries (the snapshot lists apt, dnf, pacman, Homebrew, WinGet: `bootstrap.md` "What you can declare" table). The same table would cover Linux apt and macOS brew, replacing `linux/bootstrap.sh`'s package half. Termux `pkg` support is not shown in the matched lines; unverified.
3. File deployment: `[dotfiles]` and `dotfile_groups` (`dotfile_groups.md`, "one per machine role") would replace the three copy loops (`bootstrap.ps1:119-165`, `linux/bootstrap.sh:279-284`, `termux/bootstrap.sh:186-202`) and the shared-then-platform merge rule.
4. Shell activation: `[bootstrap.mise_shell_activate]` replaces `windows/components/mise.ps1` and the `mise-shims-path` script (`data/scripts/mise-shims-path/run.ps1`).
5. Ordering at the part level (packages before tools before task, a fixed 21-step run order in `bootstrap.md`) replaces the need for waves for those parts; `mise bootstrap --dry-run` and `status` overlap `ws plan` and `ws status`.
6. `stage0.ps1` partially: `mise bootstrap --from <repo>` / `--adopt` (`bootstrap.md` "Start from a repository") is a repo-driven bootstrap; the prerequisite of mise itself remains.

Plausibly still needed (not covered by the snapshot's list):
- Presets, groups, and a per-machine add/skip/seen/pending selection with "offer" prompts; mise's equivalent is `dotfile_groups` per role plus config files, with no "new entry appeared, ask me" concept.
- Absent-state declarations and the first-apply ordering guard (winget Node removed only after mise Node exists), the bloat-removal `appx` provider, PSGallery, and the script provider with test.ps1.
- The ledger/revs/ownership record and `ws diff`.
- Elevation batching (one UAC prompt per wave) and the third-party provider protocol, if the fork/community-provider goal in `DESIGN.md:9` still stands.
- Catch-up and lock semantics for winget (`accepted` versions); the snapshot says mise has no winget lock.

### B6. Findings worth carrying into the v2 decision

- v1's dependency on PowerShell 7 runs through every layer, not just providers: classes (`psm1:14-168`), TOML parser (PSToml), the CLI binder, the host spawner. Making the engine "OS-agnostic" therefore means either requiring `pwsh` on Linux/macOS/Termux or re-implementing the 1,000-line pure core in another language and keeping the JSON schemas as the contract.
- The only cross-OS structure v1 already proves is the JSON contract plus catalog/selection/lock data formats. These can survive a language change unchanged.
- The existing repo has zero shared package list across OSes: each bootstrap hard-codes its own, with drift (tmux not installed on Linux, antigen path wrong, neovim defined but never called, three Node strategies). The mise `[tools]` table is the only artefact that is already OS-neutral.
- v1 has no per-OS key anywhere (`Catalog.ps1:8`); `provider:native` ids are inherently per-OS for system packages.
- Global mise config has no secrets; the secrets are in per-project `mise.local.toml` (git-ignored). A tracked global `config.toml` is therefore safe to put under dotfiles control.
- Termux and mise: whether mise tools install on Android/bionic is unverified here and is the main macOS/Termux risk for the "same mise tools everywhere" premise.
