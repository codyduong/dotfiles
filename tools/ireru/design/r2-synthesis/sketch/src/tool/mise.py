"""Every invocation of mise. This module is the whole mise CLI contract; compile.py is the whole config contract.

If a mise release changes anything this tool relies on, the fix is in these two files and a golden test fails
first. The surface, with why each piece is expected to stay put (evidence in design.md, "The mise surface"):

  mise install --locked  [--dry-run-code]   tools phase. Documented quick start of the lockfile feature.
  mise ls --missing --json                  tools that are requested and not installed. Long-standing; IDE plugins use it.
  mise lock [--platform P,..] [--bump [T..]] [--dry-run --json] [--check]
                                            run with cwd = the universe dir (project scope: documented path
                                            mise.toml -> mise.lock beside it).
  mise bootstrap packages status --json     host packages: state and installed version, per manager. Isolated: the
  mise bootstrap packages apply --yes [-n]  youngest surface (stable since 2026.7.4). If it churns, this class is the
  mise bootstrap packages upgrade --yes [keys..]  one place to adapt, and a native executor per manager is the fallback.
  mise exec -- <cmd>                        run scripts with tools on PATH.
  mise --version, mise self-update <v> --yes  pin enforcement (not on Termux, where pkg owns mise).
  env: MISE_LOCKED=1, MISE_TRUSTED_CONFIG_PATHS=<universe dir>, MISE_GLOBAL_CONFIG_FILE is NOT used.

NOT used, on purpose: bare `mise bootstrap` (21 steps, most are not ours), --from/--adopt/--config-dir, dotfile
groups, [bootstrap.mise_shell_activate], env/miserc/auto_env, tasks and hooks, `mise use`, `mise upgrade`.

All results are parsed into the domain types below. No JSON dict leaves this module.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

PkgStateName = Literal[
    "installed", "missing", "version_mismatch", "needs_repair", "absent", "unexpectedly_installed", "skipped", "error"
]


class MiseError(Exception):
    pass


@dataclass(frozen=True, slots=True)
class PkgState:
    key: str  # "winget:Git.Git": manager prefix + package, as declared
    state: PkgStateName
    installed: str | None
    available: bool  # False: the manager does not exist on this host (reported `skipped`)


@dataclass(frozen=True, slots=True)
class LockChange:
    tool: str
    old: tuple[str, ...]
    new: tuple[str, ...]


class Mise:
    def __init__(self, exe: Path, config_dir: Path, env: Mapping[str, str]) -> None:
        """`exe` is an absolute path: never trust PATH. On the primary Windows machine an old winget mise
        (2026.4.0, no `bootstrap` command) is earlier on PATH than the pinned one in ~/.local/bin."""
        self.exe, self.config_dir, self.env = exe, config_dir, env

    def version(self) -> str:
        raise NotImplementedError("`mise --version` -> '2026.11.12 windows-x64 (...)' -> first token")

    # ---- tools: the stable core ------------------------------------------------------------------

    def install_locked(self, *, dry_run: bool = False) -> int:
        raise NotImplementedError("env MISE_LOCKED=1; `mise install --locked` (+ `--dry-run-code`: exit 1 = would install)")

    def tools_missing(self) -> tuple[str, ...]:
        raise NotImplementedError("`mise ls --missing --json` -> tool names. Spike S5: field names")

    def lock_universe(self, universe_dir: Path, tracked_lock: Path, platforms: Sequence[str], *, bump: Sequence[str] | None = None) -> tuple[LockChange, ...]:
        """Refresh the ONE tracked lock for every OS family.

        copy tracked_lock -> universe_dir/mise.lock (keeps existing versions: `mise lock` preserves matching entries)
        run in cwd=universe_dir with MISE_TRUSTED_CONFIG_PATHS=universe_dir:
            mise lock --platform <platforms>  [--bump <tools..>]  --json
        copy universe_dir/mise.lock back -> tracked_lock (atomic). Writes into the checkout, never a deployed copy.
        Spikes S1 (os filters + android platform), S2 (trust env var; global tools not pulled in).
        """
        raise NotImplementedError

    def bump_preview(self, universe_dir: Path) -> tuple[LockChange, ...]:
        raise NotImplementedError("`mise lock --bump --dry-run --json` in the universe dir: the upgrade candidates")

    def lock_check(self, universe_dir: Path) -> tuple[str, ...]:
        raise NotImplementedError("`mise lock --check --json`: CI gate; problems per tool/platform")

    # ---- host packages: the young surface, kept behind this one class ---------------------------

    def packages_status(self) -> tuple[PkgState, ...]:
        raise NotImplementedError("`mise bootstrap packages status --json` -> {manager: {available, packages: [...]}}")

    def packages_apply(self, *, dry_run: bool = False) -> int:
        raise NotImplementedError("`mise bootstrap packages apply --yes [--dry-run]`. Spike S8: does one failing pinned winget "
                                  "package stop the rest of its manager's batch? apply.py re-probes and retries either way.")

    def packages_upgrade(self, keys: Sequence[str], *, dry_run: bool = False) -> int:
        raise NotImplementedError("`mise bootstrap packages upgrade --yes [manager:package..]`")

    # ---- misc -----------------------------------------------------------------------------------

    def exec(self, argv: Sequence[str]) -> int:
        raise NotImplementedError("`mise exec -- <argv>`: scripts see mise tools on PATH")

    def self_update(self, version: str) -> None:
        raise NotImplementedError("`mise self-update <version> --yes`; refused on package-manager installs: report only")
