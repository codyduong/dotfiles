# ireru

ireru installs what a machine should have and deploys the dotfiles. You list software once in `env/catalog/`, pick
presets per machine, and `ireru apply` makes the machine match. mise does the installing; ireru decides what to ask
it for, adds the parts mise does not cover (PowerShell modules, setup scripts, dotfiles), and pins versions.

It runs on Windows today. Linux, macOS and Termux compile but have not been run.

## Start

A new machine runs stage0 (see the repo README). stage0 installs Git, clones this repo, installs the pinned mise and
writes the `ireru` launcher to `~/.local/bin`, then runs `ireru init` and `ireru apply`.

| Command | What it does |
| --- | --- |
| `ireru init` | Pick this machine's presets and add-ons. |
| `ireru apply` | Install the selection and deploy the dotfiles. Shows the plan and asks first; `--dry-run` only shows it. |
| `ireru status` | Compare the machine with the repo. Changes nothing. Exits 2 when something needs action. |
| `ireru use <item or group:name>` | Add to this machine's selection. `ireru skip` removes. |
| `ireru offer` | Ask about catalog entries added since this machine last chose. |
| `ireru upgrade` | List newer versions. `ireru upgrade <item>` or `--all` upgrades and rewrites the locks. |
| `ireru lock` | Re-resolve `env/mise.lock` for every platform. `--check` fails if it is stale. |

`ireru` finds the checkout through `$IRERU_HOME`, else `~/.config/ireru/home` (stage0 writes it), else `~/dotfiles`.
It uses the mise stage0 installed in `~/.local/bin`, or `$IRERU_MISE`.

## Where things live

| Path | Tracked | Holds |
| --- | --- | --- |
| `env/catalog/<group>.toml` | yes | Items, one group per file |
| `env/presets.toml` | yes | Presets: named lists of groups |
| `env/scripts/<id>/` | yes | Script items |
| `env/mise.lock` | yes | Every mise tool's version and checksums, for every platform |
| `env/host.lock` | yes | Versions of host packages (winget and the like) |
| `env/ireru.toml` | yes | The mise and uv pins, lock platforms, lock policy |
| `~/.config/ireru/selection.toml` | no | This machine's presets, additions and skips |
| `~/.config/ireru/deployed.json` | no | Hashes of the dotfiles ireru copied, to tell its copies from your edits |

Under `~/.config/mise`, ireru writes only `conf.d/50-ireru-generated.toml` and `mise.lock`. It never touches your
`config.toml`. It never commits and never elevates; a script that needs admin asks for UAC itself.

## Adding software

An item names a source per platform. `any` covers every platform. The most specific key wins: `windows`; `macos`;
`ubuntu`, `debian`, `fedora`, `arch`, then `linux`; `termux`, then `android`; `unix` for everything but Windows.

```toml
[ripgrep]
any = "mise:ripgrep"

[powertoys]
windows = "winget:Microsoft.PowerToys"

[ffmpeg]
windows = { use = "mise:github:GyanD/codexffmpeg", asset_pattern = "ffmpeg-*-full_build.zip", version = "9.1" }
```

Then `ireru lock` to pin it, and `ireru use ripgrep` (or add it to a group in a preset) to install it.

| Source | Installs through | Version pinned in |
| --- | --- | --- |
| `mise:<tool>` and `mise:<backend>:<id>` (aqua, github, http, cargo, npm, go ...) | mise | `env/mise.lock` |
| `winget:`, `scoop:`, `choco:`, `apt:`, `dnf:`, `pacman:`, `brew:`, `flatpak:` ... | `mise bootstrap packages` | `env/host.lock` |
| `psgallery:` (PowerShell modules), `pkg:` (Termux) | ireru itself | `env/host.lock` |
| `script:<id>` | `env/scripts/<id>/` | the script |
| `dotfiles:<dir>` | copied into `$HOME` | the repo |

Prefer `mise:` where a tool has one: it pins exactly and installs without admin. Use a host manager for desktop apps
and anything that needs an installer.

### Tools from cargo, npm and PyPI

These go through mise's backends, so they install per tool, not into one shared global prefix. Their versions land
in `env/mise.lock` like any other tool.

- **cargo.** `any = "mise:cargo:cargo-chef"`. mise uses cargo-binstall when it is installed and builds from source
  otherwise. A git build: `mise:cargo:https://github.com/<owner>/<repo>` with
  `version = "tag:v1.2.0"`, `"branch:main"` or `"rev:<sha>"`. mise has no option for a nightly toolchain; a tool
  that needs one is a script item running `cargo +nightly install`.
- **npm.** `any = "mise:npm:@yaakapp/cli"`. The generated config sets mise's `npm.package_manager` to `npm`, because
  mise's default installer keeps each tool's dependency graph in a sidecar next to `mise.lock`. ireru does not deploy
  the sidecar, and `mise install --locked` refuses a tool without it.
- **PyPI.** Not through `mise:pipx:` for the same reason: with uv, mise locks the dependency graph in a sidecar.
  A Python tool is a script item that runs `uv tool install` (see `env/scripts/poetry/`).

## Script items

For anything that is not a package: a font, a registry setting, a scheduled task, a one-off migration.

```toml
[meslo-font]
windows = "script:meslo-font"
```

`env/scripts/meslo-font/` holds two files:

- `test`: read-only. Exits 0 when the machine already has what the script provides.
- `run`: makes it so. Runs only when `test` fails.

On Windows they are `test.ps1` and `run.ps1`, run by `pwsh`. Elsewhere they are `test.sh` and `run.sh`, run by
`sh`. Both run through `mise exec`, so every catalog tool is on PATH.

After `run`, ireru runs `test` again. A script whose `test` still fails is reported, and `apply` exits nonzero. So a
script is idempotent as long as its `test` is accurate. `run` exiting 3010 means "done, reboot to finish".

## Dotfiles

`env/catalog/dotfiles.toml` lists the trees: `shared/home`, then `windows/.files/%USERPROFILE%` and the other
`%VAR%` trees on Windows. Later trees win. On Windows files are copied. A file you edited at home is never overwritten:
`apply` lists it as `edited`, and copying it back into the repo is up to you.

## Locks

`env/mise.lock` pins every mise tool, with checksums, for every platform in `env/ireru.toml`, so every machine
installs the same version. `env/host.lock` records the version of each host package the first time a
machine installs it. By default an installed package is never moved. `ireru upgrade` is the one way versions change.

## Development

From `tools/ireru/`:

```
uv run --no-project --with mypy --with pytest python -m pytest -q
uv run --no-project --with mypy --with pytest python -m mypy
```

Never plain `uv run`, which creates a `.venv` and `uv.lock`. The design is `design/r2-synthesis/design.md`; where
things stand is `HANDOFF.md`.
