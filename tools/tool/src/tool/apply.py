"""Verb orchestration: the only module that sequences effects. Everything it calls is a pure function (model, locks,
compile) or one boundary (loader, mise.py, native.py, deploy.py).

Order inside `apply` is fixed because the host decides what is on PATH:
  host packages -> refresh PATH (Windows) -> native managers -> tools -> dotfiles -> scripts.
Every step converges on its own, so rerunning after a crash repairs.
"""

from __future__ import annotations

import os
import platform
import secrets
import sys
from collections.abc import Sequence
from dataclasses import dataclass
from enum import IntEnum
from pathlib import Path

from .compile import fragment
from .host import Family, Host, host_from
from .identity import Identity, MachineName, derive, name_conflict
from .loader import (
    MachineState,
    ToolConfig,
    load_catalog,
    load_host_lock,
    load_machine_state,
    load_seen,
    load_selection,
    load_tool_config,
    os_machine_id,
    repo_root,
    selection_path,
    state_dir,
    tracked_machine,
    write_machine_state,
)
from .locks import HostLock, Resolution, Warn, Withheld
from .model import Catalog, LockMode, Seen, Selection


class Exit(IntEnum):
    OK = 0
    ERROR = 1
    ACTIONABLE = 2  # `status`: something is missing, new or (mode exact) differs
    DEGRADED = 3  # `apply` finished, but a pinned version was gone from its source


@dataclass(frozen=True, slots=True)
class Context:
    repo: Path  # the checkout
    env_dir: Path  # repo/env: the user's files
    state_dir: Path  # ~/.config/tool: machine.toml, selection.toml, seen.toml, deployed.json
    identity: Identity | None  # None before `init`
    cfg: ToolConfig
    catalog: Catalog
    selection: Selection
    seen: Seen
    host: Host
    lock: HostLock
    mode: LockMode  # effective: --mode > selection > env/tool.toml
    warnings: tuple[str, ...]  # stale selection names: reported, never fatal


def load_context(*, mode_override: LockMode | None = None) -> Context:
    """Read-only: this host, and every file the model needs. Verbs that run mise build their `Mise` themselves."""
    termux = "TERMUX_VERSION" in os.environ or Path("/data/data/com.termux/files/usr").is_dir()
    system = platform.system()
    osr = platform.freedesktop_os_release() if system == "Linux" and not termux else {}
    host = host_from(system, osr, termux=termux)
    home = Path.home()
    repo = repo_root(os.environ, home)
    env_dir, sdir = repo / "env", state_dir(home)
    cfg = load_tool_config(env_dir)
    if cfg.registries:
        raise NotImplementedError("registries: registry.sync and registry.merge are stubs")
    catalog = load_catalog(env_dir, cfg)
    machine = load_machine_state(sdir / "machine.toml")
    identity = machine.identity if machine is not None else None
    name = identity.name if identity is not None else None
    selection, warnings = load_selection(selection_path(env_dir, sdir, name), identity.text if identity else "", catalog)
    return Context(
        repo=repo,
        env_dir=env_dir,
        state_dir=sdir,
        identity=identity,
        cfg=cfg,
        catalog=catalog,
        selection=selection,
        seen=load_seen(sdir / "seen.toml"),
        host=host,
        lock=load_host_lock(env_dir / "host.lock"),
        mode=mode_override or selection.lock_mode or cfg.lock_mode,
        warnings=warnings,
    )


def compile_text(ctx: Context, host: Host | None = None) -> str:
    """The fragment this (or any) host would get, with nothing written. No probe runs, so host packages read as a
    fresh machine would get them; `status` must recompile with the real probe instead."""
    return fragment(
        ctx.catalog,
        ctx.selection,
        host if host is not None else ctx.host,
        ctx.lock,
        {},
        ctx.mode,
        min_mise=ctx.cfg.mise,
        plugins=ctx.cfg.plugins,
    )


