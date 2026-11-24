"""Verb orchestration: the only module that sequences effects. Everything it calls is a pure function (model,
locks, compile) or one boundary object (Mise, NativeManager, deploy, loader writers).

Call chain for the dominant verb: cli.main -> apply.apply -> {model.resolve, locks.requests_for, compile.compile_machine,
Mise, native, deploy}. Three files deep.

Ordering is fixed and explicit because the host decides what is on PATH:
  host packages (winget/apt/...) -> refresh PATH (Windows) -> native managers -> tools -> dotfiles -> scripts.
It is the install.ps1 failure mode solved on our side: mise documents that it does not refresh the Windows PATH after
winget [S:package_plugin.rs:228-237]; one Python process can, between steps, with no second run.

Every step converges on its own (rerun after a crash repairs); the tracked files are written atomically, in the checkout.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from enum import IntEnum, StrEnum
from pathlib import Path

from .host import Host
from .loader import ToolConfig
from .locks import HostLock
from .mise import Mise
from .model import Catalog, LockMode, Seen, Selection


class Exit(IntEnum):
    OK = 0
    ERROR = 1
    ACTIONABLE = 2  # `status`: something is missing, new or (mode exact) differs
    DEGRADED = 3  # `apply` finished but a pinned version was unavailable and we fell back, or could not (exact)


class RowState(StrEnum):
    OK = "ok"
    MISSING = "missing"
    NEW = "new"  # in the repo, applies here, never offered
    DIFFERS = "differs"  # installed version != accepted (info in (a), actionable in (b))
    UNLOCKED = "unlocked"  # no accepted version yet; apply records one
    UNENFORCEABLE = "unenforceable"  # rolling source in mode (b): recorded, cannot be pinned
    DEGRADED = "degraded"  # pinned version unavailable, installed latest instead ((a))
    UNSATISFIABLE = "unsatisfiable"  # pinned version unavailable and mode forbids falling back ((b))
    STALE = "stale"  # generated machine file or deployed lock differs from a fresh compile
    EDITED = "edited"  # a copied dotfile was edited on this machine


@dataclass(frozen=True, slots=True)
class Row:
    subject: str
    state: RowState
    detail: str = ""


@dataclass(frozen=True, slots=True)
class Report:
    rows: tuple[Row, ...]
    dirty_tracked: tuple[str, ...] = ()  # tracked files the run changed in the checkout; the user commits

    def exit(self, *, verb: str) -> Exit:
        raise NotImplementedError("DEGRADED/UNSATISFIABLE -> 3; status: MISSING/NEW/STALE (+DIFFERS in exact) -> 2")


@dataclass(frozen=True, slots=True)
class Context:
    repo: Path  # the checkout; found by host.repo_root()
    env_dir: Path  # repo/env: the user's files
    state_dir: Path  # ~/.config/tool: selection.toml, seen.toml, deployed.json
    cfg: ToolConfig
    catalog: Catalog
    selection: Selection
    seen: Seen
    host: Host
    mise: Mise
    lock: HostLock
    mode: LockMode  # effective: --mode > selection > env/tool.toml


def load_context(*, mode_override: LockMode | None = None) -> Context:
    raise NotImplementedError("host.detect(); host.repo_root(); loader.*; locks.load_host_lock; effective_mode")


def apply(ctx: Context, *, dry_run: bool = False) -> Report:
    """
    0. ensure_mise: `mise --version` == cfg.mise, else `mise self-update <cfg.mise>` (Termux: floor only; warn).
    1. desired = model.resolve(catalog, selection, host)
    2. PROBE   reqs = locks.requests_for(desired, host, plugin_pins, lock, installed={}, mode)
               write machine fragment  <mise config dir>/conf.d/50-tool-generated.toml   (compile.render_machine)
               installed = mise.packages_status() + native.installed()                    # versions, not states
    3. DECIDE  reqs = locks.requests_for(..., installed, mode); rewrite the fragment.     # pure: see locks.decide
    4. copy env/mise.lock -> <mise config dir>/mise.lock      (repo -> machine, one way; a plain file copy on every OS)
    5. mise.packages_apply(); re-probe. For each Pinned(retry_unpinned=True) still missing: request := Latest, rewrite,
       apply once more, row DEGRADED. For retry_unpinned=False: row UNSATISFIABLE, continue with the rest.     [S8]
    6. host.refresh_env()          # Windows: pick up what winget just put on PATH
    7. native managers (pkg, psgallery) for compile_machine(...).native, same retry rule
    8. mise.install_locked()       # tools: always exactly mise.lock. Missing entry => "run `tool lock`" (CI should have caught it)
    9. deploy.deploy(compiled.deploy, ...)
   10. scripts, in catalog order, under mise.exec: `test` exits 0 -> skip; else `run`; 3010 -> reboot note
   11. post-probe; locks.record_first_seen for non-ignored packages; write env/host.lock in the checkout if it changed
   12. if stdout is a TTY: offer(); then Report(dirty_tracked = `git status --porcelain env/`). Nothing is ever committed.

    dry_run: steps 2-3 write nothing outside a temp dir; 5 and 8 pass --dry-run; 7/9/10 only report; 11 does not write.
    """
    raise NotImplementedError


def status(ctx: Context) -> Report:
    """Read-only comparison; exit 2 when actionable. Tools: mise.tools_missing(). Host packages: installed vs accepted
    (OK | MISSING | DIFFERS | UNLOCKED | UNENFORCEABLE). NEW: locks/model.pending. STALE: recompile and compare text with
    the machine fragment, and byte-compare the deployed mise.lock with env/mise.lock. EDITED: deploy manifest."""
    raise NotImplementedError


def lock(ctx: Context, *, check: bool = False, accept: Sequence[str] | None = None) -> Report:
    """Tools: compile_universe -> ~/.cache/tool/universe/mise.toml; `mise.lock_universe` (or `lock_check` with --check; CI runs
    that). Host: `--accept [item..]` records what is installed as the accepted version (e.g. after a self-update you want
    to keep). `lock` never moves a host entry on its own."""
    raise NotImplementedError


def upgrade(ctx: Context, targets: Sequence[str], *, everything: bool = False) -> Report:
    """No targets: preview only. Tools: mise.bump_preview(). Host: `mise bootstrap packages upgrade --dry-run` text,
    passed through (mise's own words), plus the lock diff it would cause.
    With targets (item ids, or --all): tools -> mise.lock_universe(bump=keys); host (mise-driven) -> a fragment with these
    keys as Latest, `packages_upgrade(keys)`, probe, write the installed version into host.lock; native -> manager.upgrade;
    `lock = "ignore"` sources are skipped with a note. Then the tail of `apply` (install_locked) converges the machine.
    The tracked changes (env/mise.lock, env/host.lock) are left in the working tree for the user to review and commit."""
    raise NotImplementedError


def use(ctx: Context, refs: Sequence[str]) -> Report:
    raise NotImplementedError("selection += refs (unknown ids are an error naming the catalog file to edit); then offer to apply")


def skip(ctx: Context, refs: Sequence[str]) -> Report:
    raise NotImplementedError("selection.skip += refs; seen += refs; removal of installed things is never automatic")


def offer(ctx: Context) -> Report:
    raise NotImplementedError("for each model.pending: (a)dd / (n)ot now -> seen / (s)kip forever -> skip. TTY only; else list")


def init(ctx: Context) -> Report:
    raise NotImplementedError("pick presets + add-ons; write selection; mark every item that applies here as seen")


def compile_text(ctx: Context, host: Host | None = None) -> str:
    """Debug and CI seam: the fragment this (or any) host would get, printed, nothing written. `compile --host termux` on
    any machine is how a catalog edit is checked for every OS."""
    raise NotImplementedError
