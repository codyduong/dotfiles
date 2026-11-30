# Grounding: Windows package-state manager

Shared input for every architect runner. Scratchpad root below is
`C:\Users\duong\AppData\Local\Temp\claude\C--Users-duong-dotfiles\6106379e-a7bf-4163-b451-27b9214d6580\scratchpad`.

## Read these

- `scratchpad\research-windows.md`: winget configure / import / export / pin, PSResourceGet, scoop, PATH refresh, item-by-item mapping of install.ps1. Key finding: 32 of 134 installed winget versions are no longer in winget-pkgs, so a winget lock is an "accepted version" ledger, not a reproducible reinstall.
- `scratchpad\research-mise.md`: mise lockfile (global `mise lock --global`, `install --locked`, lock format v1-v4, per-backend lock fidelity), backend coverage per tool, PATH/shims, alternatives.
- `scratchpad\architect\prior-art.md`: NixOS and other prior art (may still be in progress when you start; read it if present).
- `scratchpad\inventory\*`: real machine state (winget export, mise ls, cargo list, PS modules, scoop, baselines of what is outdated).
- `C:\Users\duong\dotfiles\windows\scripts\install.ps1`, `utils.ps1`, `bootstrap.ps1`, `uninstall-bloat.ps1`: the system being replaced.
- `C:\Users\duong\.claude\CLAUDE.md`: the user's working agreement (prefer idiomatic tools over bespoke code; justify custom abstractions; no defensive fallbacks beyond what is asked).

## The existing system (what is wrong with it)

- `install.ps1` (360 lines) is an imperative list of `Install-Winget`, `Install-PowerShell`, `Install-GitHubRelease` calls plus inline blocks (Terminal-Icons fork clone+psake build, msys2 version heuristic, Meslo font, poetry via curl|py, Claude Code via irm|iex, WSL). Helpers live in `utils.ps1` (596 lines).
- No lock. "Update" means "upgrade whatever is outdated right now", with a prompt.
- Fragile in-run ordering: a tool installed earlier in the run is not on `$env:Path` for later lines (winget never refreshes the running shell). Several TODOs admit this.
- Drift: machine has Node from 3 managers, Python from 4, go/gh/zig/java duplicated, a stale scoop, cargo-installed duplicates of mise tools. `Install-Winget pulumi` is a wrong ID.
- `uninstall-bloat.ps1` (AppX removals) is orphaned; nothing calls it.
- Dotfiles are deployed by copy (bootstrap.ps1), not symlink. Anything the tool writes on the machine (e.g. a regenerated lock) must flow back into the repo deliberately.

## Environment facts (measured on this machine, 2026-11-19)

- Windows 11 Home 22631 (no Windows Sandbox), pwsh 7.6, Windows PowerShell 5.1 present, winget 1.29.380, PSResourceGet 1.2.1 in-box, mise 2026.4.0 via winget (latest v2026.11.10; winget index lags at 2026.11.2), uv 0.5.2 standalone (latest 0.13.9), scoop 0.5.3.
- A fresh machine has only Windows PowerShell 5.1 + winget (App Installer). Anything else must be bootstrapped.

## User requirements and decisions (verbatim; do not reinterpret)

Original request:

> "OK can we run our upgrade script and upgrade everything we normally use. I use install.ps1 which I handwrote but now is not really the way we should be doing it. I think we should be using a package manage (winget) properly. Is there any way to have a registry file like with winget (ie. im thinking like asdf or mise or yarn package.json or toml) where it also has a lockfile. It'll basically be our registry for managing our installed versions as well as managing when we update them. We need to do comprehensive research. The problem is we have various sorts of installs from Powershell modules (raw Github releases), Winget, and more (including some global packages for specific tooling like within node and whatnot). The install.ps1 has also been pretty fragile with issues around installing tooling after just installing tooling."

Decisions so far:

- Registry shape (first answer, later superseded in part by the selection requirement): "Native files + driver (Recommended)".
- Dedup approved: "CLI tools: winget/cargo to mise, Scoop entirely".
- Node: "Drop NVM, mise owns node (Recommended)".
- Python: "How does uv manage the global install, it does well right? If so i prefer uv owns python". (Verified uv global install works; uv owns Python. pyenv-win removal NOT yet approved.) Also: "for standalone projects that are entirely node or entirely python (latter is much more common) I would prefer uv (and probably supporting all other py managers like pyenv, just because other people may not be using mise."
- Scope and variants: "Yes I would like all user-facing apps. But the one thing I would like to do is maintain different variants of installs. One thing I liked about install.ps1 was I was planning on eventually have different customized installs (ie. a personal machine might install games, or 3d printing tools), a server might just have my dev tooling so I can ssh but no games, et cetera. ALso I believe in either my bootstrap.ps1 or others it would also strip non essential defaults based on needs (vary machine to machine)."
- Selection: "Hmm I would prefer a more dynamic selection if possible (ie. yes we can have machine profiles, but for various reasons or to slim down installs a user might select a subset of the machine installs, or add more). We just need a good way to keep track of this (and if they ever change their mind, ie didnt install originally but would now like to install a new tool, or a new tool was put in our repo and it needs to pulled down, and so on. May need to think more about this since its not as easy as simple machine profiles. We may provide some but we may need to actually dynamically create the config on the fly during the initial install."
- Upgrade timing: "After the registry exists (Recommended)".
- Design pass: "I would like a design pass (and ideally take inspiration from something like nixOS, which is something I've always wanted to adopt properly), but maybe their ideas dont apply. Or other tooling as well. It should be robust enough that eventually if I decide hey this should be a standalone project for arbitrarily managing any type of install on windows I could fork it out of this repo. IE. I imagine coauthors would provide arbitrary community providers aside from the official supported ones like winget, mise, github releases (these are the three I think I most commonly leverage in the install.ps1)."

## The strawman already shown to the user (a starting point, not a constraint)

- Tracked catalog `registry.toml`: presets (named lists of groups) and entries keyed by provider + id, each with a group and optional policy (`locked` | `latest` | `self-updating`) and version constraint.
- Untracked per-machine `selection.toml`: `presets`, `add`, `skip`, `seen` (catalog entries already offered, so new repo entries outside selected groups are surfaced once).
- Native per-provider locks, tracked: `mise.lock`, `winget.lock.json` (filtered `winget export` usable by `winget import --no-upgrade --ignore-unavailable`), `psmodules.lock.psd1` (RequiredResource format). Lock covers the union of all machines' accepted versions.
- Driver verbs: `apply` (install selected-but-missing at locked version, never upgrade), `upgrade [id|--all]` (upgrade then rewrite lock), `check` (per-entry status: ok / missing / new / unmanaged / drift), `add`/`skip`.

## Hard facts any design must honor

- Bootstrap: must start from Windows PowerShell 5.1 + winget on a fresh machine.
- Some providers cannot pin or reproduce versions (self-updating apps, pruned winget versions). Locks must degrade honestly, never fail the whole apply.
- Some steps need elevation (machine-scope installers, AppX removal for all users, fonts, WSL); some need reboot.
- mise: lockfile lives beside its config file; global lock via `mise lock --global`; `--locked` installs; lock fidelity varies by backend (url+checksum for aqua/core, version-only for cargo/go/dotnet/rust).
- winget pins are machine-local and cannot be exported.
- PSResourceGet has no lock; an exact-version RequiredResourceFile works as one.
- Ordering dependencies are real (winget installs mise before mise tools; PowerToys before its plugin; Git before git config steps).
- Dotfiles deploy by copy: whatever the tool regenerates on a machine must get back into the repo by an explicit path.
