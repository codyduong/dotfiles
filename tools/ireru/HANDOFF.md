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
- **Not built:** anything that touches the machine. `mise.py`, `native.py`, `deploy.py`, `registry.py`, `apply.apply` and
  the interactive verbs (`use`, `skip`, `offer`, and `init` after it stores and prints the machine code) are stubs that raise `NotImplementedError`. Nothing has been
  installed. No spike has run.

## Checks

From `tools/ireru/`:

```
uv run --no-project --with mypy --with pytest python -m pytest -q
uv run --no-project --with mypy --with pytest python -m mypy
```

Never use plain `uv run`, which creates a `.venv` and `uv.lock`. Last result: 110 passed, 1 skipped; mypy strict clean on
26 files.

## Next

1. Write the plan doc for the install step and get the user's approval. It covers spikes S1 to S3 (universe lock end to
   end, superset lock under `--locked`, request binding), then `mise.py` and `apply.apply` against the golden files.
2. Spikes S1 to S13 need the user's approval. The auto-mode classifier has blocked running a downloaded mise, so the user
   may need to run those steps.
3. On the first successful apply: remove pyenv-win, then delete `install.ps1` and `windows/winstate/`.

## Open user decisions

- Tracked machine selections: keep the one lookup rule (`env/machines/<code>.toml` if present, else the local file) or
  pick one location. This is open question 2 in the design.
- Deferred: an unmanaged-tool alias or reconcile map, and detection of multiple installs of one tool.
