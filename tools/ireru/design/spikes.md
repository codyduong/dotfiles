# ireru: mise spike results (S1 to S5, S7, S8)

Run on 2026-11-30 on the Windows 11 host, mise `2026.11.14 windows-x64 (2026-11-24)` from winget. Source and docs
are cited from a clone of `jdx/mise` at tag `v2026.11.14` (commit `383f858`) as `path:line`. The design contract is
`r2-synthesis/design.md`; spike wording is quoted from its "Open questions and risks" section.

Labels: **observed** means a command below printed it. **source** means the cited line says it. **inferred** means
neither, and the sentence says why it is believed.

## Setup and isolation

`$S` is the scratch tree
`C:\Users\duong\AppData\Local\Temp\claude\C--Users-duong-dotfiles\95f2fae9-d5d0-4a5c-b6d0-68d8b9a42a0c\scratchpad\spikes`.
Every mise call ran with `MISE_CONFIG_DIR`, `MISE_DATA_DIR`, `MISE_CACHE_DIR` and `MISE_STATE_DIR` pointed at a
per-spike home under `$S` (`home`, `home3`, `home4`, `home5`, `neg/*`), and `MISE_SHELL` unset. `mise doctor` confirmed
the four dirs moved.

Isolation check: a `find -maxdepth 3 -printf '%T@ %p'` snapshot of `~/.config/mise`, `~/AppData/Local/mise`,
`~/.local/state/mise` and `~/AppData/Local/Temp/mise` before and after. Config, data and state: no change (observed).
The real cache `~/AppData/Local/Temp/mise` gained entries at 01:05 to 01:06 for tools no spike config named
(`image-magick`, `cargo-lambda`, `msys2-installer`, `vial-gui`, `wix3`, `gopls`, `java`, `npm:@yaakapp/cli`,
`pipx:poetry`). At that time the spikes were running winget `apply` in `home5`, whose config holds no tools. Inferred:
another mise process on the machine (an activated shell or a parallel session) wrote them, not these spikes.

Writes outside mise's own dirs: two `winget install --version <nonexistent>` attempts (S8). Both failed at manifest
lookup and changed nothing; `status` afterwards shows the same versions as before.

Two setup findings that bind `mise.py` and its tests:

- **`MISE_GLOBAL_CONFIG_FILE` turns off global `conf.d`.** With it set, `mise doctor` listed no config files and the
  fragment was ignored (observed). Source: "`if let Some(global_config_file) = &*env::MISE_GLOBAL_CONFIG_FILE { return
  vec![global_config_file.clone()]...}`" [S:src/config/mod.rs:3883-3885]. Isolate with `MISE_CONFIG_DIR` only.
- **`MISE_TRUSTED_CONFIG_PATHS` splits on the OS path separator** (`;` on Windows) [S:settings.toml:4958,4977], and
  takes a Windows path there (`cygpath -w`). A Git Bash `/c/...` path is untested.

## S1. Universe lock end to end: HOLDS, with two defects found

> project-scope `mise lock --platform windows-x64,macos-arm64,linux-x64,android-arm64` in a scratch dir whose `[tools]`
> carry `os` filters yields entries only where the filter allows, and fails nowhere.

Run 1, small universe (`$S/s1/mise.toml`):

```toml
[settings]
lockfile_platforms = ["windows-x64", "macos-arm64", "linux-x64", "android-arm64"]
[tools]
ripgrep = { version = "latest", os = ["linux", "macos", "windows"] }
"aqua:BurntSushi/ripgrep" = { version = "latest", os = ["linux", "macos", "windows", "android"] }
"github:wezterm/wezterm" = { version = "latest", asset_pattern = "WezTerm-windows-*.zip", os = ["windows"] }
gsudo = { version = "latest", os = ["windows"] }
"aqua:junegunn/fzf" = { version = "latest", os = ["android"] }
```

```
$ MISE_TRUSTED_CONFIG_PATHS='C:\...\spikes\s1' mise lock --platform windows-x64,macos-arm64,linux-x64,android-arm64
→ Processing 5 tool(s): ripgrep@16.0.0, aqua:BurntSushi/ripgrep@16.0.0, github:wezterm/wezterm@20240203-110809-5046fc22, gsudo@2.6.1, aqua:junegunn/fzf@0.75.0
mise lock          ✓ 10 targets checked                     # 3 + 4 + 1 + 1 + 1: exactly the os filters
EXIT=0   (7.5 s)
$ mise lock --check           → "is up to date (5 tool versions, 10 platform entries)", EXIT=0
$ mise lock --dry-run --json  → [] , EXIT=0
```

Run 2, the design's own `sample/generated/universe.mise.toml` (32 tools, 5 platforms incl. `linux-arm64`). It first
failed to parse:

```
× Invalid TOML in config file  ...mise.toml:15:10
15 │ dotnet = { version = ["8", "9"], os = ["windows"] }
   ╰── tool selector `version` must be a string