def apply(ctx: Context, *, dry_run: bool = False) -> Exit:
    """
    0. ensure_mise: `mise --version` == cfg.mise, else `mise self-update <cfg.mise>` (Termux: a floor; warn).
    1. write the fragment for a fresh machine (`compile.fragment` with no probe), then probe:
         installed = locks.installed_on(desired, host, mise.packages_status() + native rows, <manager order>)
    2. requests = locks.requests_for(desired, host, lock, installed, mode)
       policies = locks.unoffered_policies(desired, host, cfg.unoffered)
       requests, shortfalls = locks.probe_before_pin(requests, installed, <source offers version?>, policies)
       rewrite the fragment; shortfalls are `degraded`/`unsatisfiable`, `ahead-of-lock` requests are reported.
       Each `Withheld` goes to a `locks.Resolve`: the prompt on a TTY, else `unattended`. A withheld package is a
       warning; it never sets a failing exit.
    3. copy env/mise.lock -> <mise config dir>/mise.lock (one way, a plain copy on every OS).
    4. mise.packages_apply(). No retry loop: no pin reaches mise that its source no longer offers.
    5. refresh_env(); native managers for the compiled native requests; mise.install_locked(); deploy; scripts in
       catalog order under `mise exec` (`test` exits 0 -> skip; else `run`; 3010 -> reboot note).
    6. post-probe; locks.record_first_seen; loader.write_host_lock (prunes orphans) when the lock changed.
    7. on a TTY: offer(). List changed tracked files (`git status --porcelain env/`). Nothing is ever committed.

    dry_run: nothing is written outside a temp dir; mise steps pass --dry-run; native, deploy and scripts only report.
    """
    raise NotImplementedError


def unattended(_: Withheld) -> Resolution:
    """The `locks.Resolve` off a TTY: never prompt, only warn."""
    return Warn()


def refresh_env() -> None:
    """Windows only: an installer never refreshes the running process's PATH. Rebuild it from the registry (machine
    then user, %VARS% expanded) and keep entries the current PATH had that the registry lacks."""
    if sys.platform != "win32":
        return
    raise NotImplementedError


def status(ctx: Context) -> Exit:
    """Read-only; exit 2 when actionable. Tools: mise.tools_missing(). Host packages: installed against accepted,
    `ahead-of-lock`, and `model.unmanaged` hand installs. New: model.pending. Stale: recompile with the real probe and
    compare with the deployed fragment; byte-compare the deployed mise.lock. Edited: the deploy manifest."""
    raise NotImplementedError


def lock(ctx: Context, *, check: bool = False, accept: Sequence[str] | None = None) -> Exit:
    """Tools: compile_universe into ~/.cache/tool/universe/mise.toml, then mise.lock_universe (or lock_check; CI runs
    that). `--accept [item..]` records what is installed as accepted. `lock` never moves a host entry on its own."""
    raise NotImplementedError


def upgrade(ctx: Context, targets: Sequence[str], *, everything: bool = False) -> Exit:
    """No targets: preview only. With targets or --all: tools -> mise.lock_universe(bump=...); mise-driven host packages
    -> request latest, packages_upgrade, probe, record; native -> manager.upgrade, record. `lock = "ignore"` sources
    are skipped. The changed env/mise.lock and env/host.lock stay in the working tree for the user to commit."""
    raise NotImplementedError


def use(ctx: Context, refs: Sequence[str]) -> Exit:
    raise NotImplementedError("selection += refs (an unknown id names the catalog file to edit); then offer to apply")


def skip(ctx: Context, refs: Sequence[str]) -> Exit:
    raise NotImplementedError("selection.skip += refs; seen += refs; nothing installed is ever removed")


def offer(ctx: Context) -> Exit:
    raise NotImplementedError("each model.pending: (a)dd / (n)ot now -> seen / (s)kip forever -> skip. TTY only; else list")


def init(ctx: Context, name: MachineName, *, reclaim: bool) -> Exit:
    """Claim `<name>-<6 hex>` for this machine, then (a stub still) pick presets and add-ons, write the selection
    with `machine` set to the identity, and mark every item that applies here as seen."""
    path = ctx.state_dir / "machine.toml"
    stored = load_machine_state(path)
    os_id = os_machine_id(termux=ctx.host.family is Family.TERMUX)
    if os_id is not None:
        state = MachineState(derive(name, os_id), None)
    else:  # generated once: a rename or a second `init` keeps the hash
        random_id = stored.random_id if stored is not None and stored.random_id is not None else secrets.token_hex(16)
        state = MachineState(derive(name, random_id), random_id)
    conflict = name_conflict(state.identity, tracked_machine(ctx.env_dir, name), reclaim=reclaim)
    if conflict is not None:
        print(conflict, file=sys.stderr)
        return Exit.ERROR
    write_machine_state(path, state)
    raise NotImplementedError("pick presets + add-ons; write selection; mark every item that applies here as seen")
