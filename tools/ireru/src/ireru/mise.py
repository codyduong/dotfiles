"""Every invocation of mise: the whole mise CLI contract, as compile.py is the whole config contract.

The surface: `install --locked`, `ls --missing --json`, `lock` (run in the universe dir), `bootstrap packages
status|apply|upgrade`, `exec`, `--version`, `self-update`. The packages commands are the youngest surface, so they
stay in one class with a native executor per manager as the fallback. Results are parsed into the types below; no
JSON dict leaves this module.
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
        """`exe` is an absolute path, never looked up on PATH: an older mise may come first there."""
        self.exe, self.config_dir, self.env = exe, config_dir, env

    def version(self) -> str:
        raise NotImplementedError("`mise --version` -> '2026.11.12 windows-x64 (...)' -> first token")

    # ---- tools: the stable core ------------------------------------------------------------------

    def install_locked(self, *, dry_run: bool = False) -> int:
        raise NotImplementedError("env MISE_LOCKED=1; `mise install --locked` (+ `--dry-run-code`: exit 1 = would install)")

    def tools_missing(self) -> tuple[str, ...]:
        raise NotImplementedError("`mise ls --missing --json` -> tool names")

    def lock_universe(self, universe_dir: Path, tracked_lock: Path, platforms: Sequence[str], *, bump: Sequence[str] | None = None) -> tuple[LockChange, ...]:
        """Refresh the ONE tracked lock for every OS family.

        copy tracked_lock -> universe_dir/mise.lock (keeps existing versions: `mise lock` preserves matching entries)
        run in cwd=universe_dir with MISE_TRUSTED_CONFIG_PATHS=universe_dir:
            mise lock --platform <platforms>  [--bump <tools..>]  --json
        copy universe_dir/mise.lock back -> tracked_lock (atomic). Writes into the checkout, never a deployed copy.
        """
        raise NotImplementedError

    def bump_preview(self, universe_dir: Path) -> tuple[LockChange, ...]:
        raise NotImplementedError("`mise lock --bump --dry-run --json` in the universe dir: the upgrade candidates")

    def lock_check(self, universe_dir: Path) -> tuple[str, ...]:
        raise NotImplementedError("`mise lock --check --json`: CI gate; problems per tool/platform")

    # ---- host packages: the young surface, kept behind this one class ---------------------------

    def packages_status(self) -> tuple[PkgState, ...]:  # unscoped keys: locks.installed_on maps them
        raise NotImplementedError("`mise bootstrap packages status --json` -> {manager: {available, packages: [...]}}")

    def packages_apply(self, *, dry_run: bool = False) -> int:
        raise NotImplementedError("`mise bootstrap packages apply --yes [--dry-run]`")

    def packages_upgrade(self, keys: Sequence[str], *, dry_run: bool = False) -> int:
        raise NotImplementedError("`mise bootstrap packages upgrade --yes [manager:package..]`")

    # ---- misc -----------------------------------------------------------------------------------

    def exec(self, argv: Sequence[str]) -> int:
        raise NotImplementedError("`mise exec -- <argv>`: scripts see mise tools on PATH")

    def self_update(self, version: str) -> None:
        raise NotImplementedError("`mise self-update <version> --yes`; refused on package-manager installs: report only")