EXIT=1
```

With that one line rewritten as `dotnet = [{ version = "8", os = ["windows"] }, { version = "9", os = ["windows"] }]`:
`mise lock` locked 32 tool versions, 86 targets, EXIT=0 in 29 s; `mise lock --check` EXIT=0. The checker script
`$S/bin/lockcheck.py` (compares each `[tools]` key's `os` filter with the `platforms.*` keys in the lock) reports every
tool OK except two with **no platform rows at all**: `rust` (`core:rust`) and `dotnet` (`core:dotnet`), which lock a
version only. That matches the design's "version or URL only" row, and `lock --check` accepts it.

Negative runs (no `os` filter, four platforms), which the design assumed would fail:

| Universe line | `mise lock` | `mise lock --check` | What the lock holds for android/linux/macos |
|---|---|---|---|
| `"aqua:LGUG2Z/komorebi" = "latest"` | EXIT 0, `WARN ... is not available for android-arm64, linux-x64, macos-arm64; it will not install there` | EXIT 1, `would fail a locked install` | no URL |
| `"github:jftuga/less-Windows" = "latest"` | EXIT 0, no warning | EXIT 0 | `less-x64.zip` / `less-arm64.zip` (Windows binaries) |
| `gsudo = "latest"` (registry adds `asset_pattern = "gsudo.portable.zip"`) | EXIT 0 | EXIT 0 | `gsudo.portable.zip` (Windows) |
| `"github:wezterm/wezterm" = { asset_pattern = "WezTerm-windows-*.zip" }` | EXIT 0 | EXIT 0 | `WezTerm-windows-...zip` |

Tools with no `os` filter in the sample universe get android entries that are Linux builds: `docker-cli` →
`docker-29.10.1.tgz`, `pulumi` → `pulumi-v3.278.0-linux-arm64.tar.gz` (observed). Whether they run on Termux is S6.

What it means:

- The lock shape holds. `os` filters are honored exactly, nothing fails, and `--platform` and `lockfile_platforms`
  both work (run 2 used the setting alone: "Targeting 5 platform(s)").
- **Defect 1, `compile.py`:** `_tool_value` renders a multi-version tool with options as
  `{ version = [...], ... }`, which mise rejects. That covers the universe `dotnet` line
  (`tests/fixtures/generated/universe.mise.toml:15`) and any machine line with a version list plus options.
- **Defect 2, design assumption:** "a tool that does not support one of [the platforms] fails the check" is true only
  for backends that know their platform matrix (aqua). `github:` and `http:` sources lock a Windows asset for every
  platform and `lock --check` passes. The `os` filter is the only guard, and CI `ireru lock --check` cannot catch a
  missing one.
- Each lock entry records `specifiers` (the request string) and non-`os` options (`asset_pattern`), but not `os`. S3
  depends on this.

## S2. Trust and global isolation: HOLDS

> `MISE_TRUSTED_CONFIG_PATHS` (or `mise trust`) lets the scratch project load, and that project-scope lock ignores the
> user's global tools.

```
$ mise lock                                   # no trust
mise ERROR Config files in ...\spikes\s1\mise.toml are not trusted.   EXIT=1
$ MISE_TRUSTED_CONFIG_PATHS='C:\...\spikes\s1' mise lock    → EXIT=0 (S1 run 1)
$ mise trust   (in $S/s2trust)  → "mise trusted ...\s2trust", EXIT=0; then mise lock → EXIT=0
```

The isolated global `config.toml` held `fzf = "latest"`. The project lock processed only the five project tools
("Processing 5 tool(s)", no `fzf`), and no `mise.lock` appeared in the global config dir (observed). The real global
`~/.config/mise/config.toml` holds only `[settings] experimental = true`. No ancestor of `$S`, `~` or `C:\Users` holds a
`mise.toml`, `.mise.toml` or `.tool-versions` (observed with `ls -a`).

What it means: `mise.py` runs `mise lock` with `cwd=<universe dir>` and
`MISE_TRUSTED_CONFIG_PATHS=<universe dir as a native path>`. The env var is per process and leaves no trust record;
`mise trust` writes to `MISE_STATE_DIR/trusted-configs` and persists. Prefer the env var.

## S3. Superset lock under `--locked`: HOLDS (the gate passes)

> A copied superset lock at `~/.config/mise/mise.lock` (more tools and platforms than the machine fragment) does not
> break `mise install --locked`, and a tool's request in the machine file matches the request the lock was made with.

`home3/config/conf.d/50-ireru-generated.toml` written the way `compile_machine` writes it (no `os`, same options as the
universe), and `home3/config/mise.lock` = the S1 run 2 lock (32 tools, 5 platforms):

```toml
min_version = { hard = "2026.11.12" }
[tools]
"github:AutoHotkey/AutoHotkey" = { version = "latest", asset_pattern = "AutoHotkey_*.zip" }
"github:wezterm/wezterm" = { version = "latest", asset_pattern = "WezTerm-windows-*.zip" }
"github:jftuga/less-Windows" = "latest"
dotnet = ["8", "9"]
gsudo = "latest"
jq = "latest"
ripgrep = "latest"
```

```
$ MISE_OFFLINE=1 mise install --locked --dry-run
mise dotnet@8.0.428 ⇢ would install
mise github:wezterm/wezterm@20240203-110809-5046fc22 ⇢ would install
mise dotnet@9.0.321 ⇢ would install            EXIT=0   (others already installed)
$ mise install --locked jq ripgrep github:jftuga/less-Windows gsudo github:AutoHotkey/AutoHotkey
mise ✓ jq@1.8.2 ... ✓ ripgrep@16.0.0 ... ✓ gsudo@2.6.1 ...   installed 5 tools in 2.6s   EXIT=0
$ sha256sum -c s3.lock.sha        → mise.lock: OK      # the superset lock is not rewritten
```

Every version is the locked one, resolved offline. A machine line without `os` binds to a universe entry made with
`os`, and `dotnet = ["8", "9"]` binds to the two entries the array-of-tables form produced.

Binding is exact, by request string and options. Each case below is a fresh data dir with the same superset lock:

| Machine line | `mise install --locked --dry-run` |
|---|---|
| `ripgrep = "latest"` | `ripgrep@16.0.0 ⇢ would install`, EXIT 0 |
| `ripgrep = "16"` | `ripgrep@16 is not in the lockfile`, EXIT 1 |
| `ripgrep = "16.0.0"` (the locked version, other spelling) | `ripgrep@16.0.0 is not in the lockfile`, EXIT 1 |
| `"github:AutoHotkey/AutoHotkey" = "latest"` (no `asset_pattern`) | `...@latest is not in the lockfile`, EXIT 1 |
| `yq = "latest"` (absent from the lock) | `yq@latest is not in the lockfile`, EXIT 1 |

The same with network on: identical errors. Source: an entry matches when `tool.specifiers.contains(specifier)`
[S:src/lockfile.rs:6593] and `tool.options == options` [S:src/lockfile.rs:6317].

Failure scope: `jq = "latest"` plus `yq = "latest"` under `mise install --locked` installed `jq`, failed `yq`, EXIT 1,
lock unchanged (observed). One bad tool does not block the others.

Hazard: plain `mise install` (no `--locked`) in the same home **rewrote the deployed lock down to the machine's two
tools** (31 `[[tools.*]]` headers → `jq`, `yq`) (observed). The same is expected of `mise use -g` and `mise upgrade`
(inferred: same lockfile writer).

What it means: no per-machine lock merge is needed. `apply` copies `env/mise.lock` byte for byte and runs
`mise install --locked`. `tool_decl` must stay the one source of both files, since one differing character in the
request string or options breaks the binding.

## S4. Global `conf.d` fragment: HOLDS

> A global `conf.d` fragment is read by `mise bootstrap packages status` for `[bootstrap.packages]` and needs no
> `mise trust`, its tools lock into `~/.config/mise/mise.lock`, and a hand-written `config.toml` beside it still wins on
> conflicts.

- **Read without trust:** `home4/config/conf.d/50-ireru-generated.toml` with six `winget:` packages. `mise bootstrap
  packages status --json` listed all six, EXIT 0, with no trust env var and no `trusted-configs` dir in
  `home4/state` (observed). `min_version = { hard = ... }` in the fragment parsed (observed).
- **Lock beside it:** S3 resolved the fragment's tools from `home3/config/mise.lock`, and the unlocked `mise install` in
  S3 wrote to `neg/mixed/config/mise.lock` (observed).
- **`config.toml` wins:** with `config.toml` holding `"winget:Git.Git" = "2.53.0.3"` and `ripgrep = "15.1.0"`, and the
  fragment holding `"latest"` for both: `status` shows `Git.Git 2.53.0.3 installed`; `mise ls -g --json` shows
  `ripgrep` requested `15.1.0` from `config.toml`; `mise doctor` lists the fragment first, then `config.toml`
  (observed). Source order: "`conf.d`, then `config.toml`/`mise.toml`" [S:src/config/mod.rs:3936-3937].

What it means: the two files `ireru` writes under `~/.config/mise` are enough. A hand-written override in `config.toml`
wins silently, so `status` should flag a key that appears in both (inferred need, not a mise behavior).

## S5. `ls --missing --json` and `--dry-run-code`: HOLDS

```
$ mise ls --missing --global --json          # home3: dotnet and wezterm not installed
{ "dotnet": [ { "version": "8.0.428", "requested_version": "8", "install_path": "...\\installs\\dotnet\\8.0.428",
                "source": { "type": "mise.toml", "path": "C:/.../home3/config\\conf.d\\50-ireru-generated.toml" },
                "installed": false, "active": false }, ... ],
  "github:wezterm/wezterm": [ { "version": "20240203-110809-5046fc22", "requested_version": "latest", ... } ] }
