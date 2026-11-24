# winstate: synthesized design (architect output)

Status: synthesized by the orchestrator on 2026-11-19 while the user was away. Not yet approved by the user. This is the contract implementation agents build against. Deviations are reported, not absorbed.

Inputs: `grounding.md` (user decisions quoted verbatim, binding), `candidate-a/design.md`, `candidate-b/design.md` and `candidate-b/sketch/`, `cross-judge.md`, `prior-art.md`, `research-mise.md`, `research-windows.md`.

## Synthesis decision

**Base: candidate B (own engine, "winstate", CLI `ws`).** The cross-judge recommended A (adopt `mise bootstrap`) on idiom grounds while scoring B higher on 4 of 6 criteria. The orchestrator overruled it because of the user's own wording: "robust enough that eventually if I decide hey this should be a standalone project for arbitrarily managing any type of install on windows I could fork it out of this repo. IE. I imagine coauthors would provide arbitrary community providers aside from the official supported ones like winget, mise, github releases". That makes mise one provider among several, not the host. A would make every community provider a mise Lua plugin on a pre-stable plugin API, has no winget lock (only a per-host record), and expresses per-package skip through an env-filter workaround. Both B and the judge agree: if the fork goal is real, B is the base.

**Grafted from A:**
1. winget provider talks to winget through the `Microsoft.WinGet.Client` PowerShell module (objects: `Get-WinGetPackage`, `Find-WinGetPackage`, `Install-/Update-/Uninstall-WinGetPackage`), not by parsing CLI text. Removes most of B's risk R5.
2. "GitHub releases" are delivered by mise's `github:` backend for raw binaries (real url+checksum lock) and by winget for installer-style releases (AutoHotkey, EverythingPowerToys, GCM, msys2, Claude Code all have winget manifests). No separate github provider in v1; the contract allows adding one later.
3. Mandatory `test` on every script step, re-checked after `run` (already in B; kept as a hard rule).
4. Structural enforcement: the catalog may only name providers the engine can load; a `scoop` table is a validation error, which enforces the approved "Scoop entirely" decision.

**Grafted from the cross-judge:**
5. mise owns its own lockfile. The engine never writes `mise.lock`. The winstate mise lock records the resolved version (resolution `accepted`); checksum-level pinning through mise's native lock is spike S3. Removes B's split-writer red flag.
6. One PATH rule in `Env.ps1` (`Update-ProcessEnv`, built on pure `Merge-PathVariable`), called by the engine after every wave. The guarantee is stated exactly: "PATH is rebuilt from Machine + User after each wave, and every provider call is a fresh child process that inherits it." Not "cannot occur by construction".
7. "Never" (skip) vs "not now" (seen) in `ws offer`; a `degraded` outcome.
8. Remove B's two-ways-to-do-one-task: `ws status` only (no `check` alias); preview only via `ws plan` (`apply` has no dry-run flag; it prints the plan and asks unless `-Yes`).

**Cut from B for v1 (contract leaves room; each is a later, separate change):**
- Elevated named-pipe helper. v1: steps with `elevate = always` (or a provider reply `needs-elevation` under `auto`) are batched per wave and run through one `Start-Process pwsh -Verb RunAs -Wait` per elevated batch, passing request/response JSON files in a per-run temp dir. One UAC prompt per elevated batch.
- `ws restore`. Keep the ledger, revs, `ws history` and `ws diff` (pure data). Restore needs the ceiling table and is v2.
- Trust-on-first-use lock for third-party providers. v1: third-party providers are directories listed in `winstate.toml` `[providers]` by local path; documented as "trusted by you".
- `ws catalog add`. v1: hand-edit TOML.
- Vendored Tomlyn DLL. v1: the `PSToml` module from PSGallery (0.5.0, Jordan Borean), installed by stage 0 before the engine first runs.

## Layout

```
windows/winstate/
  engine/                      # forkable: `git subtree split --prefix=windows/winstate/engine`
    ws.ps1                     # CLI entry, verb table only
    Types.ps1 Catalog.ps1 Selection.ps1 Plan.ps1 Lock.ps1 Ledger.ps1 Providers.ps1 Env.ps1 Elevation.ps1 Run.ps1
    contract/                  # provider-manifest.schema.json, protocol-v1.schema.json, examples/
    providers/                 # official providers, each: provider.json + provider.ps1
      winget/ mise/ psgallery/ appx/ script/
    tests/                     # Pester 5; fake provider under tests/fixtures/
    stage0.ps1                 # Windows PowerShell 5.1 bootstrap
  data/                        # this user's data; NOT part of the fork
    winstate.toml presets.toml catalog/*.toml lock/<provider>.lock.json scripts/<name>/{run,test}.ps1
```

