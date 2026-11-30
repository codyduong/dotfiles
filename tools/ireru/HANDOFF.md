# ireru: handoff

Where things stand, for the next session. The design contract is `design/r2-synthesis/design.md`. History and
rationale live there and in commit messages, not in a separate decision log.

## State (2026-11-30)

- **What it is:** a stdlib-only typed-Python catalog compiler in front of mise. It replaces `windows/scripts/install.ps1`
  (deleted in M6) and the PowerShell v1 under `windows/winstate/`, on Windows first, then Linux, macOS and Termux.
- **Where:** branch `ireru`, worktree `~/dotfiles-ireru`. Local only, never pushed.
- **Commits:** see `git log main..ireru`, each round freshly reviewed. Rebased onto `main` on
  2026-11-30. Merging to `main` is the user's call.
- **Built:** the pure core (catalog parse, selection, compile to a mise conf.d fragment and a universe config, host-lock
  decisions, machine identity). Identity is frozen: a 6-hex keyed hash of the OS machine ID, or a random code where there
  is none, with tracked files at `env/machines/<code>.toml`.
- **Spikes:** S1 to S5, S7 and S8 ran on 2026-11-30 (`design/spikes.md`).
- **Engine:** `mise.py` and the verbs `apply`, `status`, `lock` and `upgrade`, tested against a fake mise process
  (`tests/test_engine.py`). design.md "Engine build" lists where they depart from the design. `ireru lock` and
  `ireru apply --dry-run` ran against the real `env/` with an isolated mise home; nothing was installed.
- **Edges:** `deploy.py` (copy with edit detection, symlink-each), `native.py` (PSGallery through PSResourceGet, Termux
  `pkg`), and the verbs `init`, `use`, `skip` and `offer`. In `env/`, admin scripts elevate themselves and the Scheduled
  Task XMLs are script items. Design reconciliation E1 to E6.
- **Fixes (branch `ireru-fix`):** the end-to-end findings. npm tools install with npm (no lock sidecar), `yarn` is
  classic 1.x, `poetry` is a `uv tool install` script, a winget package with no version is adopted and never recorded,
  and `apply` asks then offers on a terminal. `ireru lock --check` and `ireru apply --dry-run` pass on the real catalog
  (design.md "Engine build").
- **Review round (branch `ireru-round`):** only winget's "No version found" code retries a pin, any other install
  failure is an error; a probed version must start with a digit; mise self-updates after the `Apply?` question; the
  deploy summary shows blocked targets; `upgrade` names packages to mise as `kind:id`; one dotted-number version order
  in production and tests; `select.py` (selection verbs) and `session.py` (console, PATH) split out of `apply.py`;
  `Mise.discover`; `tests/test_mise.py` pins the CLI argv; `migrate/check_env.py` passes again. The e2e checks pass.
- **M3 (2026-11-30):** on aae427 (preset `personal` + `group:3d-printing`, with the winget mise 2026.11.14 through
  `IRERU_MISE`): `ireru lock`, `init`, then three applies. The first stopped on a mise race (dotnet 8 and 9 extract
  `dotnet.exe` into one shared root at once); the rerun repaired it; the third, after EverythingPowerToys became a script
  item (winget cannot match its per-user entry, so it reinstalled every run), had nothing to do and `status` read
  `in sync`. 54 winget packages adopted, 2 installed, 83 mise tools, 9 dotfiles kept as `edited`, `env/host.lock` 38
  first sightings.
- **M4 (2026-11-30, partial):** the opt-in `migrate` group's `dedupe-winget-twins` removed 8 CLI twins. GitHub.cli,
  GoLang.Go and OpenJS.NodeJS.20 are machine-wide MSIs: their uninstall needs a UAC prompt, which was cancelled, so
  `status` shows that script's test failing until the user reruns `ireru apply` and accepts it. Left for the user:
  NVM, pyenv-win, scoop, the cargo duplicates, and winget `jdx.mise` (after the stage0 mise is in `~/.local/bin`; the
  auto-mode classifier blocked running the mise.run installer).
