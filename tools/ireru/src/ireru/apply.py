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
from .identity import MachineCode, derive
from .loader import (
    IreruConfig,
    load_catalog,
    load_host_lock,
    load_machine_code,
    load_seen,
    load_selection,
    load_ireru_config,
    os_machine_id,
    repo_root,
    selection_path,
    state_dir,
    write_machine_code,
)
from .locks import HostLock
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
    state_dir: Path  # ~/.config/ireru: machine.toml, selection.toml, seen.toml, deployed.json
    code: MachineCode | None  # None before `init`
    cfg: IreruConfig
    catalog: Catalog
    selection: Selection
    seen: Seen
    host: Host
    lock: HostLock
    mode: LockMode  # effective: --mode > selection > env/ireru.toml
    warnings: tuple[str, ...]  # stale selection names: reported, never fatal


def _stored_code(path: Path) -> MachineCode | None:
    try:
        return load_machine_code(path)
    except ValueError as e:  # a TOML syntax error is a ValueError too
        raise ValueError(f"{path}: {e}. Run `ireru init` to replace it.") from e


def load_context(*, mode_override: LockMode | None = None, read_code: bool = True) -> Context:
    """Read-only: this host, and every file the model needs. Verbs that run mise build their `Mise` themselves.
    `read_code=False` (`init`) leaves machine.toml unread, so a broken one cannot block the verb that rewrites it."""
    termux = "TERMUX_VERSION" in os.environ or Path("/data/data/com.termux/files/usr").is_dir()
    system = platform.system()
    osr = platform.freedesktop_os_release() if system == "Linux" and not termux else {}
    host = host_from(system, osr, termux=termux)
    home = Path.home()
    repo = repo_root(os.environ, home)
    env_dir, sdir = repo / "env", state_dir(home)
    cfg = load_ireru_config(env_dir)
    if cfg.registries:
        raise NotImplementedError("registries: registry.sync and registry.merge are stubs")
    catalog = load_catalog(env_dir, cfg)
    code = _stored_code(sdir / "machine.toml") if read_code else None
    selection, warnings = load_selection(selection_path(env_dir, sdir, code), code, catalog)
    return Context(
        repo=repo,
        env_dir=env_dir,
        state_dir=sdir,
        code=code,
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
        ctx.cfg.unoffered,
        min_mise=ctx.cfg.mise,
        plugins=ctx.cfg.plugins,
    )


def apply(ctx: Context, *, dry_run: bool = False) -> Exit:
    """Converge this machine on its compiled fragment. Not built yet."""
    raise NotImplementedError


def refresh_env() -> None:
    """Windows only: rebuild this process's PATH from the registry after an installer changed it. Not built yet."""
    if sys.platform != "win32":
        return
    raise NotImplementedError


def status(ctx: Context) -> Exit:
    """Read-only; exit 2 when something is missing, new, stale or (mode exact) differs. Not built yet."""
    raise NotImplementedError


def lock(ctx: Context, *, check: bool = False, accept: Sequence[str] | None = None) -> Exit:
    """Refresh env/mise.lock for every OS family; `--accept` records installed host versions. Not built yet."""
    raise NotImplementedError


def upgrade(ctx: Context, targets: Sequence[str], *, everything: bool = False) -> Exit:
    """No targets: preview. With targets or --all: upgrade, then rewrite both locks for the user to commit. Not built
    yet."""
    raise NotImplementedError


def use(ctx: Context, refs: Sequence[str]) -> Exit:
    raise NotImplementedError("selection += refs (an unknown id names the catalog file to edit); then offer to apply")


def skip(ctx: Context, refs: Sequence[str]) -> Exit:
    raise NotImplementedError("selection.skip += refs; seen += refs; nothing installed is ever removed")


def offer(ctx: Context) -> Exit:
    raise NotImplementedError("each model.pending: (a)dd / (n)ot now -> seen / (s)kip forever -> skip. TTY only; else list")


def init(ctx: Context) -> Exit:
    """Give this machine its code and print it. Picking presets and add-ons and writing the selection: not built yet.

    A stored code always wins, so only the first run, or one that replaces a broken machine.toml, derives one."""
    path = ctx.state_dir / "machine.toml"
    try:
        code = load_machine_code(path)
    except ValueError as e:  # a TOML syntax error is a ValueError too
        print(f"warning: replacing {path}, which does not parse: {e}", file=sys.stderr)
        code = None
    if code is None:
        os_id = os_machine_id(termux=ctx.host.family is Family.TERMUX)
        code = derive(os_id) if os_id is not None else MachineCode(secrets.token_hex(3))
        write_machine_code(path, code)
    print(f"this machine is {code}")
    raise NotImplementedError("pick presets + add-ons; write selection; mark every item that applies here as seen")