Machine state (untracked): `%LOCALAPPDATA%\winstate\selection.toml`, `ledger.jsonl`, `revs\rNNNN.json`.

The engine reads and writes `data/` in the git checkout directly (passed by `-DataDir` or `$env:WINSTATE_DATA`), so regenerated locks land in the working tree. Nothing under `engine/` may reference a repo-relative path outside `engine/` (a Pester test greps for it).

## Data model (from candidate B, kept)

- **Catalog entry** `"<native id>" = { group, policy?, state?, requires?, elevate?, note?, <provider keys> }` under a `[<provider>]` table; entry id `provider:native`, case-folded on the first colon. `group` must be declared by a `[group.<name>]` table. `policy`: `locked` (default) | `latest` | `self-updating`. Duplicate ids across catalog files are an error.
- **Presets** `[preset.<name>] description, extends[], groups[]`; cycles are an error.
- **Selection** (`selection.toml`, engine-owned): `machine, presets[], add[], skip[], seen[]`. `add`/`skip` items are entry ids or `group:<name>`.
- **Resolution** (pure `Resolve-Selection`): `groups = closure(presets) + group:add - group:skip`; `selected = entries(groups) + add - skip`; then transitive `requires`, plus provider-manifest `requires.entries`. skip beats add beats preset; the same id in add and skip is a validation error. `pending = catalog - selected - skipped - seen`. `ws init` seeds `seen` with the whole catalog.
- **Lock** per provider `data/lock/<provider>.lock.json`, union of all machines, entries keyed by entry id: `request_digest` (sha256 of canonical {native, state, provider keys}), `resolution` (`pinned` | `accepted` | `floating`), opaque `version`, provider-owned `resolved`. Canonical serialization: sorted keys, LF, `-Depth 32`, no timestamps beyond a date, so a no-op upgrade is byte-identical.
- **Rules:** `apply` installs missing entries at the locked version, fills missing lock entries, and brings `behind` locked entries up to the lock (open question for the user; `-NoCatchUp` opts out). It never downgrades `ahead` entries and never moves the lock forward. A locked version missing upstream -> outcome `degraded` (install newest, flag drift), never a failed run. `upgrade` moves the lock per entry only after that entry's step succeeded. `self-updating` entries are observed only. `appx` has no lock.
- **Ledger** append-only `ledger.jsonl` (`begin` before, `result` after each step) and one frozen `rev` per run (inputs hash, per-entry observed version, ownership `owned`/`adopted`, git commit and dirty flag). Ownership is derived by fold, never stored separately.

## Provider contract (from candidate B, kept)

Out-of-process, JSON over stdio, one batch per call, protocol v1. Manifest `provider.json` validated with `Test-Json -Schema` before launch. Verbs: `probe` (read-only, batched), `resolve` (`latest` | `observe`), `apply` (`install` | `upgrade` | `remove`, per-entry outcomes `done | noop | degraded | skipped | failed | needs-elevation`), optional `list` (powers `ws status` unmanaged rows). Versions are opaque strings; only the provider compares (`behind | equal | ahead`). Start from `candidate-b/sketch/contract/` schemas and examples; remove the `would` outcome (no apply dry-run) and keep `restore` only as informational metadata.

## Official providers v1

| Provider | Talks to | Lock | Notes |
|---|---|---|---|
| winget | `Microsoft.WinGet.Client` module | `accepted` (version) | `policy` drives enforcement; `[ignore]` globs in `winstate.toml` hide dependency runtimes from unmanaged rows |
| mise | `mise` CLI by absolute path; writes one generated file `~/.config/mise/conf.d/winstate.toml` with exact versions of selected tools | `accepted` (version); mise keeps its own `mise.lock` | requires `winget:jdx.mise`; covers aqua, core, `github:`, `cargo:`, `npm:`, `pipx:`, `go:` |
| psgallery | PSResourceGet (`Install-PSResource -Version`, `Get-InstalledPSResource`), CurrentUser | `pinned` (Gallery versions are immutable) | `prerelease = true` key |
| appx | `Get-AppxPackage -AllUsers`, `Remove-AppxPackage`, provisioned removal | none | default `state = "absent"`, `elevate = "always"`; replaces orphaned `uninstall-bloat.ps1` |
| script | `data/scripts/<name>/run.ps1` + mandatory `test.ps1` | `pinned` to content hash of run+test+inputs | Terminal-Icons fork build, msys2 pacman list, Meslo font, WSL, uv default Python (`uv python install <v> --default`) |

