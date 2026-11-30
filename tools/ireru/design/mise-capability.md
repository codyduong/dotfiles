# What mise (and `mise bootstrap`) already covers, per OS

Research date 2026-11-20. Read-only. Answers: how much of the user's requirements mise already meets on each target OS, and what is left for a thin tool of our own.

## Sources and version facts

- **Docs.** Read from the `docs/` source of jdx/mise at commit `eccbfe3` (2026-11-20 19:41 -0600). That source builds mise.jdx.dev. The six pages in the 2026-11-19 snapshot (`prev\architect\mise-bootstrap-docs\`) are byte-identical to it. Doc citations are `[D:path]`, relative to `docs/`.
- **Source.** Same commit, sparse-cloned into `scratchpad\v2\mise-src\repo`. Citations are `[S:path:line]`.
- **Changelog** `[CL vX]`, issues `[I#n]`, PRs `[PR#n]`, discussions `[Disc#n]`: all from jdx/mise via `gh`, checked 2026-11-20.
- **Termux package:** `termux/termux-packages` `packages/mise/build.sh`, which builds `TERMUX_PKG_VERSION="2026.11.11"` with `TERMUX_PKG_AUTO_UPDATE=true`.

| Fact | Value | Source |
|---|---|---|
| Latest mise | v2026.11.11 (2026-11-20) | `gh release list` |
| Local mise | 2026.4.0 (winget). **It has no `bootstrap` command**: `mise bootstrap --help` is parsed as a task name and fails with "no tasks defined" | measured |
| `[system.packages]` (the precursor) introduced | 2026.6.4 | [CL 2026.6.4] [PR#10326] |
| `mise bootstrap` introduced | 2026.6.6 (2026-06-13), marked experimental | [CL 2026.6.6] [PR#10365]: "both experimental" |
| `mise bootstrap` stabilized | 2026.7.4 (2026-07-09). Experimental guards removed from bootstrap, the package subcommands, and dotfiles | [PR#10869] |
| Package-manager plugins | 2026.7.8. Uninstall/prune support added 2026.8.12 | [CL] [PR#11023] [PR#12332] |
| winget manager | 2026.9.3. scoop 2026.9.12. MacPorts 2026.11.11 | [CL] [PR#12928] [PR#13324] |
| Dotfile groups | 2026.10.3 | [PR#13945] |
| Settings plugins | 2026.11.8. **Still experimental** (`experimental = true` required) | [D:bootstrap/settings-plugins.md:6-16] [S:src/cli/bootstrap.rs:6119] |
| Gated as experimental at HEAD | Only settings plugins. `ensure_experimental` appears in `src/cli/bootstrap.rs` only for "bootstrap settings plugins" | grep of `src/` |

Version assumption: everything below assumes mise ≥ 2026.11.11. The local 2026.4.0 predates all of it, and the winget package lags behind releases ([I#15290]: "Winget package is stuck on 2026.10.12").

## Capability matrix

Legend: **C** covered, **P** partial (what is missing is stated), **G** gap, **?** unknown or unverified.

"Other Linux" means Fedora (dnf) and Arch (pacman/aur).

### 1. Installing mise on a fresh machine (stage0)

| Windows | Debian/Ubuntu | Other Linux | macOS | Termux |
|---|---|---|---|---|
| **P.** `irm https://mise.run/powershell \| iex` needs only PS 5.1. It installs to `~\.local\bin`, checks the zip against SHASUMS256, adds the dir to user `Path` with no admin rights, and `MISE_VERSION` pins it [D:installing-mise.md:376-395]. **Missing:** the running shell does not see the new `Path`, so stage0 must call `mise.exe` by full path. `--from` offers to install Git via winget, then stops: *"An installer that extends PATH for new shells only, such as winget, needs a new shell before this command can see it"* [S:crates/mise-system/src/git_prerequisites.rs:236-252]. Avoid `winget install jdx.mise`: it lags and disables self-update [D:installing-mise.md:403-407]. | **C.** `curl -fsSL https://mise.run \| sh` (`MISE_VERSION` pins it; checksum checked), or apt via extrepo/PPA [D:installing-mise.md:30-60,254-270]. A minimal image may lack curl and git, so stage0 runs `apt-get install curl git`. | **C.** mise.run, `dnf copr enable jdxcode/mise`, or `pacman -S mise` (extra) [D:installing-mise.md:280-325]. | **C.** mise.run, Homebrew, MacPorts [D:installing-mise.md:14]. `--from` handles the Xcode CLT git stub [S:git_prerequisites.rs:25-41]. | **P.** `pkg install mise` ships 2026.11.11 with auto-update (termux-packages `build.sh`). It runs as an **`android`** build: `OS = env::consts::OS` [S:crates/mise-util/src/platform.rs:344]. Note: `mise.run` does not list an android target [D:installing-mise.md:128-137]. |

Also relevant: `mise generate install-script --write ./bin/mise --windows` writes a **committed, version-pinned launcher** (bash plus `.cmd`). The `.cmd` uses in-box `curl` and `certutil`, with no PowerShell [D:cli/generate/install-script.md] [S:src/cli/generate/install_script.rs:205-206]. It needs the repo to be present already, so it does not solve a git-less fresh machine. Termux behavior: **?**.

### 2. Host packages

Per-manager support comes from the table in [D:bootstrap/packages/index.md], unless another source is cited.

| Windows | Debian/Ubuntu | Other Linux | macOS | Termux |
|---|---|---|---|---|
| **P.** **winget:** exact `--id --exact` installs; pins passed verbatim as `--version`; `upgrade`; `--update` runs `source update` [D:bootstrap/packages/winget.md]. **No** `state="absent"`, import, or prune. No scope, source, override, or location options (`winget.rs` passes only id, exact, version, silent, and agreement flags) [S:crates/mise-system-packages/src/winget.rs:53-78]. Reboot-required exit codes are not accepted; only NO_APPLICATIONS_FOUND and UPDATE_NOT_APPLICABLE are [S:winget.rs:9-12]. choco, by contrast, treats 1641/3010 as installed and warns [D:bootstrap/packages/choco.md:68]. mise never elevates winget; UAC prompts come per installer. **scoop:** pins, `absent`. **choco:** needs an elevated terminal. **No lockfile for any package manager:** pins are hand-written or come from `packages use id@ver`. No "unmanaged" detection, because `import` is brew-only. | **P.** apt pins; `[bootstrap.apt.sources]` covers repos and PPAs [D:bootstrap/packages/apt.md]. No `absent`, no prune, no lock. | **P.** dnf: pins plus COPR via `[bootstrap.dnf.repos]` [D:bootstrap/packages/dnf.md:42-50]. pacman: no pins, `absent` works. aur (yay/paru): no pins. No lock. | **P.** brew: versioned formula only, import and prune. brew-cask: prune casks mise installed. mas. macos-app (pin, URL, and sha256 required). macports. No lock. | **G.** No built-in Termux manager. apt is gated on `cfg!(target_os = "linux") && which("apt-get")` [S:crates/mise-system-packages/src/apt.rs:421-422], which is false for the android build. The docs do name Termux for `system_packages.elevate_with = ""` [D:bootstrap/packages/index.md:433-435], fixed in [PR#15049]. **?** Whether a linux-musl mise binary runs on Termux and would turn apt on: unverified. |

### 3. Language toolchains and CLI tools (`[tools]`)

| Windows | Debian/Ubuntu | Other Linux | macOS | Termux |
|---|---|---|---|---|
| **C.** Same row for all four desktop OSes. Global `~/.config/mise/config.toml` is locked by `mise lock --global` into `mise.lock` beside it. `install --locked` installs exactly what the lock says. `lock --check` arrived in 2026.11.10. `mise.<env>.lock` per environment. Per-OS lockfiles need `auto_env`, which defaults off until 2027.6.0 [S:src/env.rs:137-140]. [D:dev-tools/mise-lock.md:41-147] | **C** | **C** | **C** | **P/?** aqua installs static musl Linux builds on Android and rejects glibc-loader binaries since [PR#15347] (2026-11-04) [S:src/backend/aqua.rs:4036-4048]. Core plugins (node, python, …) have no android handling (grep of `src/plugins/core` finds nothing), so they are **?**. Assume runtimes come from `pkg`. |

How much the lock records depends on the backend [D:dev-tools/mise-lock.md:513-540]:

- aqua, github, http, and core archive tools: URL plus checksum per platform.
- npm and pypi: version plus a dependency graph.
- cargo, go, gem, dotnet, and rust: version only.

### 4. PowerShell modules (PSGallery)

| Windows | Debian/Ubuntu | Other Linux | macOS | Termux |
|---|---|---|---|---|
| **G.** No backend or manager. The manager list stops at apk…zypper [D:bootstrap/packages/index.md]. No community plugin found: a `gh search code` for `[package-manager]` in `mise.plugin.toml` returns vscode, gh-extensions, helium, bun, uv, herdr, and skills plugins, but no PSGallery plugin. Code-search coverage is incomplete. | **G** (pwsh on Linux is rare for this user) | **G** | **G** | n/a |

### 5. Windows AppX/debloat, macOS defaults, Linux desktop settings, services

| Windows | Debian/Ubuntu | Other Linux | macOS | Termux |
|---|---|---|---|---|
| **AppX/debloat: G.** Package plugins cannot do `absent`, and prune removes only what mise installed [D:bootstrap/packages/plugins.md]. **Registry tweaks: G** built in. An experimental settings plugin could model key→value [D:settings-plugin-development.md:59-124], but plugins must never elevate. **Services: P.** User services become Scheduled Task `mise\<name>` via `schtasks` [D:bootstrap/services.md:54]. This could replace the repo's `%SystemRoot%\System32\Tasks\{Komorebi,ButteryTaskbar}` copies. System services are Linux-only [D:bootstrap/services.md:366-372]. `[bootstrap.files]` **fails** on Windows [D:bootstrap/files.md:20-23]. | **C.** systemd system services, user units, firewall, accounts, `/etc` files [D:bootstrap.md "What you can declare"]. **Desktop settings: P.** Only through experimental settings plugins, and none exist built in or in the community that I found. | Same as Debian/Ubuntu. | **C.** `[bootstrap.settings.macos]` (Dock, Finder, keyboard, trackpad, login items, any `defaults` domain) and launchd agents [D:bootstrap/macos-defaults.md] [D:bootstrap/launchd.md]. | **G.** Services rely on `systemctl --user`. Docs and source never mention termux-services or runit; the only "termux" hit is the `elevate_with` line. **?** `[bootstrap.directories]` asks for sudo on Android [I#14780]. The issue was closed 2026-10-20, but the cited `#[cfg(target_os = "linux")] fn search_directory_flags` is unchanged at HEAD [S:crates/mise-system/src/managed_files.rs:2671-2678]. |

### 6. Dotfiles deployment

Common to all OSes: modes `symlink`, `symlink-each`, `copy`, `template`, `absent`, `fnox`, and `track` (history in place) [D:dotfiles.md:44-62] [D:dotfiles/managed.md:50-68]. **Groups** are directory trees with one `target` each, plus `exclude`, `dot_prefix`, and `depends`. Deselecting a group leaves its files orphaned; `--prune` or `unapply --group` removes them, but only untouched copies and links [D:dotfiles/groups.md]. `mise dot add` captures edits back into the repo.

| Windows | Debian/Ubuntu | Other Linux | macOS | Termux |
|---|---|---|---|---|
| **P.** `symlink` needs Developer Mode, otherwise it copies. `symlink-each` copies unless `dotfiles.windows_symlinks` is on. Stale copies are refused without `--force`; use `mode="copy"` for always-overwrite [D:dotfiles/managed.md:808-830]. Mapping the repo: each of `%USERPROFILE%`, `%APPDATA%`, and `%LOCALAPPDATA%` becomes a group with `target="~"`, `"~/AppData/Roaming"`, or `"~/AppData/Local"` (`~/AppData/...` targets appear in [D:dotfiles/managed.md:514]). `%SystemRoot%\System32\Tasks` has **no equivalent** (outside home; `[bootstrap.files]` is Unix-only), so replace those copies with user services. The PS profile copy in `bootstrap.ps1` becomes a copy group. PowerShell activation is not built in; use a `[dotfiles]` block edit [D:bootstrap/shell.md:122-124]. Mixed Windows/Linux group layouts are **still being designed**: [Disc#15921], with [PR#15953] and [PR#15954] unmerged on 2026-11-20. | **C.** Replaces `linux/bootstrap.sh` copies. Symlinks also send edits back to the repo, which the current copy model cannot do. | **C** | **C** | **P/?.** Symlinks work in `$HOME`. Shell activation supports bash, zsh, and fish [D:bootstrap/shell.md:122]. Not tested on Termux. |

Getting config from the user's own repo: `mise bootstrap --from <url> --from-dir ~/dotfiles --config-dir <dir>` clones the checkout and links `~/.config/mise` into it. Later `mise use -g` and `mise dot add` write through the link into the repo [D:bootstrap/from-repository.md:179-233].

### 7. Per-machine variants and dynamic selection

| Requirement | Coverage (same on all OSes unless noted) |
|---|---|
| Presets | **C.** "Machine modules" are `config.<name>.toml` files. A machine selects them with `env = [...]` in the untracked `~/.config/mise/miserc.local.toml`, or with `-E` plus `--save-env` [D:bootstrap/modules.md] [D:bootstrap.md "Choose what runs"]. Per-entry `env=` and `os=` filters work on packages [D:bootstrap/packages/index.md#by-config-environment]. `[bootstrap] dotfile_groups = [...]` goes in `config.local.toml` [D:dotfiles/groups.md#selecting-groups]. |
| OS selection on Termux | **Trap.** `os="linux"` does **not** match Termux: the selector compares against `OS="android"`, and only the `unix` family matches [S:crates/mise-util/src/platform.rs:374-391]. Platform environments become `unix`, `android`, and `android-arm64` [S:src/env.rs:143-158]. The docs list only linux, macos, and windows [D:configuration/environments.md:208-212]. |
| Add | **C.** `mise bootstrap packages use -e <env>` or `-p config.local.toml` [D:bootstrap/packages/index.md#add-packages-with-use]. |
| Skip one entry from a preset | **P.** There is no `enabled=false`. A more-local file's entry with the same key replaces the inherited one [D:bootstrap/packages/index.md#semantics], so overriding with `env="<never-selected>"` should work. That workaround is unverified. |
| Seen (new repo entries surfaced once) | **G.** Closest is `[vars]` with `prompt`: `mise bootstrap --prompt-vars` asks once per machine and saves answers in `$MISE_STATE_DIR/vars.toml` [D:configuration/vars.md:80-117]. But vars cannot select anything: package keys and specs are not templated [D:bootstrap.md#templates], and `miserc.toml` accepts only fixed keys [D:configuration.md:452-480]. |
| Deselect cleanup | **P.** `mise bootstrap unapply <module>` removes files, services, and dotfiles, but **not packages**; it points at `packages prune`, which is brew/plugin-only [D:bootstrap/modules.md "Resources that need separate cleanup"]. |

### 8. Registries and community extensibility

| Aspect | Finding |
|---|---|
| Package-manager plugins | **C** (mechanism). Written in Lua. `PackageInstalled` and `PackageInstall` are required; `PackageUpgrade` and `PackageUninstall` are optional. `mise.plugin.toml` sets `requires`, `supports_version_pins`, and `os` [D:package-plugin-development.md]. Hooks get `cmd`, `json`, `file`, and the other Lua modules. |
| Distribution and install | A git URL under `[bootstrap.plugins] name="url"`, or `mise plugins install package:<name> <url>` [D:bootstrap/packages/plugins.md]. System dirs like `/usr/share/mise/plugins` are ignored on Windows [D:directories.md:181]. There is **no registry shorthand** for plugins; hosting in the `mise-plugins` org "does not add a registry shorthand" [D:plugin-publishing.md:264-269]. |
| Trust | A plugin runs with the user's permissions, and "Lua is not a sandbox". Users should pin a ref and review updates. Safe mode refuses plugin installs [D:plugins.md:247-302]. |
| Limits | Plugin packages apply at step 17, after tools. No `absent`. Prune touches only what mise installed. Hooks must never use sudo [D:package-plugin-development.md#hard-contracts]. |
| Settings plugins | `SettingsRead` / `SettingsWrite` over flattened keys, with an optional `follow_up` [D:settings-plugin-development.md]. **Experimental.** |
| Third-party termux-pkg manager | **Feasible.** The plugin's `os` is compared by exact string with `Settings::os()` [S:src/system/package_plugin.rs:152-157], so `os=["android"]` (or no `os`) works. `requires=["dpkg-query","pkg"]`. Read state with `dpkg-query`, install with `pkg install -y`. Pins are rarely satisfiable because Termux repos keep only the latest version. |
| Third-party psgallery manager | **Feasible.** Read with `Get-InstalledPSResource`; install with `Install-PSResource -Version` in CurrentUser scope (no elevation). `requires=["pwsh"]`, `supports_version_pins=true`. Gotcha: on Windows, `pwsh` must already be on PATH at step 17. |

### 9. Ordering, PATH refresh, elevation, reboot

| Aspect | Finding |
|---|---|
| Ordering | **P.** A fixed 21-step order: accounts → plugins → packages → files → services → repos → dotfiles → shell → defaults → user → tools → plugin packages → settings → task [D:bootstrap.md#how-it-runs]. No cross-manager dependencies between entries; `depends` exists only for dotfile groups. |
| PATH refresh (the install.ps1 failure mode) | **G on Windows, confirmed in source.** Plugin hooks see process PATH plus shims plus global tools, and nothing re-reads the registry [S:src/system/package_plugin.rs:228-237]. mise itself says winget-installed programs "need a new shell" [S:git_prerequisites.rs:243-250]. Example: winget installs VS Code, and the vscode plugin's `code` stays invisible until a second run in a new process. Tools from `[tools]` avoid this, because mise puts them on PATH itself. |
| Elevation | **C on Linux:** sudo, then run0, then doas; `elevate_with`; `sudo=false` [D:bootstrap/packages/index.md#sudo]. **P on Windows:** mise never elevates; per-installer UAC; choco needs an elevated shell. No elevated step for AppX all-users, fonts, or WSL. |
| Reboot | **P.** choco, dnf, and zypper reboot notices; the end-of-run `follow-up` list [D:bootstrap.md#follow-up-items]. Nothing for winget. |
| Failure semantics | "A run is a sequence, not a transaction"; fix the problem and rerun [D:bootstrap.md]. Hooks default to `cmd /c` on Windows [D:tasks/toml-tasks.md:239-240]. |

### 10. Preview, status, idempotency, history

- **C** `mise bootstrap --dry-run`; `plan --json --detailed-exitcode`. The plan leaves out dotfiles, tools, defaults, and settings. `status --missing --json` and per-part `status` [D:bootstrap.md#previewing-changes].
- **C** The declarative parts are idempotent. Hooks and the `bootstrap` task rerun every time.
- **P** History: `mise dot undo` reverses what a run wrote to *tracked files* only. Packages have no rollback [D:bootstrap.md, paragraph after the run-order table].
- **P (Windows)** Dotfile sync notifications are not supported on Windows [D:dotfiles/sync.md:310]. The history watcher opens a visible terminal [Disc#13426, open].

### 11. Upgrade policy (lock, then upgrade deliberately)

| Scope | Finding |
|---|---|
| `[tools]` | **C.** `mise lock --bump --dry-run --json`, then `mise upgrade`; `install --locked`; `lock --check`; minimum release age [D:dev-tools/mise-lock.md:179-290,648]. |
| `[bootstrap.packages]` | **P.** `apply` never upgrades a `"latest"` entry; `packages upgrade` and `bootstrap --upgrade` are deliberate [D:bootstrap/packages/index.md#upgrade-installed-packages]. But **nothing records what was accepted**: there is no packages lock, and upgrade does not rewrite pins. A pruned winget version cannot be reinstalled from a pin (prior finding: 32 of 134 installed versions are no longer in winget-pkgs). |

## What is left for our tool

Marks: **(a)** could be a mise package or settings plugin; **(b)** needs our own code; **(c)** better contributed upstream.

1. **Stage0 per OS: (b), small.** This is the "something that basically bootstraps mise".
   - **Windows (PS 5.1):** install Git via winget; install mise via `mise.run/powershell` with `MISE_VERSION` pinned; reload `$env:Path` from HKCU/HKLM; call mise by absolute path; run `mise bootstrap --from <dotfiles> --from-dir ~/dotfiles --config-dir <dir>`.
   - **Debian/Fedora/Arch:** install curl and git with the native manager, then run mise.run.
   - **macOS:** mise.run.
   - **Termux:** `pkg install mise git`, plus `system_packages.elevate_with=""`.
   - Expect roughly 20–40 lines each. After the repo is cloned, `mise generate install-script --windows` can pin the version.
2. **Windows two-pass PATH refresh: (b) now, (c) later.** Stage0 runs `mise bootstrap --only plugins,packages`, reloads PATH from the registry, then runs a full `mise bootstrap` in a new process. Upstream fix: have mise re-read the registry `Path` after winget/scoop installs, which it already acknowledges in `git_prerequisites.rs`.
3. **Termux `pkg` manager: (a) now, (c) better.** A package plugin works today. Upstream: let apt run on `target_os="android"`, default `elevate_with=""` on Termux, document `android` as an `os` value, and fix [I#14780].
4. **PSGallery manager: (a).** A Lua package plugin over PSResourceGet. This is also a candidate to publish for others.
5. **Windows debloat (AppX) and registry tweaks: (a) or (b).** Registry: a settings plugin, which is experimental and cannot elevate. AppX: removal does not fit the package-plugin model (no `absent`). Run it as a `bootstrap` task or hook inside an opt-in `config.debloat.toml` module; an all-users removal needs an elevated step that stage0 owns.
6. **Selection UX (presets + add/skip + seen): (b), with (c) for the primitives.** mise already stores the selection (`miserc.local.toml` `env`, `config.local.toml`, `dotfile_groups`). We add:
   - a first-run picker that writes those files;
   - a `seen` ledger that diffs the repo's modules and entries against it and asks once about new ones (the `[vars]` prompt shows the pattern).
   
   Upstream asks: a per-entry `enabled = false`, and templated/var-driven module selection.
7. **Package version ledger: (b), with (c) as an alternative.** After `packages upgrade`, read `mise bootstrap packages status --json` and write accepted versions back as pins, or to a tracked ledger. Upstream: a lockfile for bootstrap packages.
8. **winget drift, unmanaged, and prune: (b) or (c).** Diff `winget export` against the declared IDs, or add winget `import`/`prune` upstream. The original PR listed these as follow-ups [Disc#12923].
9. **winget reboot-required exit codes and scope/override options: (c).**
10. **Leftover imperative steps** (Terminal-Icons fork build, msys2, WSL, Meslo font on Windows, Claude Code): use the mise `bootstrap` task or hooks. mise supplies the mechanism; we supply the content. Keep it guarded and idempotent. No engine needed.
11. **`%SystemRoot%` task XML copies: nothing left** if they move to `[bootstrap.services]` user services. Otherwise **(b)** an elevated step.

## Skeptic's column

| Risk | Evidence |
|---|---|
| Maturity and churn | Bootstrap is 5 months old: added 2026-06-13, stable 2026-07-09. The changelog lists 94 releases since 2026.6.6. Scheduled breaking changes: old part names removed in 2027.10.4 [D:bootstrap.md]; config-root composition deprecated in 2026.9.4; `--from-git` removed in 2026.10.0; `generate bootstrap` alias removed in 2027.9.0; `auto_env` default flips in 2027.6.0; conf.d env filenames change in 2027.8.10 [D:configuration/environments.md:173-181]. **Pin the mise version in stage0 and upgrade deliberately.** |
| Bus factor | 345 of 382 (bootstrap)/(dotfiles) changelog entries are by @jdx. PRs are often AI-generated (PR#10869 body: "generated by an AI coding assistant"). Issues close within days; the whole repo had only 2 open issues on 2026-11-20. So open-issue counts say nothing about quality; open requests live in Discussions (51 hits for "bootstrap windows"). |
| Windows support quality | Windows e2e covers winget **status and dry-run only**, with no real install [S:e2e-win/bootstrap.Tests.ps1:106-137]. Unsupported on Windows: files, system services, firewall, PowerShell shell activation, registry PATH refresh, winget absent/prune/import/scope. Symlinks need Developer Mode. Open: [Disc#12923] "Bootstrap support for windows machines", [Disc#13309] native Windows remote, [Disc#15921] Windows dotfile-group layouts, [Disc#13426] visible terminal. Usable for packages + tools + dotfiles + user services, but second-class next to macOS and Linux. |
| Termux viability | mise is packaged and current in `pkg`, and aqua tools work since 2026-11-04. Gaps: no package manager, no services, a probably-unfixed directories bug, and an `os="android"` trap (configs written with `os="linux"` skip silently). Realistic scope on Termux: dotfiles + shell activation + some aqua tools + our pkg plugin. |
| Lock-in | Config uses the mise TOML schema, and plugins are mise-specific Lua. The data (package IDs, file maps) ports easily; the semantics do not. Exit cost is moderate. Still less to carry than maintaining our own cross-OS engine, which is what the user suspects we are reinventing. |
| Real problem vs shiny tool | The install.ps1 PATH problem is real, and mise does **not** solve it for winget. mise documents the same limit. The lock-then-upgrade problem is solved for tools only. The "presets + seen" selection problem is half solved: storage yes, discovery and asking no. |