$ mise ls --missing --global --json          # home5: nothing requested
{}     EXIT=0
```

- Shape: `{tool_key: [{version, requested_version, install_path, source: {type, path}, installed, active}]}`. The key
  is the config key as written (`github:wezterm/wezterm`, `ripgrep`). `version` is the locked version. A conf.d
  fragment reports `source.type = "mise.toml"`, and `source.path` mixes `/` and `\` (normalize before comparing).
- Exit 0 whether or not anything is missing. Empty means `{}`.
- **cwd matters even with `--global`.** Run inside `$S/s1` (a trusted project that also requests
  `github:wezterm/wezterm`), `--global --missing` dropped wezterm: the project request shadows the global one
  (observed: `['dotnet']` vs `['dotnet', 'github:wezterm/wezterm']`). Without `--global` it also adds project tools.
  `mise -C <home>` gave the full global set.

`--dry-run-code` (always with `--locked`):

| Case | Exit |
|---|---|
| everything installed (`jq ripgrep`) | 0 |
| something to install | 1 |
| tool not in the lock (`yq`) | 1, plus `mise ERROR ... No lockfile URL found ... (--locked mode)` |
| unknown tool | 1, plus `not found in mise tool registry` |

Source: "`if has_work { return Err(exit::request(1)); }`" [S:src/cli/install.rs:496-499, 831-835]. The locked check
"must run before the dry-run check so that `--locked --dry-run` still validates" [S:src/backend/mod.rs:5697].

What it means: `status` uses `mise -C <neutral dir> ls --missing --global --json` and parses the shape above.
`--dry-run-code` cannot tell "work to do" from "error" (both exit 1), so use it only as a yes/no gate, or not at all.

## S7. `installed_version` strings per manager: winget HOLDS; apt, dnf, brew UNTESTABLE HERE (source read)

winget, observed (`mise bootstrap packages status --json`, then read-only `winget list --id <id> -e` and
`winget show --id <id> -e --versions`):

| Package | requested | state | installed_version | `winget list` Version | In `winget show --versions`? |
|---|---|---|---|---|---|
| Git.Git | latest | installed | `2.53.0.3` | `2.53.0.3` | yes |
| GnuPG.GnuPG | 2.5.24 | version_mismatch | `2.4.7` | `2.4.7` | yes |
| Microsoft.PowerShell | 7.6.1 | missing | `""` | not installed under this id | n/a |
| Microsoft.OneDrive | latest | installed | `26.212.1029.0006` | `26.212.1029.0006` | yes |
| jdx.mise | latest | installed | `2026.11.14` | `2026.11.14` | (not checked) |
| jqlang.jq | latest | installed | `1.8.1` | `1.8.1` | yes |

JSON shape: `{"winget": {"available": true, "packages": [{package, requested_version, desired_state, state,
installed_version}]}}`, as the design read it. `state` values: `installed`, `missing`, `version_mismatch`,
`needs_repair`, `unexpectedly_installed`, `absent`, `skipped`, `error` (spaces become `_`); `reason` is added for
`skipped` and `error` [S:src/cli/system/status.rs:92-135]. `status --missing` exits 1 when any package differs
(observed).

winget, source: `installed_version` is the token after the exact id in `winget list --id <id> --exact` output
[S:crates/mise-system-packages/src/winget.rs:101-121]. A pin compares as an opaque string against every listed row, and
on a mismatch the first row is reported [S:winget.rs:84-99]. So the string `status` reports is the string a pin must
equal, and every observed one is a real manifest version. Inferred, not observed: an app installed outside winget can
show an ARP display version that matches no manifest.

apt, dnf, brew (no such managers on this host):

| Manager | `installed_version` source | Pin rendering | Pin matches when | Cite |
|---|---|---|---|---|
| apt | `dpkg-query -W -f='${Package}\t${db:Status-Status}\t${Version}\t${Architecture}'` (epoch included, e.g. `1:2.43.0-1ubuntu7.1`) | `name=version` | exact string among installed versions | apt.rs:536-543, 385-400, 590-597 |
| dnf | `rpm -q --qf '%{NAME}\t%{VERSION}-%{RELEASE}'` (no epoch) | `name-version` | exact `version-release`, or a version-only pin matching any release | dnf.rs:303-306, 163-173, 264-270 |
| brew | linked keg version (e.g. `17.5_1`) | none: `supports_version_pins` is false, pins are skipped with a warning | exact or up to `_revision` | brew/mod.rs:468-470, 560-575; driver.rs:276-291 |

What it means: record `installed_version` verbatim as the accepted version, for winget and apt. For dnf, the recorded
string is `version-release`, which `name-version-release` accepts. For brew there is nothing to pin.

## S8. A failing pin and the rest of the batch: FAILS (the design's guess was wrong)

> Whether a failing pinned package stops the rest of its manager's batch (winget runs once per package, which suggests
> not), and which exit code or message says "version not found".

`home5` fragment:

```toml
[bootstrap.packages]
"winget:jqlang.jq" = "9.9.9"
"winget:GnuPG.GnuPG" = "0.0.1"
```

```
$ mise bootstrap packages apply --yes --dry-run
winget install --id jqlang.jq --exact --version 9.9.9 --silent --accept-source-agreements --accept-package-agreements --disable-interactivity
winget install --id GnuPG.GnuPG --exact --version 0.0.1 --silent ...      EXIT=0
$ mise bootstrap packages apply --yes
Found an existing package already installed. Trying to upgrade the installed package...
No version found matching: 9.9.9
mise ERROR winget install jqlang.jq failed with exit code: 0x8a150017            EXIT=1
```

GnuPG was never attempted. A second run with `"winget:Microsoft.PowerShell" = "0.0.1"` (not installed) printed
`No version found matching: 0.0.1` and the same `exit code: 0x8a150017`, EXIT 1. `status` afterwards: jq `1.8.1`,
GnuPG `2.4.7`, PowerShell `missing`, as before.

Source: winget runs one process per package, but the loop returns on the first error: `for pkg in pkgs { ...
run_winget(...).await?; }` [S:crates/mise-system-packages/src/winget.rs:201-212]. Other managers keep going: "one that
fails ... must not skip the managers queued after it" [S:crates/mise-system/src/driver.rs:93-111]. apt and dnf put
the whole batch in one `apt-get install` / `dnf install` command [S:apt.rs:590-597; dnf.rs:175-182], so one bad pin
fails all of that manager's packages (inferred from the single command; not run).

Signals: mise exits 1. The mise line is `winget install <Id> failed with exit code: 0x8a150017`. winget's own text
(`No version found matching: <v>`) goes to the inherited stdout, not into mise's error. An unpinned install that fails
for another reason uses the same mise line with a different code (source: winget.rs:188-189).

What it means: `apply.py` cannot run all host packages in one `apply` and expect the rest to land. After a failure it
must re-probe `status --json`, and retry the remaining non-`installed` packages, with the failed key as `latest` under
mode (a) or dropped under mode (b). The fragment is the only input mise takes, so each retry recompiles it. A retry
loop is bounded by the number of pinned winget packages (about 24). Alternatively, treat `0x8a150017` as the
"version not found" code for winget, matched on the mise line.

## Implications

1. **Fix `compile._tool_value` for version lists.** When a tool has more than one version and any options or an `os`
   filter, emit an array of inline tables: `dotnet = [{ version = "8", os = ["windows"] }, { version = "9", os =
   ["windows"] }]`. The bare list `dotnet = ["8", "9"]` stays valid in the machine file and binds to those entries (S1,
   S3). Update `tests/fixtures/generated/universe.mise.toml` and `sample/generated/universe.mise.toml`.
2. **Make the `os` filter mandatory for platform-specific sources.** `lock --check` does not catch a `github:` or
   `http:` tool locked for platforms it has no build for (S1). Have `parse_catalog` reject a `github:` source with
   `asset_pattern`, or an `http:` source, that sits under an all-OS tag. Change the design's "fails the check" claim in
   "The mise surface" to name aqua only.
3. **`apply.py` handles a winget failure by retrying, and does not expect a batch to continue** (S8). Rewrite the
   design's S8 premise and the per-manager table's "When the pin cannot be installed" column to match.
4. **Always `--locked`, and say so in the design.** A plain `mise install`, and by inference `mise use -g` or `mise
   upgrade`, prunes the deployed superset lock (S3). The design's stated behavior ("`status` reports `stale`, the next
   `apply` overwrites") covers it. Add plain `mise install` to that list so the user knows.
5. **`mise.py` call shapes, fixed by these runs:**
   - Universe: `mise lock [--platform ...]` with `cwd=<universe dir>`, env `MISE_TRUSTED_CONFIG_PATHS=<native path>`.
   - Install: `mise install --locked` (or `MISE_LOCKED=1`) from a neutral cwd. Exit 1 when any tool failed; the
     others are installed anyway.
   - Status: `mise -C <neutral dir> ls --missing --global --json`. Parse
     `{key: [{version, requested_version, installed, source: {type, path}}]}`.
   - Packages: `mise bootstrap packages status --json`, `apply --yes`; parse `installed_version` verbatim.
   - Never set `MISE_GLOBAL_CONFIG_FILE` (it hides `conf.d`). Tests isolate with `MISE_CONFIG_DIR`, `MISE_DATA_DIR`,
     `MISE_CACHE_DIR`, `MISE_STATE_DIR`.
6. **The `--dry-run-code` check in `status` gives no more than a yes/no.** Exit 1 means "work to do" or "error" (S5).
   Use the `ls --missing` JSON for detail.
7. **Flag `config.toml` overrides in `status`.** A hand-written key beside the fragment wins with no message (S4). It
   can also break `--locked` for that tool when its request is not in the lock (inferred from S3's binding rule).
8. **Not settled here:** S6 (Termux install of the android entries, including the Linux builds that `docker-cli` and
   `pulumi` locked for `android-arm64`), S9 to S11, and apt/dnf/brew behavior beyond source reading.

Scratch artifacts, kept for rerunning: `$S/bin/lockcheck.py` (lock versus `os` filters), `$S/s1full/mise.lock` (the
32-tool superset lock), `$S/before.txt` and `$S/after.txt` (isolation snapshots), `$S/snap.sh`.