## CLI v1

`ws init [-Preset p] [-Add ..] [-Skip ..]`, `ws select add|skip|unskip <id|group:x>`, `ws offer [-List]`, `ws plan`, `ws apply [-Yes] [-NoCatchUp]`, `ws upgrade <id..>|-All [-Yes]`, `ws status` (exit 2 if actionable; rows ok / missing / behind / outdated / drift / degraded / pending / unmanaged), `ws history`, `ws diff <rev> <rev|live>`.

## Stage 0 (Windows PowerShell 5.1)

Asserts winget, installs `Microsoft.PowerShell` and `Git.Git` with winget, clones the repo if absent, then runs pwsh by absolute path to `Install-PSResource PSToml, Microsoft.WinGet.Client -Scope CurrentUser` and start `ws init`. Shares only `Merge-PathVariable` with the engine, written in the 5.1 subset.

## Verification boundary for this session (user is away)

The user said: "Continue working with pstack skills to progress as far as possible. Stop short of the actual install or use step." So: no install, upgrade, uninstall, module install, `ws apply`, or `ws upgrade`. Allowed: writing code and data, Pester tests of pure logic with a fake provider, `Test-Json` schema checks, PSScriptAnalyzer, and read-only commands that already exist on the machine. PSToml and Microsoft.WinGet.Client are not installed, so TOML parsing and the real winget provider stay unverified until the user approves installing them.

## Open questions for the user (to ask on return)