- **M6 (branch `ireru-m6`):** stage0 moved to `bootstrap/stage0.{ps1,sh}` (logic unchanged; the README fetches it from
  `main`). Deleted: `windows/scripts/install.ps1`, `uninstall-bloat.ps1` (its 37 removals are in `debloat-appx`),
  `windows/setup/{git,remote}.ps1`, and `windows/scripts/utils.ps1` whole (every function in it served install.ps1),
  with `windows/scripts.ps1` and the profile's `scripts` entry. `bootstrap.ps1` runs `uv run --script
  tools/ireru/run.py apply` (`-update` is the same apply, `-skip` skips it) and keeps only the PowerShell profile half.
  The komorebi JSON patch is gone: the tracked `komorebi.json` sets `app_specific_configuration_path` through
  `$Env:USERPROFILE`, which komorebi 0.1.41 expands (`komorebi/src/core/pathext.rs`). README: stage0 one-liner, then
  `bootstrap.ps1 -skip` for the profile, and an ireru command table.
- **User's calls (2026-11-30, in the sign-off doc):** merge later, through a PR; take the M4 defaults; exit 0 on a
  withheld key; keep the machine-selection rule; Android later. Done on the branch, each its own commit:
  - Dotfile edits taken back: komorebi.json (monitor UID, Rows layout), .wezterm.lua, PowerToys Run settings, and the
    gh credential helper in .gitconfig (by name, not the MSI's path, so it survives the GitHub.cli uninstall). Not
    taken: `~/.claude/settings.json`'s autoMode block, which describes a private repo; it stays `edited` here. The
    four line-ending-only files and komorebi.json took the repo copy (backups in the session scratchpad).
  - `windows/profile.ps1` bumped to 2.0.0, so the profile's update check flags the switch on every machine.
  - ButteryTaskbar dropped (unused; ExplorerPatcher covers it). The Komorebi task XML runs pwsh 7, not 7-preview.
    `scheduled-tasks` stays unselected on aae427: its task is registered there (Disabled), so the item's test passes.
  - NVM is not in `dedupe-winget-twins`: its uninstall deletes NVM's Node versions with their global packages, which a
    `mise which node` guard cannot see. On aae427 it holds only npm and corepack; removing it is a user command.
- **M4, rest:** the cargo duplicates and scoop were hand-installed here (install.ps1 never installed either), so they
  are one-off commands for the user, not script items. The auto-mode classifier blocked `cargo uninstall`. Ten crates
  have a mise copy (cargo-binstall, cargo-chef, cargo-wix, diesel_cli, emmylua_check, flamegraph, oxipng, ripgrep,
  sea-orm-cli, stylua); hitokage, masir and pay-respects are local builds and stay. Scoop: zig and grpcurl are
  duplicates; 7zip stays (the winget 7-Zip is not on PATH), openjdk stays (JAVA_HOME points at it, and mise's java is
  17, not 23), and gcc, lua and lua-language-server have no catalog item. pyenv-win holds altair and pandas and a
  thefuck that no longer imports on 3.12 (`imp`): the user decides. `mise which` resolves anything in `~/.cargo/bin`
  (mise's rust tool owns it), so a cargo guard must look in `mise bin-paths` outside that directory instead.
- **Not built:** `registry.py`; version orders other than dotted numbers (dpkg, rpm, prereleases read as unknown); a
  hand-install report for host packages; the PowerShell profile half of `bootstrap.ps1` (E2). M5's cache steps
  (`oh-my-posh init`, `zoxide init`) stay in `bootstrap.ps1`: they write into the profile's `components` and `aliases`
  directories, which the same script deletes and recopies on every run, so they move only with the profile copy.
  stage0 has not run end to end on a fresh machine.
- **Open on the review round:** the brief asked that a withheld key exit 3; design.md R3 says a skip is a warning, not
  a failing exit, so it still exits 0. A one-line change in `_verdict` if the user wants 3.

## Checks

From `tools/ireru/`:

```
uv run --no-project --with mypy --with pytest python -m pytest -q
uv run --no-project --with mypy --with pytest python -m mypy
```

Never use plain `uv run`, which creates a `.venv` and `uv.lock`.

An end-to-end check without touching the machine: point `MISE_CONFIG_DIR`, `MISE_DATA_DIR`, `MISE_CACHE_DIR` and
`MISE_STATE_DIR` at a scratch dir, `HOME` and `USERPROFILE` at a scratch home that has `AppData/Local` (mise's sigstore
TUF cache lives there; without it every attested tool fails `mise lock`), `IRERU_HOME` at a git checkout (`lock`
lists tracked changes with git, so a plain copy fails after writing; `env/mise.lock` is not tracked, so run `lock`
before `lock --check`) and `IRERU_MISE` at
a mise 2026.11.14, then `uv run --script tools/ireru/run.py lock` and `... apply --dry-run`. Set `GITHUB_TOKEN` (from
`gh auth token`) or the GitHub API rate limit stops `mise lock`. On 2026-11-30 a sigstore cache created fresh in the
scratch home failed every attested tool ("could not load the TUF trust root"); a copy of one from an earlier run worked.
The cause is not known.

## Next

1. User: install the pinned mise to `~/.local/bin` (stage0 step 2), rerun `ireru apply` and accept the UAC prompt
   (three uninstalls), run the NVM, cargo and scoop removals, decide pyenv-win, then remove winget `jdx.mise`.
2. The user reviews the PR. Their unpushed `main` commits sit under `ireru` (a branch on `origin/main` would deploy an
   older `CLAUDE.md`), so the PR shows them until `main` is pushed.
3. The profile half of `bootstrap.ps1` (E2 design call): the user leans to script items, pending answers on script
   languages, platforms and idempotency (given in the PR). `POSH_THEMES_PATH` still comes from the winget oh-my-posh
   (`shell.toml` note).
4. PATH length: a tool started through a mise shim gets every tool's bin directory (5,178 characters for 83 tools),
   which crossed the 8191 cmd.exe accepts (mise warns). The profile now prepends only the shims directory; six dead
   or duplicate User PATH entries are gone (a shim-started tool now sees 7,838). The core script item
   `mise-installs-dir` reinstalls every tool under `C:\.mise-installs` (about 1,700 characters shorter), then sets
   `MISE_INSTALLS_DIR` for the user; in that order, no new shell ever sees an empty folder. Then the user deletes
   `%LOCALAPPDATA%\mise\installs` and `\i`.
   Never run `mise install` with a test `MISE_INSTALLS_DIR`: it reshims the shared shims directory from that folder
   (it emptied it once on aae427; `mise reshim` restored it). M7 is done.
5. Run stage0 on a fresh Windows machine or VM. Expect the `msys2` script to fail there: it needs `C:\msys64`, which
   install.ps1 used to create, and nothing in the catalog creates it. `msys2-base` only unpacks the archive into
   mise's own folder. Either add `winget:MSYS2.MSYS2` (which `env/scripts/msys2/run.ps1` already names) or have a
   script seed `C:\msys64` from that archive.

On aae427, `~/.local/bin/ireru.cmd` and `~/.config/ireru/home` point at this worktree; repoint both at `~/dotfiles`
after the merge.

## Open user decisions

- Tracked machine selections: keep the one lookup rule (`env/machines/<code>.toml` if present, else the local file) or
  pick one location. This is open question 2 in the design.
- Deferred: an unmanaged-tool alias or reconcile map, and detection of multiple installs of one tool.
