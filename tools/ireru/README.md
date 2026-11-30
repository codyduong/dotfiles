# ireru

ireru installs what a machine should have and deploys the dotfiles. You list software once, choose which parts each
machine gets, and `ireru apply` makes the machine match. mise does most of the installing.

Only Windows has been run so far. Linux, macOS and Termux are written but untested.

## Concepts

- **Item:** one piece of software or setup, such as `ripgrep` or a font. Items live in `env/catalog/`.
- **Group:** one file in `env/catalog/`, such as `cli.toml`. A group is a set of items.
- **Preset:** a named list of groups, in `env/presets.toml`, such as `personal`.
- **Selection:** what this machine gets: presets, plus items or groups added or skipped. It is stored in
  `~/.config/ireru/selection.toml` and is not tracked.

## Start

On a new machine, run stage0 (see the repo README). It installs Git, mise and the `ireru` command, then runs
`ireru init` and `ireru apply`.

| Command | What it does |
| --- | --- |
| `ireru init` | Choose this machine's presets. |
| `ireru apply` | Install the selection and deploy the dotfiles. It shows the plan and asks first. `--dry-run` only shows it. |
| `ireru status` | Show what differs from the repo. Changes nothing. Exits 2 when something needs action. |
| `ireru use ripgrep`, `ireru use group:cli` | Add an item or a group to this machine. `ireru skip` takes one away. |
| `ireru upgrade` | List newer versions. `ireru upgrade <item>` or `--all` installs them and updates the pins. |

ireru never touches your own mise `config.toml`, never commits, and never asks for admin itself. A script that
needs admin shows a UAC prompt.

## Adding software

Add an item to a group file. Each line says where the item comes from on a platform. `any` covers every platform,
and a platform key (`windows`, `linux`, `macos`) wins over it.

```toml
[ripgrep]
any = "mise:ripgrep"

[powertoys]
windows = "winget:Microsoft.PowerToys"
```

Then run `ireru lock` to pin its version, and `ireru use ripgrep` to install it.

| Source | Use it for |
| --- | --- |
| `mise:<tool>` | Command-line tools. Pinned exactly, no admin needed. Prefer this. |
| `winget:`, `apt:`, `brew:`, `scoop:` ... | Desktop apps and anything with an installer. |
| `psgallery:` | PowerShell modules. |
| `script:<id>` | Anything else (see Script items). |

Linux distributions (`debian`, `fedora`, `arch`, `ubuntu`) and `termux` have their own keys too.

### Tools from cargo, npm and PyPI

Each tool installs on its own through mise, not into one shared global folder, and its version is pinned like any
other.

- **cargo:** `any = "mise:cargo:<crate>"`. A build from git uses `mise:cargo:https://github.com/<owner>/<repo>` with
  `version = "tag:v1.2.0"` (or `branch:` or `rev:`). mise cannot pick a nightly toolchain; that needs a script item.
- **npm:** `any = "mise:npm:<package>"`.
- **PyPI:** a script item that runs `uv tool install`, like `env/scripts/poetry/`. `mise:pipx:` does not work
  here, because its pinned install needs an extra lock file that ireru does not deploy.

## Script items

A script item is for things that are not packages: a font, a scheduled task, a one-off cleanup.

```toml
[meslo-font]
windows = "script:meslo-font"
```

`env/scripts/meslo-font/` holds two scripts, `test` and `run`. They are `.ps1` files run by PowerShell 7 on Windows and
`.sh` files run by `sh` elsewhere. Every catalog tool is on their PATH.

1. `test` checks whether the machine already has it. It changes nothing and exits 0 if so.
2. `run` runs only when `test` fails.
3. `test` runs again. If it still fails, `apply` reports it and exits nonzero.

So running `apply` twice is safe, as long as `test` is accurate.

## Dotfiles

`apply` copies `shared/home` into your home folder, and on Windows the trees under `windows/.files/` too. A file you
edited at home is never overwritten. `apply` lists it as `edited`, and copying it back into the repo is up to you.

## Versions

Versions are pinned in `env/mise.lock` and `env/host.lock`. An installed package never moves until you run
`ireru upgrade`. The policy is in `env/ireru.toml`.

To change ireru itself, see `HANDOFF.md` (checks) and `design/r2-synthesis/design.md`.
