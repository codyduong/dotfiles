# Round 2, candidate B: `ireru` as a typed-Python catalog compiler in front of mise

Status: design sketch. Nothing was installed, nothing from mise, winget or any bootstrap was run, and no spike was run.
What WAS run: Python 3.12 (stdlib only, `-I -B`) over the sketch's pure core and the sample data, to generate and re-check
the golden files in `sample/generated/`; `sh -n` and the PowerShell parser over both stage0 scripts. mypy was **not** run
(not installed; installing is out of scope). The tool is named `ireru` (the user's choice, 2026-11-30; it replaced the placeholder `tool`).

Citation key: `[D:path]` mise docs and `[S:path:line]` mise source, both at commit `eccbfe3` (`v2/mise-src/repo`);
`[CL]` mise `CHANGELOG.md` at that commit; `[cap §n]` = `v2/mise-capability.md` section n; `[mig-dev]`/`[mig-apps]` =
`v2/winget-migrate-dev.md` / `-apps.md`; `[T:pkg]` termux-packages `packages/<pkg>/build.sh` (read 2026-11-21); `[U]` uv docs;
`[M]` mypy docs. "Spike Sn" marks a behavior I could not verify from docs or source; the list is in "Open questions and risks".

One sentence: **the user edits a small OS-agnostic source model (catalog of logical items with per-OS sources, presets,
per-machine selection, a host-package lock); `ireru` compiles the selected state into plain mise config, which mise
executes (`mise install --locked`, `mise bootstrap packages ...`). mise TOML is object code: generated, machine-local,
never edited. `ireru` itself is stdlib-only Python run by uv, so there is nothing to build, publish or update when mise
releases.**

## Problem

Replace the Windows-only winstate v1 (a PowerShell 7 engine, 1,859 core lines plus 938 provider lines [repo-how B2]) and
three copy-based bootstraps with one setup that feels the same on Windows 11 (first), Debian/Ubuntu, Fedora/Arch, macOS and
Termux. Binding inputs, newest first (grounding-v3): a **front-end in front of mise, compiler-toolchain style**: no mise
fork, no upstream work, and it must not need an update per mise release; **typed Python, strict, run via uv** on all four
OS families; **host-package locks**, default mode (a) "new installs get the locked version, never downgrade an installed
package, `upgrade` rewrites the lock", configurable to (b) "enforce the exact locked version everywhere"; **move as much as
possible off winget** onto mise backends with immutable versions; Linux/Termux dotfiles may be symlinks; several UAC prompts
on a fresh Windows are fine; no spikes now.

What makes the shape non-obvious:

- OS package repos do not keep every version [grounding-v3]. winget had pruned 32 of 134 installed versions; apt and dnf
  keep a build only while its distro release's repo carries it ("mise cannot install a version your apt sources no longer
  carry" [D:bootstrap/packages/apt.md "Version pins"]; dnf: "mise does not fetch an archived RPM" [dnf.md]); pacman keeps
  only the current build [pacman.md]; Homebrew bottles exist for the current version only [brew.md]. So a host lock can only
  promise what its source can reinstall. The lock is useful exactly where the migration tables leave host packages: about 24
  winget packages that need an installer, plus 15 PSGallery modules, whose versions are immutable.
- mise has no host-package lock, no presets/seen, no Termux or PSGallery manager, no Windows PATH refresh after winget
  [cap §2, §4, §7, §9, §11]. Those are the compiler's reasons to exist.
- mise's young surface churns: `bootstrap` is 5 months old with scheduled removals [cap "Skeptic's column"]. The compiler
  must keep its mise-facing code to two files and a small, mostly old surface.
- On Termux mise reports `android`, so `os = "linux"` skips it silently [cap §7]. One host table owns that.

## Usage (caller's view)

This section is the spec. The types in Shape serve it. Every verb is the same on every OS; only stage0 differs.

### A fresh machine: stage0 per OS, then `ireru`, then mise

| OS | Run | stage0 installs | Hands over to |
|---|---|---|---|
| Windows 11 (PS 5.1 + winget) | `irm .../bootstrap/stage0.ps1 -OutFile $env:TEMP\s0.ps1` then `powershell -NoProfile -ExecutionPolicy Bypass -File $env:TEMP\s0.ps1` | `winget install Git.Git` (UAC), clones the repo, reads the two pins from `env/ireru.toml`, mise via `mise.run/powershell` at the pinned version (checksum-verified, user PATH, no admin) | `mise exec uv@<pin> -- uv run --script tools/ireru/run.py init` then `apply` |
| Debian/Ubuntu, Fedora, Arch | `curl -fsSL .../stage0.sh \| sh` | `apt-get`/`dnf`/`pacman` curl + git, clone, pinned mise via `mise.run` | same, through `mise exec uv@<pin>` |
| macOS | same line | clone (git from Xcode CLT; stage0 stops and says so if absent), pinned mise | same |
| Termux | `pkg install -y curl`, then the same line | `pkg install git mise uv python`; pins are floors there (`pkg` cannot pin) | `uv run --script ...` (system Python) |

Files: `bootstrap/stage0.ps1` (about 45 lines of logic) and `bootstrap/stage0.sh` (about 40; one `case` arm per OS is the only
per-OS code outside the catalog). Neither knows a package, a group or a selection. After `apply`, `uv` is a mise tool (or
a `pkg`) and the launcher `~/.local/bin/ireru` (written by stage0, one line) needs nothing else.

```text
$ ireru init
this machine is 1ff435
Host: windows (tags: windows any)             # Termux: termux (tags: termux android unix any)
Presets:  base (dotfiles core shell cli)  dev (+dev cloud editors containers)
          workstation (+desktop)  personal (+gaming creative)
Presets [workstation]: <enter>
Add-ons: 3d-printing (Slicers)   debloat (AppX removal; cannot be undone)
Add [none]: 3d-printing
wrote ~/.config/ireru/selection.toml   (this machine only; offered items are recorded in seen.toml)

$ ireru apply
Plan for 1ff435 (windows), host-lock mode new-installs:
  mise tools     28   (env/mise.lock)
  winget         14   (2 pinned for a new install, 8 float, 4 self-updating)
  native          3   (psgallery)
  dotfiles        4 roots, 2 scripts
Apply? [y/N] y
...
host.lock: recorded 6 first sightings.  Tracked files changed (review, then commit; ireru never commits):
  M env/host.lock
```
(All transcripts are illustrative; counts match `sample/`.)

### Day 2

| I want to | Command | Notes |
|---|---|---|
| Preview / apply | `ireru apply --dry-run` / `ireru apply` | idempotent; a crash is repaired by rerunning |
| What is out of sync | `ireru status` | read-only; exit 2 when actionable |
| Add a tool that exists in the catalog | `ireru use lazygit` (or `group:3d-printing`) | writes the machine selection, offers to apply |
| Add a tool the catalog lacks | add 2 lines to `env/catalog/cli.toml`, then `ireru lock` | catalog is text you edit; no `catalog add` verb |
| A new line arrived by `git pull` | in a selected group: installs on the next `apply`. Outside: `ireru offer` asks once | `apply` ends with `offer` on a TTY |
| Check a catalog edit for every OS | `ireru compile --host termux` (prints, writes nothing); CI runs it for six hosts | golden files are `sample/generated/` |
| Candidates for upgrade | `ireru upgrade` (no args: changes nothing) | tools: `mise lock --bump --dry-run --json`; host: mise's own dry-run text |
| Upgrade some / all | `ireru upgrade node git` / `ireru upgrade --all` | rewrites `env/mise.lock` and `env/host.lock` in the checkout |
| Keep what a self-update just installed | `ireru lock --accept winget:Git.Git` | records installed versions as accepted |
| Align all machines | set `mode = "exact"` in `env/ireru.toml`, commit | or per machine, or per source: below |
| Upgrade mise itself | edit `[bootstrap] mise` in `env/ireru.toml`; `apply` runs `mise self-update <v>` | Termux: `pkg upgrade mise`; the pin is a floor |
| Opt in to debloat | `ireru use group:debloat` | a script item; 37 AppX patterns |

### What the user reads and edits (full files in `sample/`)

The catalog: one TOML file per group (`env/catalog/cli.toml`), one table per logical item, one key per host tag. Tags,
most specific first: `ubuntu > debian > linux > unix > any`, `termux > android > unix > any`, `windows`, `macos`. `false`
means "nothing here, deliberately" and stops fall-through to `any`; an absent key means "not applicable". Both are quiet.

```toml
# env/catalog/core.toml
[git]
windows = "winget:Git.Git"          # stays a host package
macos = "brew:git"
debian = "apt:git"
fedora = "dnf:git"
arch = "pacman:git"
termux = "pkg:git"

# env/catalog/cli.toml
[ripgrep]
any = "mise:ripgrep"                # a mise tool on every OS...
termux = "pkg:ripgrep"              # ...except Termux (design.md S6)
[yazi]
any = "mise:yazi"
termux = false
[ffmpeg]                            # inline table: `use` + mise tool options, passed through to mise verbatim
windows = { use = "mise:github:GyanD/codexffmpeg", version = "9.1", asset_pattern = "ffmpeg-*-full_build.zip" }
[windows-terminal]
windows = { use = "winget:Microsoft.WindowsTerminal", lock = "ignore" }   # self-updating: never pinned, never recorded
[dotfiles]                          # a LIST is an overlay: later roots win
debian = ["dotfiles:shared/home", "dotfiles:linux/home"]
```

A source is `kind:id`; the full kind set is in `kinds.py`: `mise` (any mise tool spec after the colon), the host managers
mise drives (`winget scoop choco apt dnf zypper apk pacman aur brew brew-cask flatpak flatpak-user`), two it does not
(`pkg` for Termux, `psgallery`), and `script`, `dotfiles`. Our own keys on a source: `use`, `version`, `lock`. Everything
else on a `mise:` source is mise's tool option, validated by mise; on other kinds the allowed keys are a closed list.

**Escape hatches** (added at approval, 2026-11-23: the user asked for a way out of mise for platform-specific tools,
GitHub releases, winget-only packages and specific executables). Each rung is an existing kind; take the first that fits:

1. `mise:<name>`: a registry tool (aqua). Checksum-locked in `mise.lock`.
2. `mise:github:owner/repo` (also `gitlab:`, `forgejo:`): any release asset, chosen with `asset_pattern` or per-platform
   options. Checksum-locked [mise docs/dev-tools/backends/github.md].
3. `mise:http:<name>` with `url` (a `{{ version }}` template, or per platform under `platforms.<os>-<arch>.url`): any
   downloadable binary, script or archive. Checksum-locked; `latest` needs `version_list_url`
   [mise docs/dev-tools/backends/http.md]. mise places files; it does not run installers.
4. A host-manager kind (`winget:`, `brew-cask:`, `apt:`, ...) under one OS key: anything that needs an installer or system
   integration. Recorded in `host.lock` by its manager's pin class.
5. `script:<id>`: the full eject. `env/scripts/<id>/test` and `run` (`.ps1` or `.sh`) do anything; `test` exits 0 when
   satisfied. No lock entry: a script that wants one pins its own URL and hash.
6. A new manager: a `[kinds.*]` mise plugin (no change to our code), or a native executor in `native.py` plus one arm in
   `kinds.py`.

Platform-specific is orthogonal: any rung can sit under a single OS key, and other OSes either omit the key or say `false`.

`env/ireru.toml` (tracked) holds the repo-wide settings and nothing else: `[bootstrap]` (the two pins stage0 reads: mise and uv),
`[lock] platforms` (the mise platforms the universe lock covers, e.g. `windows-x64 linux-x64 linux-arm64 macos-arm64 android-arm64`),
`[host_lock] mode`, and optional `[kinds.*]` (community mise plugins) and `[registries.*]`.

Presets (`env/presets.toml`, v1 format kept): named group lists with `extends`. Selection (`~/.config/ireru/selection.toml`,
or a tracked `env/machines/<code>.toml` such as `env/machines/2f2ce4.toml`, open question 2):

```toml
# label = "laptop"                           # optional, for people reading git; the tool never matches on it
presets = ["workstation"]
add = ["group:3d-printing", "lazygit"]      # skip beats add beats preset
skip = ["zig", "chrome"]
# lock_mode = "exact"                        # optional per-machine override of the host-lock mode
```

`seen.toml` (local, untracked, written only by `init` and `offer`): `offered = [item ids]`. History is a separate file
from intent, so tracked intent and local history never share a writer.

The host lock, `env/host.lock` (tracked, written only by `ireru`, one line per accepted package):

```toml
version = 1
[accepted]
"apt:git@ubuntu-24.04" = "1:2.43.0-1ubuntu7.1"     # release-bound managers carry the distro release in the key
"psgallery:posh-git" = "1.1.0"
"winget:Git.Git" = "2.53.0"
"pkg:git" = "2.56.1"                                  # rolling: recorded for alignment reports, never emitted as a pin
```

mise's own lock `env/mise.lock` is mise's file and is never parsed by `ireru`.

### Where mode (a)/(b) is configured

Three places, one precedence (source > machine > repo), one pure function (`locks.decide`):

| Level | Where | Value | Why it lives there |
|---|---|---|---|
| Repo-wide default | `env/ireru.toml` `[host_lock] mode` (tracked) | `"new-installs"` = (a), `"exact"` = (b) | "all machines align" is a repo decision: one reviewed line flips every machine |
| Per machine | `lock_mode` in that machine's selection (local, or a tracked machine file) | same | a machine can be the exception (a throwaway server wants exact; an old laptop must not be moved). `ireru --mode exact apply` overrides repo and machine for one run |
| Per source | `lock = "ignore"` or `"strict"` in the catalog line | ignore: never pinned, never recorded. strict: this source is always (b) | self-updating apps (31 of the 101 v1 winget entries [mig-dev, mig-apps]) cannot be locked at all; a few packages must never move |

Not a mode, by design: **mise tools are always enforced**. `install --locked` installs exactly `env/mise.lock` on every
machine, in both modes, because those sources are immutable (aqua/github/http record URL + checksum, mise-lock.md
"Backend support") and mise installs versions side by side, so "downgrading" is moving a shim, not removing a package.

## Shape

### Files: one owner each

| Fact | File | Tracked | Writer |
|---|---|---|---|
| Source model | `env/ireru.toml`, `env/catalog/*.toml`, `env/presets.toml`, `env/scripts/<id>/{test,run}.*` | yes | the user, in a text editor; no code writes them |
| Tool versions (all OS, all items) | `env/mise.lock` | yes | mise, through `mise lock` run by `ireru lock`/`upgrade` |
| Host versions | `env/host.lock` | yes | `ireru`: first sighting in `apply`, `upgrade`, `lock --accept` |
| Machine code | `~/.config/ireru/machine.toml` | no | `init` |
| Machine selection | `~/.config/ireru/selection.toml` (or `env/machines/<code>.toml`) | no (or yes) | `init`, `use`, `skip` |
| History | `~/.config/ireru/seen.toml` | no | `init`, `offer` |
| **Compile output: machine** | `~/.config/mise/conf.d/50-ireru-generated.toml` | no | `apply`, overwritten every run |
| **Compile output: lock copy** | `~/.config/mise/mise.lock` | no | `apply`: a plain copy of `env/mise.lock`, repo to machine |
| **Compile output: universe** | `~/.cache/ireru/universe/mise.toml` (scratch, outside every checkout so no other mise config sits above it) | no | `ireru lock` |
| Dotfile deploy manifest | `~/.config/ireru/deployed.json` | no | `apply` |

### Data structures (`sketch/src/tool/`)

- `kinds.py`: `Kind` (StrEnum) plus one `match` (`info`) saying, for each kind, its **route** (tool, mise-driven package,
  native, plugin, local) and its **pin class**. Validation, routing and lock policy all read it; `assert_never` makes the
  type checker fail the build when a kind lacks an arm. No other file lists kinds (single source of truth).
- `model.py`: `Item{id, group, where: {Tag -> tuple[Source]}}`, `Source{kind, id, version, lock, opts}`, `Catalog`,
  `Preset`, `Selection`, `Seen`, `Resolved`/`Desired`. `resolve(catalog, selection, host)` and `pending(...)` are pure:
  `Host` is an argument, never read from the environment inside the model, so any OS compiles on any machine.
- `parse.py`: the only place TOML becomes the model. `parse_catalog` and `parse_selection` are pure functions over
  tomllib output and the one validator (unknown tag, unknown kind, per-kind option keys, duplicate ids, preset cycles, a
  `version` pin on a rolling source); each returns **every** problem at once.
- `host.py`: `Host{family, release}`, with `tags` from one table. `family_for` and `host_from` are the whole
  OS-detection policy and the only place that knows Termux is not `linux`. Pure, so every OS is a unit test.
- `locks.py`: `HostLock`, `Install = Pinned | Downgrade | Latest`, `Request = Install | Withheld`, `lock_key`, **`decide`**: the entire lock policy as one pure function
  (below), plus `requests_for`.
- `compile.py`: `compile_machine(Desired, Host, requests) -> Compiled` and `compile_universe(Catalog, hosts)`, rendering
  to mise TOML. `tool_decl(Source)` is the single place an item becomes a mise tool request, shared by the machine file and
  the universe file. mise matches a locked version against the tool's request (`lock --check` fails on "a request with no
  matching locked version" [D:mise-lock.md]), so the two files must agree; they cannot drift because both are derived, not synced.
  `Compiled` has no field for an `os =` filter or `state = "absent"`: the machine file cannot contain them by accident.
- `mise.py`: every mise invocation, parsed into `PkgState`, `LockChange`. `native.py`: `NativeManager` protocol with `pkg`
  and `psgallery`. `deploy.py`, `registry.py`, `loader.py` (the only module that reads or writes the user's files),
  `apply.py` (the only module that sequences effects), `cli.py` (a verb table). `tomlw.py`: the only TOML writer
  (stdlib reads TOML, cannot write it; about 30 lines), guarded by a round-trip test.

Call chain for the dominant verb `apply`: `cli.main -> apply.apply -> {model.resolve, locks.requests_for, compile, mise, native, deploy}`.
Three files deep. Dominant access patterns: "what does this host get" is one pass over selected items and one tag-ordered
dict probe each; "what is new" is one set difference over `Seen`; no index or cache is needed later.

### The compile, with real output

`ireru compile` on the sample catalog and `sample/state/selection.toml`, Windows host with Git newer than the lock and
PowerShell absent (`sample/generated/machine.windows.toml`, abridged):

```toml
# GENERATED by ireru from env/ (selection: ..., 1ff435). Do not edit: the next `ireru apply` overwrites this file.
# native (ireru runs these, not mise): psgallery:PSFzf=2.5.22, psgallery:posh-git=1.1.0, psgallery:PSReadLine=latest
# scripts: mise-shims-path, meslo-font
# dotfiles roots, in overlay order: shared/home, windows/.files/%USERPROFILE%, ...
min_version = { hard = "2026.11.12" }

[bootstrap.packages]
"winget:Git.Git" = "latest"                 # installed here at 2.55.0, lock says 2.53.0: never downgraded (mode a)
"winget:GnuPG.GnuPG" = "2.5.24"             # not installed: the accepted version
"winget:Microsoft.PowerShell" = "7.6.1"
"winget:Microsoft.OneDrive" = "latest"      # lock = "ignore"
[tools]
"aqua:LGUG2Z/komorebi" = "latest"
"github:GyanD/codexffmpeg" = { version = "9.1", asset_pattern = "ffmpeg-*-full_build.zip" }
ripgrep = "latest"
```

Same host in mode (b) (`requests.windows.exact.txt`): `winget:Git.Git -> Latest(reason='ahead-of-lock')` (installed
2.55.0 is newer than the lock and winget cannot downgrade),
`psgallery:posh-git -> Pinned('1.1.0', retry_unpinned=False)`. The Termux file has no `[bootstrap.packages]` table at all: every
host package there is `pkg:`, run natively (the `machine.termux.toml` header lists 15). The Ubuntu file pins
`apt:git = "1:2.43.0-1ubuntu7.1"` because the lock carries an entry scoped `@ubuntu-24.04`.

The universe file (`sample/generated/universe.mise.toml`) is every `mise:` source of every item for every OS family with
`os = [...]` filters, plus `[settings] lockfile_platforms`. Only `mise lock` reads it.

**Where output lives and how tracked files flow back.** The engine reads and writes **the checkout**, never a deployed
copy, and never names the repo (`host.repo_root()`: `$IRERU_HOME`, else `~/.config/ireru/home`, else `~/dotfiles`).
Three kinds of file, three rules:

1. *Tracked, written by `ireru`* (`env/host.lock`, selection of a tracked machine, `env/mise.lock` through mise): written
   straight into the checkout with an atomic replace. There is no flow-back step to forget. `apply` and `upgrade` end by
   listing changed tracked paths (`git status --porcelain env/`). Nothing is ever committed.
2. *Machine outputs* (the generated fragment, the deployed `mise.lock`): one-way, repo to machine, regenerated every
   `apply`, never read back. Copy semantics are all that is needed, so Windows needs no symlink privilege. If someone runs
   `mise use -g` or `mise upgrade` and mise rewrites those files, `status` reports `stale` (recompile and byte-compare) and
   the next `apply` overwrites them. That is stated behavior, not a surprise.
3. *Dotfile trees*: Linux, macOS, Termux use `symlink-each` (each file a link into the checkout, directories real): an edit
   IS the repo file. Windows copies (symlinks need Developer Mode [cap §6]); a copy edited on the machine is kept and listed
   as `edited` (hash recorded in `deployed.json`); copying it back into the checkout is a deliberate act, like the commit
   after it.

The round-1 hazard of linking `~/.config/mise` into the repo (`--config-dir`: stage0 had to move aside a real directory
holding `age.txt`, a secret key) **does not exist here**: `ireru` writes exactly two paths under `~/.config/mise`
(`conf.d/50-ireru-generated.toml`, `mise.lock`) and never touches `config.toml`, `age.txt` or anything else.

### The mise surface (exactly what `ireru` depends on, and why it is expected to hold)

Config written (only `compile.py` knows these):

| Surface | Why it is expected to hold |
|---|---|
| `[tools]`: key = request or inline table (`version`, `os = [...]`, backend options passed through) | Core of mise since its start; the documented first example everywhere. None of the scheduled removals in [cap "Skeptic's column"] touch it. Options are mise's own; we do not interpret them |
| `[bootstrap.packages]` with **string values only**: `"manager:id" = "latest" \| "<exact version string>"` | Experimental guards removed in 2026.7.4 [cap Sources, PR#10869]. We use the smallest form (no `os`, `env`, `names`, `state`, `adopt` keys): every host-specific choice is made before emit, so schema growth around those keys cannot hit us |
| `min_version = { hard = ... }`, `[settings] lockfile_platforms` | Documented keys [D:configuration.md:750-762, mise-lock.md] |
| File location: `~/.config/mise/conf.d/50-ireru-generated.toml`, and `~/.config/mise/mise.lock` beside it | Global `conf.d` is documented, and its fragments share the parent directory's lockfile [D:configuration.md:174-180; D:dev-tools/mise-lock.md "Which lockfile a tool uses"]. The name uses **hyphens**: from 2027.8.10 the suffix after the first dot of a fragment name selects an environment [D:configuration/environments.md "conf.d environments"] |

Commands run (only `mise.py` knows these):

| Command | Used for | Why it is expected to hold |
|---|---|---|
| `mise install --locked` (`MISE_LOCKED=1`) | tools phase | The lockfile quick start [D:dev-tools/mise-lock.md "Quick start"]; "fails instead of resolving a version when the lockfile has no matching entry" |
| `mise lock [--platform P,..] [--bump T..] [--dry-run --json] [--check]`, project scope in the universe dir | the one tracked lock; upgrade candidates; CI gate | Documented flags [D:cli/lock.md]. Compatibility is promised: "mise keeps an existing lockfile at its format version during normal updates, so collaborators on an older mise can still read it" (`--upgrade`). Platform `android-arm64` is valid [S:crates/mise-util/src/platform.rs:76-82] |
| `mise ls --global --json [--missing]`, from a neutral cwd | `status` for tools, overrides and hand installs | Old, widely used command [D:cli/ls.md]. Spike S5 for field names; a project config in the cwd shadows global requests (S5) |
| `mise bootstrap packages status --json`, `apply --yes [--dry-run]`, `upgrade --yes [manager:pkg..]` | host packages | The youngest piece and the only medium-risk one, so it is a single class (`Mise.packages_*`) and a native executor per manager is the stated fallback. The JSON shape is read from source [S:src/cli/system/status.rs:55-150]: `{manager: {available, packages: [{package, requested_version, desired_state, state, installed_version}]}}` |
| `mise exec -- cmd`, `mise --version`, `mise self-update <v> --yes` | scripts under mise PATH; pin enforcement | Old commands [D:cli/self-update.md] |
| env `MISE_LOCKED`, `MISE_TRUSTED_CONFIG_PATHS` | the above | Documented env vars [D:configuration/environment-variables.md:87] |

Deliberately **not used**: bare `mise bootstrap` (21 steps, most are not ours [D:bootstrap.md "Run order"]) and therefore its
part names (scheduled removal 2027.10.4), `--from`/`--adopt`/`--config-dir`, dotfile groups (introduced 2026.10.3; the
Windows layout is still being designed upstream [cap §6]), `[bootstrap.mise_shell_activate]` (the profile already activates
mise), env sets/`miserc`/`auto_env` (default flips 2027.6.0), tasks and hooks, `mise use`, `mise upgrade`, `lockfile_mode`
(`merge` is deprecated), `--local` on `mise ls`/`lock` (deprecated alias, removal 2027.7.0).

Evidence on churn, counted from `CHANGELOG.md` between v2026.7.4 and v2026.11.11 (about 4.5 months; a regex over scope tags,
so approximate): 95 `(lock*)` entries and about 110 entries scoped to the package managers or `system`/`packages`; the
changelog marks **4** entries `breaking` in that window (npm provenance, Java default, pkgx backend, task output style) and
**none** in the lock or bootstrap-packages scopes. Deprecations have been announced with long lead times (removal in 2027
for things deprecated in 2026), and one entry records "12 months as the default deprecation window" for agent-written changes
[CL, #14100]. I treat that as indicative, not a promise. What I did not verify: that no behavior regression slips through
(the 95 lock entries are mostly fixes; a fix can still change an edge). The hedge is structural: a pinned mise
(`[bootstrap] mise`), golden tests on both generated files, and a failing `ireru lock --check` in CI.

### The host-package lock

`locks.decide(src, pin, accepted, installed, mode)` is the whole policy:

| Condition (first match wins) | Request |
|---|---|
| `lock = "ignore"` | `Latest` |
| catalog `version = ...` (a hand pin, e.g. v1's `PSFzf 2.5.22`) | `Pinned(version)`, never recorded, never moved by `upgrade` |
| pin class `NONE` or `ROLLING` | `Latest` (recorded for reports only) |
| no accepted entry | `Latest` (first sighting; `apply` records what the manager installed) |
| `lock = "strict"` or mode `exact` | `Pinned(accepted)` even if installed differs |
| mode `new-installs`, installed | `Latest` (never moved, never downgraded) |
| mode `new-installs`, not installed | `Pinned(accepted, retry_unpinned=True)` |

Per-manager behavior (docs cited are mise's own pages for each manager):

| Manager | Pin class | Lock key | New install (a) | Exact (b) | When the pin cannot be installed |
|---|---|---|---|---|---|
| mise tools | n/a | `mise.lock` (mise's) | locked version, always | same | aqua/github/http record URL + checksum; npm/pypi version + dep graph; cargo, go, gem, dotnet, rust, gcloud (vfox): version or URL only [mise-lock.md "Backend support"; mig-dev] |
| **winget** (also scoop, choco) | PRUNABLE | `winget:<Id>` | `--version <v>` [D:winget.md] | pin; a downgrade over a newer install is Spike S9 | winget stops its batch at the first pin it cannot find, and mise's error line names it (S8). `apply` asks for that key again under its `unoffered` policy (skip: withheld, a warning; latest: row `degraded` (a) or `unsatisfiable` (b), exit 3) and reruns the batch. winget-pkgs pruned 32 of 134 versions; the vendor re-uploading a rolling URL (hash mismatch) fails the same way |
| **apt, dnf** (zypper, apk) | RELEASE_BOUND | `apt:git@ubuntu-24.04` | `name=version` / `name-version` | same-release entry only; a machine on a release with no entry installs latest and records it | same as winget. Entries age out as the repo moves; the lock is a per-release record, not a promise |
| **pacman, aur** | ROLLING | `pacman:git` | latest | latest; status says `unenforceable` | mise itself skips pins on these with a warning [pacman.md "Version pins"]; we never emit one |
| **brew, brew-cask, flatpak** | ROLLING | `brew:git` | latest | same | "bottles only for a formula's current version" [brew.md]; the `@17` in `postgresql@17` is part of the *id*, which the catalog already holds |
| **pkg** (Termux) | ROLLING | `pkg:git` | latest | same | Termux repos keep the newest build [cap §8] |
| **psgallery** | IMMUTABLE | `psgallery:PSFzf` | pinned | pinned | does not happen: published versions stay installable (Spike S11 for unlisted versions and `-Prerelease` strings) |

Plain statements: (a) and (b) differ only for PRUNABLE and RELEASE_BOUND sources, and (b) is best-effort there; for ROLLING
sources "align all machines" means reporting that versions differ, not forcing them. mise tools are the strong lock;
`psgallery` is the strong host lock; winget is a good-faith record that degrades visibly. After the migration tables are
applied the winget lock covers about 24 packages (20 stay-host + 4 unsure, below), not 101.

### The upgrade flow

`ireru upgrade` with no arguments changes nothing: tools via `mise lock --bump --dry-run --json` in the universe dir (the
documented way to see candidates [D:mise-lock.md "Updating locked versions"]); host packages via mise's own
`packages upgrade --dry-run` text, passed through. With `node git` or `--all`:

1. **mise tools**: `mise lock --bump <tools>` in the universe dir; the result is copied back to `env/mise.lock` in the
   checkout. The tail of `apply` (`install --locked`) then installs the new version. Every machine gets it on its next apply.
2. **host packages, mise-driven**: compile a fragment with these keys as `latest`, `mise bootstrap packages upgrade <keys>`,
   probe `status --json`, write each installed version to `env/host.lock`. `lock = "ignore"` sources are skipped with a note.
3. **native** (`pkg`, `psgallery`): `manager.upgrade(pkg)`, then record.
4. The working tree now holds `env/mise.lock` and `env/host.lock` diffs. The user reviews and commits. Under (a) other
   machines keep their installed host packages and pick the new version for new installs; under (b) their next `apply` moves
   them. mise itself: edit the pin; `apply` runs `mise self-update`.

`lock --accept` is the escape hatch for a version that changed outside `ireru` (an app updated itself, `winget upgrade --all`):
it records what is installed. `lock` alone never moves a host entry.

### Per-OS differences: three places

1. **stage0** (one `case` arm per OS, plus `stage0.ps1`).
2. **`host.tags_for`**: the one function that knows Termux is not Linux and which distro answers to which tags.
3. **The catalog**: tag keys on the line that needs them. (The Windows PATH problem after winget is not a per-OS branch
   anywhere else: it is one function, `host.refresh_env` with `winreg`, called between phases by the single Python process.
   That is the install.ps1 failure mode, solved without a second run.)

### Python packaging and typing

- Location: `tools/ireru/` in the dotfiles repo. `pyproject.toml`: `requires-python = ">=3.11"` (`tomllib`, `StrEnum`,
  `assert_never`), **no runtime dependencies**, a `dev` group (`mypy`, `pytest`) pinned by a committed `uv.lock`.
- Entry: `run.py` carries PEP 723 inline metadata (`requires-python`, `dependencies = []`), so
  `uv run --script tools/ireru/run.py <verb>` finds or downloads a Python and runs the code with no project environment,
  no build backend and no PyPI access at run time [U: "Scripts that declare inline metadata are automatically executed in
  environments isolated from the project"]. Launchers are one line: `exec uv run --script "$HOME/dotfiles/tools/ireru/run.py" "$@"`
  (unix) and a one-line `.cmd` (Windows).
- Type checker: **mypy `--strict`** plus `warn_unreachable` (not part of `--strict` [M command_line.rst]) and
  `redundant-expr`, `truthy-bool`, `ignore-without-code`, `possibly-undefined`, `explicit-override` (all exist [M error_code_list2.rst]).
  Why mypy over pyright: mypy ships a pure-Python wheel plus native wheels (PyPI `mypy` 2.4.1 lists `any`, `win_amd64`,
  `manylinux`, `macosx_arm64`), so it runs in the same uv environment anywhere; the PyPI `pyright` package is a wrapper that
  needs Node (`nodeenv` or `nodejs-wheel`). It runs in CI and on dev machines only; no machine needs it to *use* `ireru`.
- Discipline encoded in types: `NewType` ids (`ItemId`, `GroupId`, `PkgId`, `LockKey`, `Tag`), frozen `slots` dataclasses,
  `StrEnum` plus exhaustive `match` with `assert_never` (`kinds.info`, `compile`), `Request = Pinned | Downgrade | Latest | Withheld` (a sum type, so
  "pinned but no version" is unrepresentable), `Any` only where tomllib output enters (`model.parse_*`, `loader.py`), no `cast`, no
  `type: ignore`, no wire/dict types on any public signature.
- uv per OS:

| OS | uv comes from | Python comes from | Verified |
|---|---|---|---|
| Windows 11 | stage0: `mise exec uv@<pin>`; later the mise tool `uv` | uv: an existing managed or suitable system Python, else a download (default preference: managed, then system, then download [U python-versions.md "Adjusting Python version preferences"]) | the pin and flow are design; Spike S10 |
| Debian/Ubuntu, Fedora, Arch, macOS | same | same | Spike S10 |
| **Termux** | `pkg install uv`: termux-packages ships **uv 0.13.9** (`AUTO_UPDATE=true`, built from source with an Android patch) [T:uv] | `pkg install python`: **3.14.10** [T:python]. uv finds it as a system Python; no download is needed | recipes verified in the packages repo on 2026-11-21. Not verified: that the recipes are published to the mirrors, and that `uv run --script` runs on-device (Spike S10). I also did not verify whether an Android python-build-standalone exists; it does not matter because a system Python is installed first |

The local machine today: uv 0.5.2 (standalone) and Python 3.12.5 (pyenv-win); stage0 installs the pinned uv through mise and
leaves both alone until migration removes pyenv-win.

### Interface depth, size, red flags

Public surface: 9 verbs (`init apply status use skip offer lock upgrade compile`), three hand-edited file kinds (catalog
line, preset, selection), one mode setting with three levels, two stage0 one-liners. Behind `apply` sit: host detection,
per-host resolution, the lock policy, two compile passes, mise phases, the PATH refresh, native managers, deploy, scripts,
first-sighting records and the dirty-tracked report. A caller never learns mise's part names, lock modes, conf.d rules or
Termux's `os` string.

Estimated size when implemented (sketch is about 1,000 lines with docstrings; bodies of `mise.py`, `native.py`, `apply.py`,
`deploy.py`, `registry.py` are still stubs): **about 1.2k lines of code (1.0 to 1.5k), plus tests, plus stage0 about 100.**
Round-1 Go was about 2.9k; round-1 candidate A (no engine) about 770 but with no host lock. If smaller is required, the cut
list with its cost: registries (-50; the "accepts registries" requirement waits), deploy (-70; adopt mise dotfile groups,
accepting a young surface), native `pkg`/`psgallery` (-90; accept Lua plugins and two repos), `offer`'s interactivity (-30).

Red-flag screen: *Shallow module*: verbs are one call each; `apply` is deep. *Information leakage*: mise's config schema is
known only to `compile.py`, mise's CLI only to `mise.py`, OS detection only to `host.py`, kinds only to `kinds.py`.
*Temporal decomposition*: modules are by knowledge (model, policy, compile), not load/validate/save; `apply`'s order is
inherent and lives in one function. *Pass-through*: `cli.py` is a verb table by design, nothing else forwards. *Split
ownership*: one writer per file (table above). *Two ways to one task*: preview is `apply --dry-run`, comparison is `status`;
`use` selects, you edit a catalog file to define; mode has three levels but one function. *Importable internals*: `compile.py`
does not import `mise.py`, and nothing outside `mise.py` runs mise (grep-able; a CI lint is a good first rule).
*Hand-synced list*: the machine and universe configs both derive from `tool_decl`; kinds are one table; the stage0 pins
live only in `env/ireru.toml`. One accepted exception: the tool name appears in launchers and stage0 (a rename is a search).

## Migration

### This Windows machine (units, each ending in a check)

| Unit | Do | Check |
|---|---|---|
| M0 | Archive v1 (uncommitted today) to a local branch so the fallback engine exists in git. Commit only on the user's go-ahead | `git log archive/winstate-v1` |
| M1 | Add `env/` and `tools/ireru/` to the dotfiles repo. Run `migrate/from-winstate.py` (a throwaway, about 100 lines, fed by the two migrate tables; deleted after use per user item 7) | `ireru compile --host windows` parses; `ireru status` lists every v1 entry as mapped, merged or dropped |
| M2 | Run stage0. It installs mise 2026.11.12 to `~/.local/bin` (the winget copy, 2026.4.0, has no `bootstrap` command and stays until M4) and runs uv at the pin | `~/.local/bin/mise --version` |
| M3 | `ireru lock` (builds `env/mise.lock` for all OS families), `ireru init` (the user's presets; `debloat` only if asked, item 9), `ireru apply --dry-run`, then `apply` | installed winget rows read `installed` and are left alone ("adopt, do not reinstall"); `env/host.lock` gets first sightings |
| M4 | One-shot dedupe as a **script item** in a `migrate` group (`test`: none of the old things remain; `run`: each removal guarded by `mise which`): 12 winget twins (zoxide, ripgrep, delta, gh, jq, fzf, bat, fd, yazi, NVM, Go, Node 20), winget `jdx.mise`, pyenv-win (item 5), scoop, cargo duplicates | `where.exe rg` resolves into mise; delete the script and its group |
| M5 | Switch dotfile deploy from `bootstrap.ps1` copies to `ireru apply` (Windows: `copy`; expect `edited` rows where the repo and the machine differ). Move the profile cache steps (`oh-my-posh init`, `zoxide init`, komorebi patch) into `script` items | `ireru status` shows no `edited` |
| M6 | Delete `install.ps1`, the `Install-*` half of `utils.ps1`, the deploy half of `bootstrap.ps1`, `uninstall-bloat.ps1`, `setup/{git,remote}.ps1` (item 8, after M3 succeeds on the primary machine). PSToml and WinGet.Client (item 4) are moot: nothing parses TOML in PowerShell | grep finds no callers |
| M7 | Delete the converter and `data/migrate` | |

Mise upgrade (item 3) is M2 and `ensure_mise` afterwards. Today's duplicates: Node from three managers becomes the mise
item `node`; Python from four becomes `uv` (uv owns Python); go/gh/zig/java become `[tools]`; scoop is removed;
`Install-Winget pulumi` (the wrong id) becomes the mise tool `pulumi`.

### The v1 catalog, with the migrate tables

v1 has 214 entries: 101 winget, 55 mise, 37 appx, 15 psgallery, 6 script. The converter maps them to **163 items** (+1 new
`dotfiles` item, +1 temporary dedupe script):

| v1 entries | Rule | Items out |
|---|---|---|
| 55 `[mise]` | `any = "mise:<id>"` | 55 |
| winget, 43 "can move to mise" [mig-dev 32 + mig-apps 11] | the 12 with a confirmed twin (already `absent` in v1) merge into the existing mise item and their removal goes to M4; the other 31 become `windows = "mise:<spec>"` with `asset_pattern` where the migrate tables say a bare installer exe would otherwise be picked (AutoHotkey, HandBrake, OBS, Prism, Vial, OrcaSlicer, ...). Weak locks, flagged: dotnet 8/9, rust, gcloud (version or URL only). Unverified at runtime: R and AWS CLI via conda (kept on winget for now) | 31 new |
| winget, 31 self-updating (4 dev + 27 apps) | `winget:` with `lock = "ignore"` | 31 |
| winget, 21 stay host (17 need an installer or system integration, Process Explorer has no versioned source, 3 are bootstrap pieces) | `winget:` with the default lock. Minus `jdx.mise`, which stage0 now owns | 20 |
| winget, 4 unsure (Everything, EverythingPowerToys, obs-backgroundremoval, Kdenlive) | stay on winget until decided | 4 |
| winget, 2 drop (GnuWin32.Grep, Git.GCM) | not converted; Git for Windows already ships GCM and grep | 0 |
| 37 `[appx]` | one script item `debloat-appx` plus `patterns.txt` (37 lines); opt-in group, in no preset | 1 |
| 15 `[psgallery]` | `windows = "psgallery:<name>"`; `PSFzf`'s v1 `version` becomes a hand pin; stale ones (Terminal-Icons, PSReadLine prerelease) go to review | 15 |
| 6 `[script]` | `script:<name>` with the `test`/`run` contract unchanged (3010 = reboot); `mise-shims-path` is likely redundant now | 6 |

Check: 55 + 31 + 31 + 20 + 4 + 0 + 1 + 15 + 6 = 163; 163 + 13 merged or removed (12 twins + `jdx.mise`) + 2 dropped + 36 appx
patterns folded into one = 214. Result: **winget entries fall from 101 to 55, of which 31 are self-updating (no lock), leaving
24 that the host lock pins; the other lock-worthy host set is 15 PSGallery modules, which are immutable.** The 16 v1 group
tables become 16 catalog files unchanged (the group names, `presets.toml` and the opt-in rule for `3d-printing` and `debloat`
carry over verbatim). Then add cross-OS keys by hand to the "unified core" [repo-how A4]: git, ripgrep, fd, fzf, bat, jq,
zoxide, delta, less, neovim, rust, go, node, uv, claude-code, gh, plus zsh and tmux, mostly one `any` word each.

### Linux, macOS and Termux

`linux/bootstrap.sh`'s apt list becomes `debian = "apt:<pkg>"` lines; vendor installers become mise tools (deno, bun, rust,
node replacing `n` and the apt nodejs, yarn, `pipx:poetry` replacing the obsolete installer URL, gcloud); pyenv is dropped
(uv owns Python); oh-my-zsh and antigen become script items (which also fixes the antigen path the bootstrap never
installed); GTK themes become a `gui` script; selection replaces `is_wsl` (a WSL machine does not select the desktop
group). `termux/bootstrap.sh`'s `install_pkg` lists become `termux = "pkg:<pkg>"` lines. Dotfile trees become the `dotfiles`
item with `symlink-each`. macOS has no v1 and starts from the same catalog (the sample has `brew:` and `brew-cask:` lines).

## Synthesis decision

**Base: round-2 candidate B (catalog compiler).** The orchestrator and the cross-judge (Sonnet, `judge/cross-judge-r2.md`, B 23 / A 19) picked it independently. It matches the user's own framing, "think classic computer compiler toolchain where we just are in front of mise ... our fork does not have to keep up-to-date with mise". B writes only old, stable mise surfaces: `[tools]`, string-valued `[bootstrap.packages]`, a conf.d fragment, `install --locked`, `lock`, and `packages status|apply|upgrade`. So mise schema never ends up in the user's tracked data. A keeps the user's data in mise's vocabulary (miserc env sets, auto_env, `--config-dir`, dotfile groups, a 5-week-old override tier), and mise's dated deprecations land in those files. B is also smaller (about 1.2k lines of stdlib Python against about 2.1k in total for A) and keeps the Termux `android` trap in one function.

**Grafts from A:**

1. **Probe before pin; drop the "retry and continue" loop.** In source, mise aborts the rest of a winget batch at the first failure [S:crates/mise-system-packages/src/winget.rs:195-215], and one bad apt pin fails the whole apt batch [S:apt.rs:46-51]. So before emitting any pin that would install, `apply` probes the source: `winget show --id X --exact --version V`, `apt-cache madison`, `dnf list --showduplicates`. A version the source no longer offers is emitted as `latest` and reported `degraded` in mode (a), or `unsatisfiable` in mode (b). This settles B's S8 from source and replaces B's claim that the batch continues. New spike S12 checks the probe exit codes (A's S10).
2. **Honest mode (b) limits, from source.** apt and dnf get no downgrade flag from mise, and A's S6 (can winget install an older `--version` over a newer one) is open. Until spike S9 says otherwise, `decide` never emits a downgrade pin for apt or dnf, because one failed downgrade would sink the batch. Mode (b) on those managers means "move up to the lock, report ahead-of-lock". A real downgrade would need our own uninstall-then-install step, which is the first piece of engine and is not designed here. That is open question 10.
3. **Prune orphans on every `host.lock` write.** When an item leaves the catalog, its lock lines go in the same commit. B's lock only grew.
4. **Termux:** `UV_PYTHON_PREFERENCE=only-system` is set in stage0 and the launcher, so uv never tries to fetch an Android CPython.

**Corrections the judge found in B:**

- The host-lock set is about 26, not 24, because R and AWS CLI stay on winget.
- About half the function bodies are still stubs, so the ~1.2k-line estimate is soft (call it 1.2k to 1.6k).
- **Undisclosed conflict:** B copies `env/mise.lock` over `~/.config/mise/mise.lock`. A hand `mise use -g foo` would then lose its lock entry on the next apply, and `install --locked` would fail for `foo`. The rule: every tool a machine gets goes through the catalog (a machine-only tool is a catalog item selected only on that machine). `status` flags any tool in a hand-owned global `config.toml` as `unmanaged`, and `apply` runs `install --locked` only for tools the catalog emitted. That is spike S13: does a tool list scope `--locked` that way?

**Rejected from A:** mise-native data as the source of truth (it ties the user's files to mise's deprecation calendar); the override-tier overlay (young, and a hand `mise bootstrap` can apply stale rows); Lua plugins for `pkg`/`psgallery`; `--config-dir` linking (which brought back the `age.txt` move-aside).

**What stays B's:** the tag-keyed catalog; `locks.decide` with per-manager pin classes; the universe lock; the stable-surface list behind `mise.py`; stdlib-only Python run with `uv run --script`; `Compiled` as an IR that cannot express `os` filters or `absent`; golden-file tests.

**Gate:** spikes S1-S3 (universe lock end to end, superset lock under `--locked`, request binding) decide the lock design. The judge read all three in source, and only the superset lock is unconfirmed. No spikes run until the user approves.

## Tradeoffs accepted

- We accept ~1.2k lines of own Python (about 450 more than mise-native candidate A) in exchange for a host-package lock
  with honest per-manager semantics, a cross-OS catalog with tag fall-through, and a derived (never hand-edited) mise config.
- We accept that `[bootstrap.packages]` (young) is in the path of every host package, kept to string values, one class and a
  native-executor fallback, instead of owning every manager.
- We accept that mode (b) is best-effort for winget and apt/dnf and a report only for pacman, brew, pkg, in exchange for a
  lock that never promises what its source cannot deliver.
- We accept mise tools being enforced in both modes (they are immutable) while host packages follow the mode.
- We accept own dotfile deploy code (about 70 lines) instead of mise dotfile groups, in exchange for not depending on a
  month-old surface whose Windows layout is still being designed.
- We accept Python and uv as a prerequisite on every OS (mise installs uv in stage0; Termux takes it from `pkg`) in exchange for
  one language, stdlib TOML parsing, no compiler, no release pipeline and no per-OS binary (the Go version's unverified
  Termux binary risk disappears).
- We accept that `apply` writes `env/host.lock` (first sightings) into the working tree, so a tracked file changes without a
  command that says "lock". `status`/`apply` print it; nothing is committed.
- We accept that `ireru lock` may download every tool's archive for every platform to hash it when the release publishes no
  checksum (mise: `lock` "may download artifacts to compute checksums" [D:cli/lock.md]); it runs on a catalog edit, not per apply.
- We accept a TOML writer of our own (about 30 lines, round-trip tested) because stdlib cannot write TOML and a dependency
  would have to build on Termux.
- We accept that the generated fragment is invisible to `mise bootstrap plan` for tools [cap §10]; `mise ls`,
  `mise bootstrap packages status` and `mise doctor` do read it, so a user can inspect what we asked mise to do without us.
- Looks like an oversight, is not: no `catalog add` verb (the catalog is text you edit; `use` on an unknown id names the
  file); no `remove`/`unapply` for host packages (deselecting never uninstalls; removal is the one-shot script pattern);
  no winget "unmanaged" report (v1 had one; `mise` offers no equivalent and it is not a requirement); no `[retire]` concept
  (it existed in round-1 B to order removals; here removals are a migration script).

## Alternatives considered

1. **mise-native modules and env selection, no compiler (round-1 candidate A).** Smallest own code (about 770 lines), the
   user learns mise's model. Lost on this round's binding input: it has no host-package lock, and selection is spread over
   `miserc.local.toml`, `config.local.toml` and `disable_tools`, with package-skip and `ignored_config_paths` unverified.
   It exposes all of mise's vocabulary, including three scheduled migrations (env_conf_d, auto_env, part names), and hides
   nothing the user does not then have to learn.
2. **The round-1 Go compiler.** Same idea, ~2.9k lines, a second repo, a release pipeline, and a Termux binary reaching the
   device through mise's `github:` backend (unverified). Typed Python run from source removes the pipeline and the binary risk
   and is smaller. Kept from it: host tags, `Pending`, the universe lock, intent/history split. Dropped: `[retire]` and
   `after`, the elevation batch, accepted-version probe-then-pin (replaced by `decide`, with a per-manager truth table).
3. **Commit the generated per-group mise config.** Gives mise-native selection and per-env locks. Lost: two tracked
   representations of one list, and the machine's lock would hold only active groups.
4. **Own executors for every host manager** (v1's providers in Python). Maximum control, and the lock logic would be trivial.
   Lost: it is exactly the reinvention the user named, about 30 to 60 lines per manager times seven, with sudo, apt sources and
   winget flags all ours. mise does them; the native `Manager` seam stays available per manager if mise's surface breaks.
5. **Lua plugins for `pkg` and `psgallery`** (both round-1 candidates). A second language, two more repos, a young plugin
   API, and plugin packages run after tools (step 17) so `pwsh` is only visible on a second run. Native Python managers are
   typed, tested, sequenced by us, and about 30 lines each. Community providers can still be mise plugins (`[kinds.*]`).
6. **Link `~/.config/mise` into the repo (`bootstrap --config-dir`)** so mise writes lock and config straight into the
   checkout. Lost: it ties us to `bootstrap` flags, needs the existing directory moved aside (it holds `age.txt`), and a
   junction/symlink difference per OS. A one-way copy plus writes into the checkout by `ireru` is simpler and OS-uniform.
7. **A per-machine lock** (`mise lock --global` on each machine). Lost: machines diverge, merges conflict, and a tool selected
   later has no entry. The universe lock costs one derived config and spike S1 to S3.
8. **Pin written back into mise config** (`packages use pkg@ver`) as the host lock. Lost: it mixes the request and the lock,
   makes `apply` downgrade newer installs, and cannot represent `ignore` or release scoping.
9. **Other shapes for the typing and runtime.** pyright (needs Node); pydantic or msgspec (native wheels that do not build
   on Termux); compiled Python (PyInstaller: per-OS artifacts again); a virtualenv per checkout (a sync step and a PyPI
   dependency for nothing, since there are no runtime dependencies).
10. **A fork of mise** with host locks added. Rejected by the user; also it would need to track mise releases forever.

## History before this design

Folded in from the untracked decision log (`.audit/package-registry.tsv`, deleted 2026-11-30 under the no-decision-logs
rule). User decisions in this section are the agent's paraphrases as logged, not quotes; where a quote exists elsewhere in
this file, the quote governs.

- **Inventory (2026-11-20).** winget 134 installed (about 45 intended), mise about 50 versions, scoop 7 stale, cargo 15,
  PSGallery 17, plus pyenv-win and nvm. Duplicates: node x3, python x4, go x2, zig x2. 84 winget upgrades were pending;
  PSFzf is pinned at 2.5.22 on purpose.
- **v1, the PowerShell engine "winstate" (`ws`), 2026-11-20.** A catalog plus provider processes over a pipe protocol,
  built by two worktree agents, merged on branch `winstate` (the branch now named `ireru`), checkpointed in `f7efffa`
  under `windows/winstate/`. Two review and fix rounds took Pester to 168/0. It was never run against the real machine.
  Left open in v1 and dropped with it: provider test requests that differ from the engine's (case, extra keys), and stage0
  running against an older clone. The v1 lesson carried forward: its catalog marked winget copies of mise-moved tools
  `absent`, so a first apply would have uninstalled node, go and gh before mise declared them. M4 (the guarded dedupe
  script) is the answer here.
- **User decisions, 2026-11-21.** Own engine stays, and mise bootstrap may take over part of it. Yes to the mise upgrade,
  the PowerShell modules, removing pyenv-win (deferred to the first apply, because pyenv-win is the live Python), deleting
  `install.ps1` after the first successful apply, and debloat as opt-in. Rename the tool and make it cross-platform
  (Windows, Linux apt, Termux). Catalog review later.
- **Round 1 (2026-11-21).** Base A (mise-native) over B (a Go compiler). The user then asked for host-package locks and
  typed Python, and rejected upstreaming to mise in favour of a front-end before mise. That led to round 2, this design.
- **Environment blockers.** The auto-mode safety classifier denied running a downloaded mise binary (v2026.11.10, sha256
  matched), the mise upgrade, and installing the PSToml and WinGet.Client modules. These were handed to the user, not
  worked around. The local mise is still 2026.4.0.
- **Implementation rounds (2026-11-23 to 11-24).** Rounds R1 to R8 and the cleanup round are reconciled in the next
  sections. Each round had a fresh Opus correctness review and a fresh Sonnet quality review, except the final cleanup
  round (docs, tidy-ups and two tested small fixes), which was not separately reviewed.

## Approval and resolved questions (2026-11-23)

The user approved this design: "Approved. We just need a way to eject out of mise (or have some tools that are platform
specific or otherwise cannot be easily managed by mise). I assume mise does arbitrary providers (so maybe its just writing
that). But stuff like github releases. or winget only packages. or specific executables, et cetera." Resolution: the
**Escape hatches** ladder under the catalog section; no new kind.

The user's answers to the approval checkpoint, verbatim (the numbers are the checkpoint's, not this file's open questions):

> "2. Every tool on most machine installs should be managed by this tool instead. Hand installs may be allowed but still
> flagged on occasion. Just because if we ever lose our machine (ie. accident, anything) then we can reproduce it as much as
> possible without the risks of these "hand installs". 3. I prefer our own dotfile deploy, tbd. 4. Yes thats fine for now.
> 5. Yes sure. Just don't build us into a corner."

The checkpoint questions those answer: 2 = all tools go through the catalog, no hand `mise use -g`; 3 = own dotfile deploy
or mise dotfile groups; 4 = `tools/ireru/` in the dotfiles repo, splittable later; 5 = mode (b) on apt/dnf means "upgrade
to the lock, report anything ahead", with no downgrade executor.

Consequences (agent interpretation; the quote above governs where they differ):

- **Hand installs are allowed, never broken, and flagged.** `apply` never uninstalls or fails on a tool it did not emit;
  `install --locked` covers catalog tools only (S13). A hand tool's mise lock entry may be overwritten by the deployed
  universe lock; it still installs unlocked, which is the "risk" the user names. `status` lists hand installs as
  `unmanaged`. This reverses open question 9: the unmanaged report returns, for mise globals and for each host manager's
  explicitly installed set, compared against the catalog, with the comparison a pure function.
- **Dotfile deploy:** our own, behind the `dotfiles` kind, so swapping to mise dotfile groups later touches one route.
- **Mode (b) without a corner:** `locks.decide` can express "needs a downgrade". Each manager has a capability
  `can_downgrade` (false for apt and dnf now; winget unknown until S9) that turns that outcome into `ahead-of-lock` in
  `status`. The `host.lock` format records the exact accepted version either way, so adding a downgrade executor later
  flips one capability and adds an executor, with no format or policy change.

## Implementation reconciliation

Phase D, pure core (2026-11-23), at `tools/ireru/` (`src/ireru/`, `tests/`, fixtures copied from `sample/` to
`tests/fixtures/`). `design/` stays the archive; only this section changed. Two passes: the first build, then a fix
pass after two independent reviews. Checks after the fix pass: `mypy --strict` with the pyproject config (23 files, no
issues) and pytest (52 passed, 1 skipped: the POSIX file-mode test, skipped on Windows), both run as
`uv run --no-project --with mypy --with pytest ...` under mypy 2.4.1 and Python 3.12.7. **Every entry below is pending
user acceptance.** The reviewers' verdicts are not acceptance.

First pass, with the reviewers' verdict on each:

1. **`KindInfo.can_downgrade`** (kinds.py), False for every kind. Kept. The RELEASE_BOUND arm is now split so apt
   and dnf (no downgrade flag in mise) stand apart from zypper and apk (unverified). The cross-judge read mise source
   passing an allow-downgrade flag for choco and zypper, so those two are the first candidates to flip.
2. **`Request = Pinned | Downgrade | Latest`**, and `Latest.reason` gains `ahead-of-lock` and `unoffered`. Kept;
   `status` will show the reason.
3. **`decide` applies the downgrade rule to the lock entry and to a hand pin.** Kept, reworked by F1: it now fails
   closed, and its signature is `decide(pkg, accepted, installed, mode)`.
4. **`Probe(installed, newer)`.** Replaced by F1.
5. **`probe_before_pin`**: a gone version becomes `Latest("unoffered")` plus `degraded` or `unsatisfiable`, in both
   modes. Replaced by R3: that is now the `unoffered = "latest"` outcome, and the default is `skip`.
6. **`prune_orphans` on every `host.lock` write.** Kept, reworked by F7: it also drops ignored and hand-pinned
   sources, and the writer moved to loader.py as `write_host_lock(path, lock, catalog)`.
7. **`model.unmanaged(desired, found)`**, compared with this machine's selection. Kept; it now folds case per kind.
8. **host.py** (`host_from`, derived universe hosts, `repo_root`, `state_dir`). Reworked by F3.
9. **loader.py** (`write_atomic`, `selection_path`, `load_catalog` without `registry_dirs`, `model.ref_text`). Kept;
   extended by F2 and F6.
10. **apply.py** (`Context` without `mise`, `load_context`, `compile_text` with no probe, the label rule). Kept,
    reworked by F2 and F9.
11. **Validator fixes** (a bad `lock =` is collected; list `version` only on `mise`). Kept; extended by F5.
12. **`tomlw.TomlValue` uses `Sequence` and `Mapping`.** Kept.
13. **cli.py** (`--host` choices from `universe_hosts`). Kept, reworked by F10.
14. **Golden change**: in `requests.windows.exact.txt`, `winget:Git.Git` is `Latest(reason='ahead-of-lock')`, not a
    downgrade pin. Kept. The sentence in "The compile, with real output" that called it a downgrade request is
    fixed (third pass, R5).
15. **Fixture `host.lock` is the writer's output** (blank line after the header, codepoint order). Kept; F12 guards its
    line endings.
16. **Termux `UV_PYTHON_PREFERENCE=only-system`** lives in the launcher and stage0, not in code. Kept; the launcher
    lines in `run.py` now use `$HOME/dotfiles` as the packaging section says. `bootstrap/stage0.sh` still lacks it.
17. **No `uv.lock`.** Kept; the pyproject comment no longer claims one.

Fix pass, new deviations:

- **F1. Fail-closed ordering.** `locks.Order` is OLDER, SAME, NEWER or UNKNOWN. Each probed package is
  `Installed(version, vs)`, where `vs` orders that version against another by its manager's rules. `_enforce` pins
  over an installed package only when it equals the target or is proven OLDER or SAME. NEWER and UNKNOWN (winget's
  "Unknown", "> 1.0") give `Downgrade` when the manager can, else `ahead-of-lock`; never `Pinned`.
  `locks.installed_on(desired, host, rows, order)` is the pure probe constructor. It takes unscoped rows (mise's
  `manager:package`, native's bare names) and keys each through `lock_key`, so it adds the release scope and folds
  case where the manager ignores it (`KindInfo.case_insensitive_ids`: winget, scoop, choco, psgallery). The manager
  order itself, `ManagerOrder`, is the remaining I/O seam. `FRESH` is gone; no probe is `{}`.
- **F2. No selection file means nothing is selected.** This is the smallest default. `compile` on a fresh home prints
  only the header and `min_version`, and `init` gets past context loading. Selections are validated against the
  catalog: an unknown preset, item, group or `lock_mode` is a collected `CatalogError`, and so is a missing or
  malformed `[bootstrap]`, `[lock]`, `[host_lock]`, `[kinds.*]` or `[registries.*]` in ireru.toml. R1 turns the
  unknown preset, item and group cases into warnings.
- **F3. `Host(name, family, release)`.** One table in host.py maps each `Family` to its tags, and `KNOWN_TAGS` and
  `universe_hosts` derive from it. The universe now includes `debian` and generic `linux`, so an item reachable only
  from plain Debian or from Alpine or openSUSE gets locked. compile.py alone maps a family to mise's `os` word
  (`mise_os`), and `_ALL_OS` derives from it. host.py does no I/O: detection moved into `apply.load_context`, the
  `refresh_env` stub into apply.py, and `repo_root` and `state_dir` into loader.py.
- **F4. Release scoping is generic**: `<ID>-<VERSION_ID>`, else `<ID>-<VERSION_CODENAME>` (Debian testing and sid),
  else no release. Any Linux family gets one, so zypper (openSUSE) and apk (Alpine) entries are scoped like apt.
  R2 narrows Alpine to major.minor and drops Tumbleweed.
- **F5. `Source = Tool | Package | Script | Dotfiles`.** Each variant's `version` has its exact type: a tool request,
  a hand pin, or nothing. `Package` carries its resolved `KindInfo`, so plugin pins are no longer threaded through
  `requests_for`, compile or prune. `Route.LOCAL` splits into `SCRIPT` and `DOTFILES`, so parsing dispatches on the
  route and only kinds.py lists every kind. `KindInfo` gains `opts` (allowed option keys) and
  `takes_version_list`/`takes_hand_pin`, and `plugin_info(pin)` gives plugin kinds the same validation. New
  rejections, each collected: `os` on a `mise:` source, `version` on script and dotfiles, `lock` on anything but a host
  package, a `[kinds.X]` that shadows a built-in kind, and a plugin with pin `none`. Dotfiles options parse once into
  typed fields (`DeployMode`).
- **F6.** `write_atomic` keeps an existing file's mode, and a new file gets 0644. `write_selection` says it rewrites
  the whole file and drops comments; it no longer claims hand edits are kept.
- **F7.** `record_first_seen(lock, desired, host, installed)` skips ignored and hand-pinned packages itself.
  `prune_orphans` drops their entries. `requests_for` raises `CatalogError` when two items share one host source with
  different `lock` or `version`.
- **F8.** The default deploy mode is resolved in compile (copy on Windows, symlink-each elsewhere). deploy.py loses
  `default_mode` and its `host` parameter.
- **F9.** apply.py loses `Row`, `RowState` and `Report`, which nothing used yet. Verbs return `Exit`, and
  `effective_mode` is inlined (`--mode`, then the selection, then ireru.toml).
- **F10.** cli.py is a verb table. `compile` writes UTF-8 bytes, so a Windows pipe gets LF; a subprocess test runs the
  real `run.py` to prove it.
- **F11. Golden change.** The goldens now come from `compile.fragment`, the same pipeline `compile` uses. The ubuntu
  and termux headers name the selection's machine (`laptop`), where the hand-supplied labels said `server` and
  `phone`. The Windows probe rows are unscoped and lower-case (`git.git`) to exercise `installed_on`.
- **F12.** `tools/ireru/.gitattributes` sets `eol=lf` for `tests/fixtures/**` and `sample/env/host.lock`.
- **F13.** `native.MANAGERS` derives from each manager's own kind. Module docstrings were shortened, and design
  history and source citations left the code; they live here.

Contradictory or underspecified (decisions for the user):

- **Graft 1 in mode (b). Resolved by R3.** The user: "3. Skip the package (and prompt for a resolution, we need to
  fix the lock is what this indicates)." Which modes: "1. Depends." Where the prompt happens: "2. Only when we are
  running interactively (otherwise it should just flag as a warning)." What it depends on: "Per-source setting".
- **Version order per manager.** mise's status JSON gives no direction for `version_mismatch`. `ManagerOrder` needs an
  implementation per manager (dpkg `--compare-versions`, rpm, winget). Until then, F1 makes every unordered case
  `ahead-of-lock`.
- **psgallery downgrades.** PSResourceGet installs versions side by side, so `can_downgrade` stays False.
- **choco and zypper** could have `can_downgrade` True, per the judge's source reading.
- **Unmanaged mise tools match exactly. Answered, no code.** A shorthand (`ripgrep`) and a full spec
  (`aqua:BurntSushi/ripgrep`) still differ. The user: "4. Yes, but eventually we'll want a mechanism to reconcile or
  map to prevent false positives (but also it would depend, because it may be possible someone to hand install a
  completely different version than the managed one, ie. 2 or more instlalation problem)." Open question 10.
- **`compile` does not probe**, so `status`'s `stale` check must recompile with the real probe.
- **Universe hosts have no release**, so `compile --host ubuntu` emits apt packages as `latest`.
- **A `skip` naming an item removed from the catalog is now an error. Resolved by R1.** The user: "1. Warn."
- **The POSIX file-mode test has not run anywhere.** Windows skips it, and the local WSL has only Python 3.10.

Third pass (2026-11-23): the user's answers to the fix pass's four questions. Checks after it: `mypy --strict` (25
files, no issues) and pytest (67 passed, 1 skipped: the same POSIX file-mode test), run the same way. **Every entry
below is pending user acceptance.**

- **R1. A stale selection name warns.** The user: "1. Warn." `parse_selection` returns the selection and its
  warnings. A preset, item or group that `presets`, `add` or `skip` names and the catalog lacks is one warning, and the
  parsed selection drops it, so resolution never sees it. `Context.warnings` carries them, and `cli.main` prints each to
  stderr as `warning: ...` before any verb runs. So `compile`, `status`, `use` and `skip` all run (reviewer N1). A
  malformed list, a bad `lock_mode` or `machine`, and every ireru.toml problem stay collected `CatalogError`s.
  Judgment call: because the parsed selection drops the name, the next `use`, `skip` or `init` rewrite removes it from
  the file, on a run that prints the warning. The alternative keeps the name in the file until the user deletes it,
  at the cost of resolution code that tolerates names the catalog lacks.
- **R2. Release keys (reviewer N2).** `release_for` keys Alpine by the major.minor of `VERSION_ID` (`alpine-3.20`)
  and gives openSUSE Tumbleweed no release. Alpine was read from a primary artifact on this machine: the
  `docker-desktop` WSL distro is Alpine, and its `alpine-release` 3.23.3-r0 package owns `/usr/lib/os-release`, which
  says `ID=alpine`, `VERSION_ID=3.23.3` and `PRETTY_NAME="Alpine Linux v3.23"`. Its `/etc/apk/repositories` points at
  `https://dl-cdn.alpinelinux.org/alpine/v3.23/main`. One repository serves every 3.23.x point release, so the key is
  `alpine-3.23`. os-release(5), read from the Ubuntu WSL distro, says vendors "may choose not to provide version
  information, for example to accommodate for rolling releases". **Not verified:** the Tumbleweed values. The code
  matches `ID=opensuse-tumbleweed` and ignores any `VERSION_ID` it has, on the belief that it is a snapshot date. Neither
  the ID string nor that format was read from an openSUSE source in this pass: there was no network and no openSUSE
  system. How Alpine edge reports `VERSION_ID` is also unverified.
- **R3. A locked version the source no longer offers.** This replaces graft 1 and fix-pass item 5. The user's words
  are under "Contradictory or underspecified". Orchestrator choices, pending user acceptance: the key is
  `unoffered = "skip" | "latest"` on a host-package source. The repo default is `env/ireru.toml` `[host_lock] unoffered`,
  and it defaults to `"skip"` (from "Skip the package"). There is no per-machine level. A skip is a warning, not a
  failing exit. What is built:
  - `model.Unoffered`, `Package.unoffered` (None means the repo default) and `IreruConfig.unoffered`. `unoffered` on a
    tool, script or dotfiles source is a collected `CatalogError`, as F5 does for `lock`. So is an unknown value in the
    catalog or in ireru.toml. Two items that give one key different `unoffered` values are refused, like `lock`.
  - `locks.unoffered_policies(desired, host, default)` feeds a new fourth argument of `probe_before_pin`. Under `skip`, a
    gone version becomes `Withheld(key, gone)`, a new `Request` variant with no `Shortfall`. Under `latest` it becomes
    `Latest("unoffered")` plus `degraded` or `unsatisfiable`, as before. F1's fail-closed rules are unchanged:
    `probe_before_pin` only rewrites what `decide` returned.
  - `compile_machine` emits nothing for a withheld package. `Request = Install | Withheld`, and `NativeReq` and the
    renderer take only `Install`.
  - `locks.Resolution = AcceptLatest | PickVersion | DropPin | Warn`, and the seam
    `locks.Resolve = Callable[[Withheld], Resolution]`. `apply.unattended`, the resolver off a TTY, returns `Warn`. The
    prompt and the code that applies a resolution are not built, because `apply.apply` is still a stub. For a hand pin,
    `PickVersion` and `DropPin` would mean editing the catalog's `version`, which `ireru` never writes. That is open.
  - The fixture `ireru.toml` documents `unoffered = "skip"`. The "Where mode (a)/(b) is configured" table and the last
    column of the per-manager table predate R3 and still say a gone version installs latest.
- **R4. Machine identity.** **Superseded by R8**, except the keyed derivation and the OS reads, which R8 keeps. This
  resolved the identity half of open question 2. The user approved a `<name>-<6 hex>` identity: a name chosen at
  `ireru init`, plus 6 hex characters of a hash of the OS machine ID under a fixed tool-specific key, "so the raw ID never
  lands in the repo". "Where there's no OS ID, `init` generates a random ID once and saves it in local state." What
  stays in force:
  - `identity.derive` is the first 6 hex characters of HMAC-SHA256 over the machine ID, keyed with the constant
    `b"ireru/machine-identity/v1"`. That key must never change. (It was `b"tool/machine-identity/v1"` until the rename
    to `ireru` on 2026-11-30, before any real machine ran `init`; the fixture codes were regenerated then.)
    machine-id(5), read from the Ubuntu WSL distro, calls the
    ID "confidential" and says it "must not be exposed in untrusted environments". It says to hash it "with a
    cryptographic, keyed hash function, using a fixed, application-specific key".
  - `loader.os_machine_id(termux=)` reads the Windows `HKLM\SOFTWARE\Microsoft\Cryptography` `MachineGuid` with
    `winreg` in the 64-bit view, Linux `/etc/machine-id`, and macOS `IOPlatformUUID` from
    `ioreg -rd1 -c IOPlatformExpertDevice`. On Termux, and anywhere without an ID, it returns None.
  - Hostname identity is gone. `Host` has no `name`, and universe hosts go by `family`. `load_context` reads the code
    from `machine.toml`.
  - Before `init` there is no code, so only the local selection is read, and a fresh home's generated header says
    `(selection: )`. `load_context` does not re-check the stored code against the OS ID, so a copied state dir carries
    its code to another machine.
  - Verified on this Windows machine by a scratch script that printed only shapes, never the value: `MachineGuid`
    reads in the default and 64-bit views, is absent from the 32-bit view, and `os_machine_id` returns a GUID-shaped
    string. **Not run anywhere:** the macOS `ioreg` path, the Linux `/etc/machine-id` path, and the Termux path on a
    device. The tests cover the random-ID path with the OS read stubbed.
  - Superseded by R8: names and their rules, the name conflict check, `ireru init <name> [--reclaim]`, `random_id` in
    `machine.toml`, the `<identity name>.toml` tracked file and the R4 fixtures.
- **R5.** The stale mode (b) sentence in "The compile, with real output" (item 14) now names
  `Latest(reason='ahead-of-lock')`. It is the one edit outside this section and "Open questions and risks".

Fix round 2 (2026-11-23): the user's answers to the round 2 approval doc, and the approved bug fixes and cleanup.
Checks after it: `mypy --strict` (24 files, no issues) and pytest (75 passed, 1 skipped: the same POSIX file-mode
test), both run as `uv run --no-project --with mypy --with pytest ...`. **Every entry below is pending user
acceptance.** Outside this section only open question 2 changed. The file table in "Files: one owner each" and the
paragraph before "Where mode (a)/(b) is configured" said `env/machines/<name>.toml` until R7 changed them to
`<name>-<6hex>.toml`, and R8 to `<code>.toml`. R4's bullets keep the R4 name.

- **R6. Fix round 2.**
  - **Same-name machines (decision 1).** Superseded by R8, with its `--reclaim` rename, its judgment calls and its
    pre-R4 file handling.
  - **Stale selection names are kept (decision 2).** The user: "Keep the entry in the file and ignore it until the
    package comes back. The warning says "ignored, kept"." This replaces R1's judgment call. `Selection.stale` holds
    each name the catalog lacks, with its key (`presets`, `add` or `skip`), as written. Resolution never sees it.
    `write_selection` puts it back in its list, sorted with the rest, so every rewrite keeps it. The warning ends
    `; ignored, kept`.
  - **Machine names (decision 3).** Superseded by R8: there are no names.
  - **Decision 4.** "Defer until the code that writes selections exists." Nothing is built.
  - **Decision 5 and the cleanup.** The user: "Delete the unused "pick a version" and "drop the pin" options now.
    Design the prompt when the interactive install flow is built. Default stays "skip and warn"." Deleted:
    `locks.Resolution`, `AcceptLatest`, `PickVersion`, `DropPin`, `Warn`, `Resolve`, and `apply.unattended` with its
    test. `Withheld` loses `key`, because the request map is keyed already. The `apply` docstring no longer describes
    unbuilt steps. Before `init`, a selection's `machine` is None, not an empty string.
  - **Bug fixes.**
    - Mixed `unoffered`. `requests_for` takes the repo default and compares `unoffered or default`. An item with
      `unoffered = "skip"` beside one that omits it no longer conflicts when the default is `skip`. `fragment`
      passes `cfg.unoffered` through.
    - A broken machine.toml. `load_context(read_code=False)` leaves it unread for `init`, and `init` warns and
      replaces a file that does not parse. Every other verb still refuses it. **Accepted** (round 3): "a broken local
      machine file is replaced with a warning". Under R8 the code changes, so the user copies the tracked file to the
      new code.
    - Machine-ID reads. An `OSError` from winreg or from starting ioreg, or ioreg exiting non-zero, gives None, and
      `init` falls back to a random code.
    - Linux machine ID. `/etc/machine-id`, then `/var/lib/dbus/machine-id`. An empty file or `uninitialized`
      (machine-id(5): early boot) is skipped.
    - A non-table `[host_lock]` or `[bootstrap]`. Each table is read once, so its error is reported once.
    - Alpine edge. A `VERSION_ID` with `_` (`3.22.0_alpha20250108`) gives no release, as Tumbleweed does. Judgment
      call: any `_` suffix counts as edge, which also covers `_rc`. **Not verified** on a real edge install.
      **Accepted** (round 3): "any `_` in an Alpine version means edge".
    - New tests: Termux through the real `os_machine_id`, where a second `init` keeps the code, and the Linux
      read with stubbed paths.
  - **Not run anywhere:** the macOS and Linux reads on real systems. The tests patch `sys.platform`, `subprocess.run`
    and the Linux paths.

Fix round 3 (2026-11-23): the user's answers to the round 3 approval doc, and the approved fixes and tidy-ups. Checks
after it: `mypy --strict` (24 files, no issues) and pytest (83 passed, 1 skipped: the same POSIX file-mode test), run
the same way. **Every entry below is pending user acceptance**, except the items the user approved by name, which R6
now marks **Accepted**. Outside this section, the selection paragraph before "Where mode (a)/(b) is configured" and
the "Files: one owner each" table said `env/machines/<name>-<6hex>.toml` until R8 changed it to `<code>.toml`.

- **R7. Fix round 3.** Decisions 1 and 2, the stable-identity, crash-safe-reclaim and renamed-machine fixes, the
  `reclaim_target` and `machine_files` tidy-ups, every judgment call and the open gap are **superseded by R8**.
  - **The hint (decision 1).** Superseded by R8.
  - **Bare `--reclaim` confirms (decision 2).** Superseded by R8, with the prompt.
  - **Decision 3.** The six R6 items the user approved as a batch are marked **Accepted** where R6 lists them.
  - **Decision 4.** `Withheld.gone` is kept: the future "skipped X: locked V no longer offered" warning needs it.
  - **Fixes.**
    - Stable identity, crash-safe reclaim, a renamed machine. Superseded by R8: the stored code always wins, and
      there is no reclaim.
    - Linux read errors. A machine-id file that cannot be read (`OSError`) or is not ASCII is skipped like a missing
      one: the D-Bus copy is tried next, then None, and `init` falls back to a random code.
    - Success-path tests: the macOS `ioreg` parse with fake output, and the Windows `MachineGuid` read through a fake
      `winreg` module in the 64-bit view. Both run on every OS.
  - **Tidy-ups, no behaviour change.** The `status`, `lock`, `upgrade`, `refresh_env` and `init` docstrings are one
    contract line plus "Not built yet". `locks._unoffered` is the one place a package's policy falls back to the repo
    default. `selection_path` returns early.
  - Not done: the macOS and Linux reads are still unrun on real systems.

Fix round 4 (2026-11-24): a simpler identity, and the approved tidy-ups. Checks after it: `mypy --strict` (25 files,
no issues) and pytest (75 passed, 1 skipped: the same POSIX file-mode test), run the same way. **Every entry below is
pending user acceptance**, except the quoted approvals. Outside this section, the selection paragraph and example
before "Where mode (a)/(b) is configured", the "Files: one owner each" table and open question 2 changed.

- **R8. Simpler identity.** The user approved, verbatim: "Drop names and reclaim, and almost all of that code and
  every round 4 item goes with them." What stays: "Each machine has a 6-hex code derived from its OS machine ID, or a
  stored random code where the OS gives none. The stored code always wins." "Its tracked file is
  `env/machines/<code>.toml`, e.g. `env/machines/2f2ce4.toml`." "`ireru init` takes no arguments and prints "this
  machine is 2f2ce4"." What goes: "Machine names and their rules, `--reclaim`, the y/N prompt, the same-name hint, the
  rename code and the file search." "Round 4's prompt and reclaim fixes become moot. Only the tidy-ups stay: the
  Windows test fake, the side-effecting filter, the stale design paragraph, and the `model.py` split." "After an OS
  reinstall the code changes. To keep the old selection, copy the file yourself: `cp env/machines/2f2ce4.toml
  env/machines/1ff435.toml`, then commit." Also approved: "Allow `label = "desktop"` inside the file, for humans
  reading git only. The tool never matches on it." This supersedes the earlier "reclaim renames" approval (R6) and the
  "find by code" approval. Identity is now frozen. What is built:
  - `identity.py` is `MachineCode`, `derive(machine_id)` and `parse_code(text)`. The key and the HMAC-SHA256 are R4's,
    so a machine keeps the hex it had: `desktop-2f2ce4` is now `2f2ce4`. Deleted: `MachineName`, `Identity`,
    `parse_name` and `parse_identity`.
  - `~/.config/ireru/machine.toml` holds `code` and nothing else. `ireru init` keeps a stored code and does not read the
    OS ID. With no stored code, it derives one from the OS ID, or stores `secrets.token_hex(3)` where the OS gives
    none. It prints `this machine is <code>` to stdout, then reaches the old stub. A broken machine.toml is still
    replaced with a warning, so `load_context(read_code=False)` stays.
  - `loader.machine_path(env_dir, code)` is `env/machines/<code>.toml`, and `selection_path` takes the code.
    `load_machine_code` and `write_machine_code` replace `MachineState`. Deleted: `machine_files`, `rename_machine`,
    `apply.reclaim_target`, the `init <name>` argument, `--reclaim`, the prompt with its `interactive` plumbing, and
    the hint.
  - `label` is an optional string in a selection file. `parse_selection` validates it (a non-string is a collected
    `CatalogError`), `write_selection` writes it back, and nothing else reads it.
  - The fixture is `env/machines/2f2ce4.toml`, with `label = "desktop"`. The three machine goldens changed only in
    their header line, from `laptop-1ff435` to `1ff435`.
  - Tidy-ups, no behaviour change. The Windows "no ID" test uses the fake `winreg` with an `OpenKey` that raises
    `OSError`, so it runs on every OS. `parse_selection` sorts kept and stale names with a local `kept(key)` and builds the
    warnings from `stale`, replacing `triage`. The parsing half of `model.py` (`_Bad`, `parse_ref`, `ref_text`,
    `parse_source`, `parse_catalog`, `parse_selection`) moved unchanged to `parse.py`. model.py is now 278 lines and
    parse.py 254.
  - Judgment calls:
    - A selection file has no `machine` key. `Selection.machine` is the code from machine.toml, and the generated
      header names it, as in `(selection: personal +3d-printing, 2f2ce4)`. A `machine` key in the file would go stale
      after the approved `cp`: `1ff435.toml` would name `2f2ce4`. An old file's `machine` key is ignored like any
      other unknown key, and the next rewrite drops it.
    - The random code is 3 random bytes, stored as the code. `random_id` is gone: the stored code always wins, so
      nothing would read it again.
    - `locks.unoffered_policies` is kept. It has no caller in `src`, but neither has `probe_before_pin`, whose fourth
      argument it builds (R3). Both wait for the install step.
  - Cleanup after review, in the same round:
    - `Selection.machine`, `load_selection` and `parse_selection` take `MachineCode | None`, not `str | None`.
    - `load_context(claimed=)` is `read_code=`.
    - A stored code that is not a code (any verb but `init`) fails with the path of `machine.toml` and "Run `ireru init`
      to replace it.", instead of the bare "not a machine code".
    - `tomlw` escapes U+007F, which JSON leaves raw and TOML forbids, so a written file always loads again.
  - Open, for the `init` picker: today `init` loads with `read_code=False`, so `ctx.selection` is always the local
    `~/.config/ireru/selection.toml`, even when `env/machines/<code>.toml` exists. When the picker is built, it must work
    out the selection path again (`selection_path`) once the code is known, before it reads or writes a selection.
  - Not done: the macOS and Linux reads are still unrun on real systems.

## Engine build (2026-11-30)

`mise.py` and the verbs `apply`, `status`, `lock` and `upgrade` are built on branch `ireru-engine`. Where the build
departs from the sections above, this section wins.

- **Spike fixes.** A version list with options renders as one inline table per version (S1 defect 1). `parse_catalog`
  refuses a `github:` or `http:` tool under a key that more than one mise OS reaches (`any`, `unix`; `linux` is one OS),
  because `mise lock` gives such a tool one asset for every platform (S1 defect 2). Scripts run in catalog order;
  `wsl-platform` now precedes `wsl`.
- **The probe.** mise reports only the packages its config names, so `apply`, `status`, `lock --accept` and `upgrade` read
  installed versions through a fragment staged in a temp config dir that names every host package at `latest`. Installed
  rows read `installed` and are adopted. `apply --dry-run` stages its whole config there too and writes nothing under
  `~/.config/mise`. The probe fragment carries no `min_version` floor: apply probes before it updates mise, and a mise
  older than the pin refuses a config that has one. The deployed fragment keeps the floor.
- **A pin that will not install.** Graft 1's probe-before-pin (`winget show`) is not built. `apply` applies the batch; when
  mise names a failed pin with winget's "No version found" code (`winget install <Id> failed with exit code:
  0x8a150017`, S8), that key goes to the `unoffered` policy through `probe_before_pin` and the batch reruns. Each round
  adds a key or stops (a key mise names twice counts once). Any other failure is an error for that key, and `apply` exits 1: one mise names with another
  code (an installer error such as `0x80070643`, the app running), or one it does not name (an apt batch). Under `skip`
  a withheld key is a warning and the exit stays 0 (R3); under `latest` the shortfall exits 3. The final fragment is
  rendered without the failed set, so it equals what `status` compiles, and `status` shows such a package `missing`
  with its pin until the lock is fixed.
- **Always locked.** `install --locked` and `exec` run with `MISE_LOCKED=1`; `exec` also with `MISE_EXEC_AUTO_INSTALL=0`.
  A plain `mise install`, `mise use -g` or `mise upgrade` prunes the deployed lock (S3): `status` reports it `stale` and
  the next `apply` rewrites it. `mise lock` runs without `MISE_LOCKED`, which only makes it warn.
- **Tool order.** One `install --locked` suffices: mise installs `rust` before `cargo:` tools and skips them when rust
  fails ("Skipped due to failed dependency", observed with an isolated home; source: `ToolDeps`, cargo's
  `get_dependencies` is `["rust"]`).
- **Scripts.** `test` then `run` then `test`, under `mise exec`, from `env/scripts/<id>/{test,run}.ps1` on Windows (pwsh)
  or `.sh` elsewhere. Exit 3010 from `run` is done-pending-reboot. PATH is refreshed from the registry before each
  `test`, the one after `run` included.
- **Which mise.** `Mise.discover` finds `~/.local/bin/mise[.exe]` (stage0), Termux's `$PREFIX/bin/mise`, or
  `$IRERU_MISE`. Every call names `MISE_CONFIG_DIR` (`$MISE_CONFIG_DIR`, else `$XDG_CONFIG_HOME/mise`, else
  `~/.config/mise`) and runs from `~/.cache/ireru`. `upgrade` names host packages to mise as `kind:id`: a lock key may
  carry a release (`apt:git@ubuntu-24.04`), which mise does not know.
- **Modules.** `apply.py` holds the engine verbs (`apply`, `status`, `lock`, `upgrade`) and `select.py` the selection
  verbs (`init`, `use`, `skip`, `offer`); they are the only modules that sequence effects. `session.py` holds the console
  check and the PATH refresh. `select.py` imports the engine for `use`; `apply` takes `offer` as an argument, which the
  CLI passes, so the two do not import each other.
- **Hand installs.** `status` flags mise tools requested outside the fragment: `override` (also selected; config.toml wins,
  S4) and `hand` (not selected). Neither makes the exit actionable. Host packages installed by hand are not listed yet.
- **On a terminal.** `apply` prints its plan, asks `Apply? [y/N]` (anything but y changes nothing), and ends with `offer`
  when an item was never offered here. End of input (Ctrl-D, Ctrl-Z) at any prompt (`session.ask`) is an empty answer:
  a no, or the prompt's default. Off a terminal, and for `--dry-run`, it neither asks nor offers. `use` has asked
  already, so it runs `apply` without either. The plan names a mise self-update to the pin; it runs after the question
  and the missing-lock check, as the first change, so the probe reads with the mise it found. The dotfiles line is
  `deploy.summary`, `edited` and `blocked` targets included.
- **Version order.** `locks.version_order` compares dotted numbers part by part, trailing zeros ignored (`1.0` is
  `1.0.0`), as winget and NuGet do. An install that is the target spelled differently (`2.5.22.0` for `2.5.22`) is
  `installed`, not pinned: mise's pin compares exact strings and would reinstall on every run. Every other shape (a dpkg epoch or revision, an rpm release, a prerelease tag) is
  unknown, so the policy never pins over it: `ahead-of-lock`. Production and the tests use this one order.
- **Dependency graphs.** In a revision 2+ lock, mise 2026.11.14 records an `npm:` tool's graph (embedded aube) and a
  `pipx:` tool's graph (uv >= 0.12.10) in a sidecar dir beside the lock (`.mise/locks/<tool>/<version>/`), and `install
  --locked` refuses the tool without it. ireru writes only the fragment and `mise.lock`, so: both generated files set
  `[settings.npm] package_manager = "npm"`, with which the lock records an npm tool's version only (transitive
  dependencies are not locked); `poetry` is a script item (`uv tool install`), because a `pipx:` tool has no graphless
  install except through pipx. `yarn` is classic 1.x: for Berry the yarn plugin returns no download URL, and
  `aqua:yarnpkg/berry` installs an extensionless `yarn.js` that Windows cannot run.
- **No version.** winget lists an installed entry with no manifest version as `<`, `> 1.2` or `Unknown`
  (`Microsoft.WindowsSDK.10.0.28000`). `installed_on` reads any probed version that does not start with a digit, from
  mise or a native manager, as installed with no version: adopted, never recorded in `env/host.lock`, and `apply` says
  so once for each package the lock would record.
- **The real catalog** (isolated mise home, preset `personal`, the real winget, 2026-11-30). With `android-arm64`,
  `mise lock` stopped at core `bun` (no Android asset, 404) and wrote nothing, so the platform is out of `[lock]
  platforms` until S6. Without it, `ireru lock` locked 81 tools and `lock --check` passes (83 tool versions, 262
  platform entries). `apply --dry-run` exits 0: mise would install 2 winget packages, the SDK is adopted with no
  version, and `install --locked --dry-run` passes. A real `install --locked` of node, uv, yarn and
  `npm:@yaakapp/cli` from that lock into an empty mise data dir succeeded and left only the two files in the config dir.
  Rerun after the review round (branch `ireru-round`, same setup, a fresh git snapshot of the branch as the checkout):
  `ireru lock` 81 version changes, `lock --check` up to date (83 tool versions, 262 platform entries), `apply
  --dry-run` exit 0 with the same 2 winget installs and the scratch config dir left empty.

Edges build (2026-11-30, branch `ireru-edges`): native managers, dotfile deploy, the interactive verbs and script
elevation. **Pending user acceptance.**

- **E1. Deploy.** `deploy.plan` maps target to source, and a later root wins. `exclude` globs match the relative path
  or any one component. `target` is `~/...` or absolute. copy: a target whose bytes equal the repo file is
  `unchanged`; a missing target, or one that still has the hash in `deployed.json`, is copied (temp file, then
  `os.replace`); anything else is `edited` and kept. On a first deploy, with no manifest yet, every differing file
  reads as `edited`. symlink-each: a missing target, a link elsewhere, or a real file with the repo's bytes becomes a
  link; a real file that differs is `blocked` and kept. A directory where a file goes is `blocked`. A target that
  already is the repo file (a home directory linked into the checkout) is `unchanged`, never replaced. Nothing is
  deleted. `deployed.json` is `{"version": 1, "copied": {<absolute target>: <sha256>}}`, written when it changed, and
  also when a run fails part way (old entries plus this run's copies). Comparison is byte for byte, so a home copy
  that differs only in line endings reads as `edited`. A read-only dry run of this worktree against the real home found
  4 such files and 6 with real content differences; the main checkout is CRLF and matches more of them.
- **E2. Windows roots** mirror `windows/scripts/bootstrap.ps1`: `shared/home` and the three `windows/.files/%VAR%`
  trees, each with `*.md` excluded (the catalog lacked the exclude on `%LOCALAPPDATA%` and `%APPDATA%`). `dotfiles`
  joined `base`. `windows/.files/%SystemRoot%` holds Scheduled Task XMLs, which bootstrap never copied. They are now
  the script items `komorebi-task` and `buttery-taskbar-task` in a new add-on group `scheduled-tasks`. Each rewrites
  every `<UserId>` to the current user and registers the XML elevated. Not built, needs a design call: the PowerShell
  profile half of bootstrap (the `windows/*.ps1`, `aliases`, `components`, `functions` copies into the profile
  directory, which is `Documents` and may be OneDrive-redirected; the generated `bootstrap` alias; the `oh-my-posh` and
  `zoxide` caches; the komorebi JSON patch, which edits a deployed file and so would read as `edited` on every run).
  The `Komorebi` task imports `aliases/i3.ps1` from that profile.
- **E3. Native managers.** `PsGallery` runs `pwsh -NoProfile -NonInteractive -Command` with
  `Get-InstalledPSResource`, `Install-PSResource` (PSGallery, CurrentUser, `-TrustRepository`) and `Update-PSResource`.
  Arguments travel in environment variables. `installed()` gives the newest version of each module, and a pin installs
  beside newer versions. `-Prerelease` is passed for the catalog option `prerelease = true` or a version with `-`. The
  local PSResourceGet is 1.2.1 under pwsh 7.6.10. `PkgManager` reads `dpkg-query` and runs `pkg install -y` with
  `--force-confold`; it never pins (not run on a device). Every native process gets stdin from the null device, so a
  prompt fails instead of hanging unseen.
- **E4. Spike S11, partly.** `Find-PSResource -Name PSReadLine -Version 2.4.0-beta0 -Repository PSGallery` returns
  `2.4.0` with `Prerelease = beta0`, with or without `-Prerelease` (observed). Not tested: an unlisted version.
- **E5. Verbs.** `init` keeps the frozen identity step, then recomputes the selection path from the code (R8's open
  note). On a terminal it lists presets and the add-on groups that have something on this host, and asks for both. The
  default is the current selection, else the first preset in `env/presets.toml` (`base`), not the transcript's
  `workstation`. Off a terminal it keeps an existing selection, or picks the first preset and says so. Every item that
  applies on this host goes into `seen.toml`. `use` adds refs and lifts an identical `skip` entry; when a skipped group
  still covers a named item, it warns and names the entry. `skip` moves refs from `add` to `skip`. Both refuse an
  unknown name before writing. `use` answered `y` calls `apply`, which this branch does not build. `offer` asks once per pending item (add, not now, skip
  forever) and only lists them off a terminal. A terminal is `stdin.isatty()` plus, on Windows, `GetConsoleMode`:
  Windows reports the NUL device as a tty.
- **E6. Elevation.** ireru never elevates. `wsl`, `meslo-font`, `debloat-appx` and the two task scripts relaunch their
  `run.ps1` with `Start-Process -Verb RunAs -Wait -PassThru` and exit with the child's code, 3010 included (the
  propagation was checked with an unelevated child). The elevated window closes when it ends, so its output, error
  text included, is lost; only the exit code comes back. `test.ps1` stays
  unelevated. `meslo-font` passes oh-my-posh's path, because the elevated process does not inherit mise's PATH.

## Open questions and risks

Questions (the user's answer is the resolution):

1. ~~Tool name?~~ Resolved 2026-11-30: `ireru`.
2. Named machine selections (grounding-v3). Machine identity is resolved and frozen (reconciliation R8): a 6-hex code
   from the OS machine ID, or a stored random code, replaces the hostname, and `ireru init` prints it. Tracked files are
   `env/machines/<code>.toml`. Still open: the design supports both locations. If `env/machines/<code>.toml` exists
   for this machine it is the selection, else the local file. Keep that one lookup rule, or pick one location?
3. Own dotfile deploy (about 70 lines, chosen) or an emitter to mise dotfile groups (smaller, younger surface)?
4. `tools/ireru/` lives in the dotfiles repo and splits out later with `git subtree split` (nothing in it names the repo).
   Or a separate repo from day one (round-1 B's choice, with no binary to publish now)?
5. Should `apply` write first-sighting entries to `env/host.lock` automatically (this design) or only on `lock --accept`?
6. Three levels for the mode (repo, machine, source), or drop the per-machine level to save about 5 lines and one concept?
7. A catalog `version =` on a host source is a hand pin that beats the lock and is never recorded (from v1's `PSFzf 2.5.22`).
   Right, or should every pin live in `host.lock`?
8. On Termux the core CLI comes from `pkg:` until Spike S6 proves aqua tools lock and install on `android-arm64`. Acceptable?
9. The migration drops the winget "unmanaged" report v1 had. Acceptable?
10. Future, from the user's answer to the unmanaged question (reconciliation, "Contradictory or underspecified"): an
    alias or reconcile map, so `ripgrep` and `aqua:BurntSushi/ripgrep` count as one tool and stop showing as false
    `unmanaged` hits. Also detect two or more installs of one tool, such as every copy on PATH from `where.exe` or
    `command -v -a`. PATH order picks which copy runs, so a hand install of another version can shadow the managed
    one. No code yet.

Spikes (none run; each names what it unblocks):

- **S1** Universe lock end to end: project-scope `mise lock --platform windows-x64,macos-arm64,linux-x64,android-arm64` in a
  scratch dir whose `[tools]` carry `os` filters yields entries only where the filter allows, and fails nowhere. Source and
  docs support it ("a tool that does not support one of [the platforms] fails the check unless its `os` option excludes that
  platform" [D:mise-lock.md "Checking the lockfile"]; S1 found this true for aqua only, so `parse_catalog` makes the OS key
  the guard for `github:` and `http:` sources; `android` is a valid platform OS [S:platform.rs:79]; a changelog fix
  skips the not-in-lockfile warning for tools excluded by `os`, #15848). Unverified end to end. Everything rides on it.
- **S2** `MISE_TRUSTED_CONFIG_PATHS` (or `mise trust`) lets the scratch project load, and that project-scope lock ignores the
  user's global tools (the scratch dir is outside any checkout so no parent `mise.toml` can join it).
- **S3** A copied superset lock at `~/.config/mise/mise.lock` (more tools and platforms than the machine fragment) does not
  break `mise install --locked`, and a tool's request in the machine file matches the request the lock was made with.
- **S4** A global `conf.d` fragment is read by `mise bootstrap packages status` for `[bootstrap.packages]` and needs no
  `mise trust` (global config does not [D:bootstrap.md]), its tools lock into `~/.config/mise/mise.lock` (documented), and a
  hand-written `config.toml` beside it still wins on conflicts (documented).
- **S5** `mise ls --missing --json` field names; `mise install --dry-run-code` exit semantics for global tools.
- **S6** Termux: `os = ["android"]` filtering, an `android-arm64` lock entry for an aqua static tool, and an actual install.
- **S7** `mise bootstrap packages status --json` `installed_version` strings per manager (winget, apt, dnf, brew), compared
  with what a pin must match exactly ("It must match WinGet's version string exactly" [D:winget.md]).
- **S8** Whether a failing pinned package stops the rest of its manager's batch (winget runs once per package [D:winget.md],
  which suggests not), and which exit code or message says "version not found". `apply.py` re-probes and retries either way.
- **S9** Which managers can actually downgrade for mode (b): `winget install --version <older>` over a newer install,
  `apt-get install name=version` (needs `--allow-downgrades`?), `dnf` `name-version`. This decides how often (b) degrades.
- **S10** uv: `uv run --script` with `dependencies = []` and `requires-python = ">=3.11"` on Windows PS 5.1, Linux, macOS and
  on Termux with the `pkg` uv and Python 3.14, including startup time; the first-run `mise exec uv@<pin>` path.
- **S11** PSGallery: `Install-PSResource -Version` for an unlisted version and for a prerelease string (v1 has
  `PSReadLine 2.4.0-beta0`). The prerelease string resolves (E4). The unlisted version is untested.

Risks:

- **mise bootstrap churn** is the main one: contained to `Mise.packages_*` and the `[bootstrap.packages]` table in
  `compile.py`; the worst case moves the packages half to native managers while tools and `install --locked` stay.
- **Request binding**: if S3 shows mise rejects a superset lock, the fallback is a per-machine merge of lock entries,
  which means parsing `mise.lock`, the thing this design avoids. Treat S3 as a gate.
- **A hand-typed catalog line can break one OS** invisibly. Mitigation: `ireru compile --host <each OS>` in CI against golden
  files, and `parse_catalog` reporting every problem at once.
- **Windows UAC prompts** are per installer and accepted by the user; there is no batch.

## Next implementation step

The engine is built (see "Engine build"). Next: merge `ireru-engine` with the parallel branch, run M2 and M3 on this
machine (`ireru lock`, `ireru init`, `ireru apply --dry-run`, then `apply`). Where things stand day to day lives in
`tools/ireru/HANDOFF.md`.