1. Approve base B over the judge's pick A, given the fork goal?
2. `apply` catches `behind` entries up to the lock (deviates from the earlier "never upgrade")?
3. Run spikes S1-S3 with the downloaded mise 2026.11.10 (blocked by the auto-mode classifier; needs the user's go-ahead)?
4. Install `PSToml` and `Microsoft.WinGet.Client` (CurrentUser) so the engine can parse TOML and the winget provider can be verified?
5. pyenv-win: remove or keep?
6. Track named machine selections in the repo, or keep them machine-local?
7. Group assignment of the 134 winget packages in the generated catalog: review the draft.
8. When to delete `install.ps1` and the `Install-*` helpers: after the first successful `ws apply`.

## Implementation reconciliation

- 2026-11-20 orchestrator: integration fixes (winstate.toml keeps only [providers] and [ignore]; fork-seam gate resolves .. paths; stdin broken pipe becomes provider-crash).
- 2026-11-20 review fix round (triage items 1-19). Accepted deviations:
  - Contract v1 changed (item 11, orchestrator-approved deviation from the frozen contract). The wire `LockEntry` has no `request_digest` or `resolved_on`; the engine stamps both when it writes the lock file. `resolve` is a required verb only when the manifest says `lock = "entries"`; appx has no `resolve`, and the `none` resolution value is gone. `restore` stays in the manifest schema as metadata only; the engine no longer parses it. `requires.commands` and elevation `forbidden` are removed. The provider context is `{protocol, elevated, cache_dir, data_dir}`; `run_id`, `arch`, `lock_dir` and `scripts_dir` are removed (the script provider reads `data_dir/scripts`).
  - Layout. `Types.ps1` became `engine/winstate.psm1`, which holds the classes and dot-sources the other engine files; ws.ps1, the tests (`using module`) and the elevated child load the engine only through it. Only classes in the root module file reach a `using module` caller. New files: `Json.ps1` (canonical JSON, sha256 and the atomic file write, shared with the providers), `Executor.ps1` (the wave executor, split out of Run.ps1) and `providers/ProviderHost.ps1` (stdin, verb dispatch, per-entry failure isolation, stream hygiene and stdout for the official providers, whose verb functions now return result items). `contract/providers/` is deleted.
  - CLI. ws.ps1 offers each `Invoke-Ws<Verb>` function's parameters as the verb's command line (dynamic parameters), so PowerShell's binder reports unknown or missing parameters. `ws upgrade` ids must look like entry ids.
  - Provider requires. A provider's `requires.entries` is folded into each catalog entry's `requires` once, in ConvertTo-Catalog.
  - mise. An installed tool that the generated fragment does not declare probes as `missing` (detail "installed, not declared"); apply declares it without reinstalling, so removals that require it wait for it. When mise is not installed, every mise entry probes as `missing`.
  - PATH. New catalog entry `script:mise-shims-path` (group core) puts `%LOCALAPPDATA%\mise\shims` on the User PATH. Every winget entry declared absent because mise replaces it requires it. Provider env deltas are kept in arrival order and replayed by `Update-ProcessEnv -Deltas` after each wave and on the elevated side.
  - Exit code. A `skipped` step (it carries the provider's reason) does not make the run exit 1.
  - Elevation. The request file names providers; the elevated side resolves them through its own registry and never reads a manifest path from the file.
  - winget. No `-AcceptSourceAgreements` or `-AcceptPackageAgreements`: Microsoft.WinGet.Client at winget-cli tag v1.29.380 has neither (they arrive in winget-cli d9acda871, after that tag).
  - stage0. Takes `-Engine` (the engine directory inside the clone) and runs the clone's engine. Skips a winget install that `winget list --id X --exact` shows; installs PSToml `[0.5.0]` with `-TrustRepository`; launches pwsh with `-ExecutionPolicy Bypass`.
  - Debloat is opt-in (orchestrator decision, flagged to the user). `workstation`, and so `personal`, no longer select `debloat`; a machine opts in with `ws select add group:debloat`.
- 2026-11-20 review fix round 2 (triage2 items 1-14). Accepted deviations:
  - Ownership. A probe result of `missing` that carries a `version` means "installed, not yet managed" (the mise probe reports an undeclared tool this way). The ledger fold counts an install from such a state as `adopted`, not `owned`; the plan says "declare installed <v>" for it.
  - Skipped steps. In apply mode, a step whose entry's last ledger result was `skipped` for the same action is not planned again; a notice says so, `ws status` does not count it, and its dependants are blocked. `PlanInputs.LastOutcome` became `LastResult` (the last result event, so the action and reason are available).
  - Contract. `ApplyResult.artifacts` is removed; `capabilities.restore` is optional metadata. `ProviderManifest` no longer carries `Version`, `Protocols` or `Dir`; plan notices are plain strings.
  - Lock. `Test-LockEntrySame` compares the wire shape only; the upgrade plan checks freshness first. A resolved candidate gets its request digest only when the engine writes it.
  - Providers. The host parses the request as nested hashtables (`ConvertFrom-Json -AsHashtable`); providers read native keys with the indexer. A probe entry that throws becomes `unknown` in `Invoke-EachEntry`. Providers log with `Write-Information`, which the host routes to stderr.
  - script `pin: true` (item 14 choice). The lock version is the content hash of run.ps1, test.ps1 and inputs in the same checkout as the lock, so on a machine whose checkout matches the lock the provider runs exactly the locked version. When the scripts were edited after the lock, the step runs the edited scripts and reports `degraded` (see the follow-up below), and the probe reports `behind` until `ws upgrade`. This removes the "cannot pin" notice that every script install used to print.
  - Plan inputs. `New-PlanInputs` builds both apply and upgrade inputs (upgrade when candidates are given). `ws apply` marks the selection seen once the plan has printed, also when the user aborts.
  - stage0 asks the clone's engine for the selection path (`Get-StatePath (Get-StateDir)`) and skips `ws init` when a selection exists.
  - script `mise-shims-path` broadcasts `WM_SETTINGCHANGE` ("Environment") after writing the User PATH.
  - Data. Every `npm:` mise entry requires `mise:node` (as `go:` requires `mise:go` and `pipx:` requires `mise:uv`); a data test enforces it.
  - Not landed: item 13 (`Invoke-Waves` as named functions). The attempt had the same code size and 15 more lines in total, so it was reverted.
- 2026-11-20 orchestrator follow-up to the round-2 diff review:
  - Skipped steps are suppressed only while the entry's observed state and version equal the `before` recorded with the skipped result; any change (a new version, a reprovisioned package) plans the step again. Without this a skip could never clear.
  - script apply with a `target_version` that differs from the hash of the scripts on disk returns `degraded` with a reason instead of `done`, so the ledger and output show that the lock was not honored.
