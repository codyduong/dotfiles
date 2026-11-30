# ireru: handoff

Where things stand, for the next session. The design contract is `design/r2-synthesis/design.md`. History and
rationale live there and in commit messages, not in a separate decision log.

## State (2026-11-30)

- **What it is:** a stdlib-only typed-Python catalog compiler in front of mise. It replaces `windows/scripts/install.ps1`
  and the PowerShell v1 under `windows/winstate/`, on Windows first, then Linux, macOS and Termux.
- **Where:** branch `ireru`, worktree `~/dotfiles-ireru`. Local only, never pushed.
- **Commits:**
  - `f7efffa`: pure core and v1 checkpoint.
  - `1ffa136`: fix rounds 2 to 4 and the identity cleanup.
  - `2835b51`: rename from the placeholder `tool`.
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
- **Not built:** `registry.py`; the `Apply? [y/N]` prompt and the end-of-apply `offer`; manager version ordering; a
  hand-install report for host packages; the PowerShell profile half of `bootstrap.ps1` (E2; M5 says the cache steps
  become script items).

## Checks

From `tools/ireru/`:

```
uv run --no-project --with mypy --with pytest python -m pytest -q
uv run --no-project --with mypy --with pytest python -m mypy
```

Never use plain `uv run`, which creates a `.venv` and `uv.lock`.

An end-to-end check without touching the machine: point `MISE_CONFIG_DIR`, `MISE_DATA_DIR`, `MISE_CACHE_DIR` and
`MISE_STATE_DIR` at a scratch dir, `HOME` and `USERPROFILE` at a scratch home that has `AppData/Local` (mise's sigstore
TUF cache lives there; without it every attested tool fails `mise lock`), `IRERU_HOME` at a checkout and `IRERU_MISE` at
a mise 2026.11.14, then `uv run --script tools/ireru/run.py lock` and `... apply --dry-run`.

## Next

1. Merge `ireru-engine` and `ireru-edges` (see State), then rerun the checks.
2. M2 and M3 on this machine: stage0 (or `IRERU_MISE`), `ireru lock`, `ireru init`, `ireru apply --dry-run`, `ireru apply`.
3. On the first successful apply: remove pyenv-win, then delete `install.ps1` and `windows/winstate/`.

## Open user decisions

- Tracked machine selections: keep the one lookup rule (`env/machines/<code>.toml` if present, else the local file) or
  pick one location. This is open question 2 in the design.
- Deferred: an unmanaged-tool alias or reconcile map, and detection of multiple installs of one tool.
