"""Verb orchestration: the only module that sequences effects. Everything it calls is a pure function (model, locks,
compile) or one boundary (loader, mise.py, native.py, deploy.py).

Order inside `apply` is fixed because the host decides what is on PATH:
  host packages -> refresh PATH (Windows) -> native managers -> tools -> dotfiles -> scripts.
Every step converges on its own, so rerunning after a crash repairs.
"""

from __future__ import annotations

import contextlib
import os
import platform
import secrets
import sys
import tempfile
from collections.abc import Collection, Iterator, Mapping, Sequence
from dataclasses import dataclass, replace
from enum import IntEnum
from pathlib import Path
from typing import Literal, assert_never

from .compile import (
    FRAGMENT,
    LOCK,
    Compiled,
    compile_machine,
    compile_universe,
    fragment,
    render_machine,
    render_universe,
    selection_label,
)
from .deploy import deploy
from .host import Family, Host, host_from, universe_hosts
from .identity import MachineCode, derive
from .kinds import Kind, PluginKind, Route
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
    tracked_changes,
    write_atomic,
    write_host_lock,
    write_machine_code,
    write_seen,
    write_selection,
)
from .locks import (
    Downgrade,
    HostLock,
    Installed,
    Latest,
    LockKey,
    Order,
    Pinned,
    Request,
    Shortfall,
    Withheld,
    accept_installed,
    installed_on,
    key_of,
    lock_key,
    probe_before_pin,
    record_first_seen,
    requests_for,
    satisfied,
    unoffered_policies,
    unversioned,
)
from .mise import LockChange, Mise, MiseError, exe_path
from .mise import config_dir as mise_config_dir
from .model import (
    Catalog,
    Desired,
    Found,
    GroupId,
    GroupRef,
    ItemId,
    ItemRef,
    LockMode,
    LockPolicy,
    Package,
    PkgId,
    PresetId,
    Ref,
    Seen,
    Selection,
    Tool,
    host_packages,
    pending,
    resolve,
    selected,
    unmanaged,
)
from .model import pending as model_pending
from .native import MANAGERS, NativeManager
from .parse import parse_ref, ref_text

Managers = Mapping[Kind, NativeManager]


class Exit(IntEnum):
    OK = 0
    ERROR = 1
    ACTIONABLE = 2  # `status`: something is missing, new or (mode exact) differs
    DEGRADED = 3  # `apply` finished, but a pinned version was gone from its source


@dataclass(frozen=True, slots=True)
class Context:
    repo: Path  # the checkout
    home: Path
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
        home=home,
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


def open_mise(ctx: Context) -> Mise:
    """The mise stage0 installed, reading the global config dir, run from ~/.cache/ireru, where no project config is."""
    cwd = ctx.home / ".cache" / "ireru"
    cwd.mkdir(parents=True, exist_ok=True)
    exe = exe_path(ctx.home, os.environ, termux=ctx.host.family is Family.TERMUX)
    if not exe.is_file():
        raise MiseError(f"no mise at {exe}: stage0 installs the pinned one there (or set IRERU_MISE)")
    return Mise(exe, mise_config_dir(ctx.home, os.environ), cwd)


REBOOT = 3010  # a script's `run` exit code: done, but a reboot finishes it


@dataclass(frozen=True, slots=True)
class _Plan:
    """One render of the machine fragment, and the requests behind it."""

    requests: Mapping[LockKey, Request]
    shortfalls: Mapping[LockKey, Shortfall]
    compiled: Compiled
    text: str


def _plan(
    ctx: Context, desired: Desired, lock: HostLock, installed: Mapping[LockKey, Installed], failed: Collection[LockKey] = ()
) -> _Plan:
    """`failed` holds the keys whose pinned version would not install: each is asked for again under its `unoffered`
    policy. `status` renders with no failures, so a clean apply leaves exactly the text `status` expects."""
    requests = requests_for(desired, ctx.host, lock, installed, ctx.mode, ctx.cfg.unoffered)
    policies = unoffered_policies(desired, ctx.host, ctx.cfg.unoffered)
    requests, short = probe_before_pin(requests, installed, lambda key, _: key not in failed, policies)
    compiled = compile_machine(desired, ctx.host, requests, ctx.cfg.plugins)
    text = render_machine(compiled, min_mise=ctx.cfg.mise, selection_label=selection_label(ctx.selection))
    return _Plan(requests, short, compiled, text)


def _unordered(kind: Kind | PluginKind, a: str, b: str) -> Order:
    """No manager's version order is built yet, so an installed version that is not the target is `ahead-of-lock`."""
    return Order.UNKNOWN


def _probe(ctx: Context, mise: Mise, managers: Managers, desired: Desired) -> dict[LockKey, Installed]:
    """What is installed of this machine's host packages, whatever the deployed fragment says. mise reports only the
    packages its config names, so the probe stages a fragment that names each one at `latest`."""
    latest: dict[LockKey, Request] = {lock_key(pkg, ctx.host): Latest("no-entry") for _, pkg in host_packages(desired)}
    probe = compile_machine(desired, ctx.host, latest, ctx.cfg.plugins)
    rows: list[tuple[Found, str | None]] = [*_native_rows(desired, managers)]
    if probe.packages:
        with tempfile.TemporaryDirectory(prefix="ireru-probe-") as tmp:
            write_atomic(Path(tmp) / FRAGMENT, render_machine(probe, min_mise=ctx.cfg.mise, selection_label="probe"))
            rows += [(s.found, s.version) for s in mise.staged(Path(tmp)).packages_status() if s.installed]
    return installed_on(desired, ctx.host, rows, _unordered)


def _native_rows(desired: Desired, managers: Managers) -> list[tuple[Found, str]]:
    """A manager that is not available yet (pwsh before the host phase installs it) reports nothing installed."""
    kinds = sorted({p.kind for _, p in host_packages(desired) if isinstance(p.kind, Kind) and p.info.route is Route.NATIVE})
    return [
        (Found(kind, PkgId(name)), version)
        for kind in kinds
        if managers[kind].available()
        for name, version in managers[kind].installed().items()
    ]


@contextlib.contextmanager
def _target(mise: Mise, dry_run: bool) -> Iterator[Mise]:
    """The mise that apply writes for: the real config dir, or for a dry run a scratch dir that is thrown away."""
    if not dry_run:
        yield mise
        return
    with tempfile.TemporaryDirectory(prefix="ireru-dry-run-") as tmp:
        yield mise.staged(Path(tmp))


def apply(ctx: Context, mise: Mise, managers: Managers, *, dry_run: bool = False, ask: bool = True) -> Exit:
    """Converge this machine on its compiled fragment, in the order the module docstring gives. On a terminal it asks
    before changing anything, then ends with `offer`; `ask=False` is for a caller that has asked already (`use`)."""
    tty = ask and not dry_run and _interactive()
    desired = resolve(ctx.catalog, ctx.selection, ctx.host)
    problems: list[str] = []
    _mise_version(ctx, mise, problems, dry_run=dry_run)
    installed = _probe(ctx, mise, managers, desired)
    plan = _plan(ctx, desired, ctx.lock, installed)
    _print_plan(ctx, plan, dry_run=dry_run)
    for key in unversioned(desired, ctx.host, installed):
        print(f"host packages: {key} is installed, but its manager reports no version: adopted; env/host.lock records none")
    tracked_lock = ctx.env_dir / "mise.lock"
    if plan.compiled.tools and not tracked_lock.exists():
        print("error: env/mise.lock is missing: run `ireru lock` first", file=sys.stderr)
        return Exit.ERROR
    if tty and input("Apply? [y/N] ").strip().lower() not in ("y", "yes"):
        print("nothing applied")
        return Exit.OK
    with _target(mise, dry_run) as target:
        if tracked_lock.exists():
            write_atomic(target.config_dir / LOCK, tracked_lock.read_bytes())
        plan = _host_packages(ctx, target, desired, installed, plan, problems, dry_run=dry_run)
        refresh_env()
        _native(ctx, managers, desired, installed, problems, dry_run=dry_run)
        if plan.compiled.tools:
            print("tools: mise install --locked" + (" --dry-run" if dry_run else ""))
            if (code := target.install_locked(dry_run=dry_run)) != 0:
                problems.append(f"tools: `mise install --locked` exited {code}")
    if plan.compiled.deploy:
        report = deploy(plan.compiled.deploy, ctx.repo, ctx.home, ctx.state_dir / "deployed.json", dry_run=dry_run)
        print(f"dotfiles: {report.linked} linked, {report.copied} copied, {report.unchanged} unchanged")
        for path in report.edited_here:
            print(f"dotfiles: kept {path}: edited on this machine (copy it into the checkout to keep it)")
    _scripts(ctx, mise, plan.compiled.scripts, problems, run=not dry_run)
    if dry_run:
        if seen := _first_sightings(ctx, desired, installed):
            print(f"host.lock: would record first sightings of what is installed now: {seen}")
    else:
        _finish(ctx, mise, managers, desired)
    verdict = _verdict(plan, problems)
    if tty and model_pending(ctx.catalog, ctx.selection, ctx.seen, ctx.host):
        offer(ctx)
    return verdict


def _mise_version(ctx: Context, mise: Mise, problems: list[str], *, dry_run: bool) -> None:
    """`[bootstrap] mise` is exact everywhere but Termux, where `pkg` owns mise and the pin is a floor (min_version)."""
    have = mise.version()
    if have == ctx.cfg.mise or ctx.host.family is Family.TERMUX:
        return
    if dry_run:
        print(f"mise: would self-update {have} -> {ctx.cfg.mise}")
    elif mise.self_update(ctx.cfg.mise) != 0:
        problems.append(f"mise: `mise self-update {ctx.cfg.mise}` failed on mise {have}; stage0 installs the pinned mise")


def _machine_name(ctx: Context) -> str:
    return f"{ctx.code or 'a machine without `ireru init`'} ({ctx.host.family}), host-lock mode {ctx.mode}"


def _print_plan(ctx: Context, plan: _Plan, *, dry_run: bool) -> None:
    c = plan.compiled
    pinned = sum(1 for v in c.packages.values() if v != "latest")
    print(f"Plan for {_machine_name(ctx)}" + (", dry run:" if dry_run else ":"))
    for label, count in (
        ("mise tools", f"{len(c.tools)}"),
        ("host packages", f"{len(c.packages)} ({pinned} pinned)"),
        ("native", f"{len(c.native)}"),
        ("dotfiles", f"{len(c.deploy)} roots"),
        ("scripts", f"{len(c.scripts)}"),
    ):
        print(f"  {label:<15}{count}")


def _host_packages(
    ctx: Context,
    mise: Mise,
    desired: Desired,
    installed: Mapping[LockKey, Installed],
    plan: _Plan,
    problems: list[str],
    *,
    dry_run: bool,
) -> _Plan:
    """winget stops its batch at the first package it cannot install (S8), and mise's error line names it. A pin whose
    version the source no longer offers is asked for again under its `unoffered` policy (latest: `degraded` or
    `unsatisfiable`; skip: withheld) and the batch reruns. Any other failure is an error. Every round adds a key to
    `failed` or stops, so the loop ends within one round per pin."""
    failed: set[LockKey] = set()
    while True:
        write_atomic(mise.config_dir / FRAGMENT, plan.text)
        if not plan.compiled.packages:
            break
        print("host packages: mise bootstrap packages apply" + (" --dry-run" if dry_run else ""))
        applied = mise.packages_apply(dry_run=dry_run)
        if applied.code == 0:
            break
        pins = {k for k, r in plan.requests.items() if isinstance(r, (Pinned, Downgrade))}
        newly: set[LockKey] = set()
        for f in applied.failed:
            key = key_of(desired, ctx.host, f.found)
            if f.version_gone and key in pins and key not in failed:
                newly.add(key)
            else:
                problems.append(f"host packages: {key or f'{f.found.kind}:{f.found.id}'} did not install: {f.found.kind} exit code {f.code}")
        if len(newly) < len(applied.failed):
            break
        if not newly:
            problems.append(f"host packages: `mise bootstrap packages apply` exited {applied.code}")
            break
        print(f"host packages: the pinned version of {', '.join(sorted(newly))} did not install; asking again")
        failed |= newly
        plan = _plan(ctx, desired, ctx.lock, installed, failed)
    for key, shortfall in sorted(plan.shortfalls.items()):
        print(f"host packages: {key} {shortfall.value}: its accepted version is gone from the source; latest instead")
    for key, req in sorted(plan.requests.items()):
        if isinstance(req, Withheld):
            print(
                f"warning: {key} is held to {req.gone}, which its source no longer offers: nothing installed. "
                "Fix env/host.lock with `ireru upgrade` or `ireru lock --accept`",
                file=sys.stderr,
            )
    return plan


def _native(
    ctx: Context,
    managers: Managers,
    desired: Desired,
    installed: Mapping[LockKey, Installed],
    problems: list[str],
    *,
    dry_run: bool,
) -> None:
    """Probed again here: the host phase may have just installed the manager (pwsh)."""
    here = {**installed, **installed_on(desired, ctx.host, _native_rows(desired, managers), _unordered)}
    for req in _plan(ctx, desired, ctx.lock, here).compiled.native:
        name = f"{req.kind}:{req.id}"
        key = key_of(desired, ctx.host, Found(req.kind, PkgId(req.id)))
        if key is not None and satisfied(here.get(key), req.request):
            continue
        manager = managers[req.kind]
        if not manager.available():
            problems.append(f"native: {name}: {req.kind} is not available on this machine")
        elif dry_run:
            print(f"native: would install {name} ({_request_label(req.request)})")
        else:
            outcome = manager.apply(req)
            print(f"native: {name} {outcome.installed or 'not installed'}: {outcome.detail}")
            if not outcome.ok:
                problems.append(f"native: {name}: {outcome.detail}")


def _request_label(req: Request) -> str:
    match req:
        case Pinned(version) | Downgrade(version):
            return version
        case Latest():
            return "latest"
        case Withheld(gone):
            return f"withheld: {gone} is gone"
        case _ as unreachable:
            assert_never(unreachable)


def _script_argv(ctx: Context, sid: str, stem: Literal["test", "run"]) -> list[str]:
    """env/scripts/<id>/{test,run}: `.ps1` on Windows, run by pwsh; `.sh` elsewhere."""
    if ctx.host.family is Family.WINDOWS:
        return ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(ctx.env_dir / "scripts" / sid / f"{stem}.ps1")]
    return ["sh", str(ctx.env_dir / "scripts" / sid / f"{stem}.sh")]


def _test(ctx: Context, mise: Mise, sid: str) -> bool:
    """A script's `test` exits 0 when it is satisfied, and changes nothing (the contract)."""
    refresh_env()  # an earlier script may have changed PATH
    return mise.exec(_script_argv(ctx, sid, "test")) == 0


def _scripts(ctx: Context, mise: Mise, scripts: Sequence[str], problems: list[str], *, run: bool) -> None:
    """In catalog order: `test`, then `run` and `test` again unless `run` exits 3010 (reboot needed). ireru never
    elevates: a script that needs admin elevates itself."""
    for sid in scripts:
        if _test(ctx, mise, sid):
            print(f"script {sid}: satisfied")
            continue
        if not run:
            print(f"script {sid}: would run")
            continue
        code = mise.exec(_script_argv(ctx, sid, "run"))
        if code == REBOOT:
            print(f"script {sid}: done; reboot to finish")
        elif code != 0:
            problems.append(f"script {sid}: run exited {code}")
        elif mise.exec(_script_argv(ctx, sid, "test")) != 0:
            problems.append(f"script {sid}: ran, but its test still fails")
        else:
            print(f"script {sid}: done")


def _first_sightings(ctx: Context, desired: Desired, installed: Mapping[LockKey, Installed]) -> str:
    seen = record_first_seen(ctx.lock, desired, ctx.host, installed).accepted
    return ", ".join(f"{key} {seen[key]}" for key in sorted(seen.keys() - ctx.lock.accepted.keys()))


def _finish(ctx: Context, mise: Mise, managers: Managers, desired: Desired) -> None:
    """Record first sightings, then leave the fragment `status` compiles from what is now installed. That render knows
    no failed pins: a withheld package is asked for again next run, and `status` shows it missing until the lock is
    fixed."""
    after = _probe(ctx, mise, managers, desired)
    lock = record_first_seen(ctx.lock, desired, ctx.host, after)
    if seen := _first_sightings(ctx, desired, after):
        write_host_lock(ctx.env_dir / "host.lock", lock, ctx.catalog)
        print(f"host.lock: recorded first sightings: {seen}")
    write_atomic(mise.config_dir / FRAGMENT, _plan(ctx, desired, lock, after).text)
    _print_tracked(ctx)


def _print_tracked(ctx: Context) -> None:
    if changes := tracked_changes(ctx.repo):
        print("Tracked files changed (review, then commit; ireru never commits):")
        for line in changes:
            print(f"  {line}")


def _verdict(plan: _Plan, problems: Sequence[str]) -> Exit:
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    if problems:
        return Exit.ERROR
    return Exit.DEGRADED if plan.shortfalls else Exit.OK


def refresh_env() -> None:
    """Windows only: rebuild this process's PATH from the registry (Machine, then User), so a program an installer
    just put on PATH is found by the next phase without a second run."""
    if sys.platform == "win32":
        import winreg

        parts: list[str] = []
        for root, sub in (
            (winreg.HKEY_LOCAL_MACHINE, r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"),
            (winreg.HKEY_CURRENT_USER, "Environment"),
        ):
            try:
                with winreg.OpenKey(root, sub) as key:
                    value, _ = winreg.QueryValueEx(key, "Path")
            except FileNotFoundError:  # no User Path yet
                continue
            parts.append(winreg.ExpandEnvironmentStrings(str(value)))
        os.environ["PATH"] = ";".join(p for p in parts if p)


def status(ctx: Context, mise: Mise, managers: Managers) -> Exit:
    """Read-only; exit 2 when something is missing, stale, unrecorded, new or (mode exact) differs. Hand installs and
    config.toml overrides are flagged but leave the exit alone: they may be deliberate. Only `apply` learns that a
    pinned version is gone (by trying), so here such a package reads `missing` with the pin it asks for."""
    desired = resolve(ctx.catalog, ctx.selection, ctx.host)
    installed = _probe(ctx, mise, managers, desired)
    plan = _plan(ctx, desired, ctx.lock, installed)
    rows: list[tuple[str, str]] = []
    for path, want in ((FRAGMENT, plan.text.encode("utf-8")), (LOCK, _read(ctx.env_dir / "mise.lock"))):
        if want is not None and _read(mise.config_dir / path) != want:
            rows.append(("stale", f"{mise.config_dir / path} (`ireru apply` rewrites it)"))
    tools = set(plan.compiled.tools)
    rows += [("missing", f"tool {r.key}@{r.version}") for r in mise.ls_global(missing=True) if r.key in tools]
    for key, req in sorted(plan.requests.items()):
        here = installed.get(key)
        if here is None:
            rows.append(("missing", f"{key} ({_request_label(req)})"))
        elif not satisfied(here, req):
            rows.append(("differs", f"{key}: installed {here.version}, wants {_request_label(req)}"))
    if seen := _first_sightings(ctx, desired, installed):
        rows.append(("unrecorded", f"{seen} (`ireru apply` records them)"))
    rows += [("script", f"{sid}: its test fails") for sid in plan.compiled.scripts if not _test(ctx, mise, sid)]
    if new := pending(ctx.catalog, ctx.selection, ctx.seen, ctx.host):
        rows.append(("new", f"{len(new)} items not offered yet: {', '.join(new)} (`ireru offer`)"))
    flags = _hand_flags(mise, desired, tools)
    print(f"Status of {_machine_name(ctx)}:")
    for state, what in [*rows, *flags]:
        print(f"  {state:<11}{what}")
    if not rows and not flags:
        print("  in sync")
    return Exit.ACTIONABLE if rows else Exit.OK


def _read(path: Path) -> bytes | None:
    return path.read_bytes() if path.exists() else None


def _hand_flags(mise: Mise, desired: Desired, tools: Collection[str]) -> list[tuple[str, str]]:
    """mise tools requested outside the fragment (config.toml, by hand). One this selection also asks for silently wins
    over the fragment (S4); one it does not is a hand install. Host packages installed by hand are not listed yet."""
    flags: list[tuple[str, str]] = []
    hand: list[Found] = []
    for row in mise.ls_global():
        if row.source is None or row.source.name == FRAGMENT.name:
            continue
        if row.key in tools:
            flags.append(("override", f"tool {row.key}: {row.source} overrides the generated request"))
        else:
            hand.append(Found(Kind.MISE, PkgId(row.key)))
    flags += [("hand", f"tool {f.id}: requested outside this selection") for f in unmanaged(desired, hand)]
    return flags


def _universe(ctx: Context) -> Path:
    """~/.cache/ireru/universe: outside every checkout, so no other mise config sits above it. It starts from the
    tracked lock, because `mise lock` keeps the versions it finds there."""
    universe = ctx.home / ".cache" / "ireru" / "universe"
    u = compile_universe(ctx.catalog, universe_hosts(), ctx.cfg.lock_platforms)
    write_atomic(universe / "mise.toml", render_universe(u, min_mise=ctx.cfg.mise))
    tracked = ctx.env_dir / "mise.lock"
    if tracked.exists():
        write_atomic(universe / LOCK, tracked.read_bytes())
    else:
        (universe / LOCK).unlink(missing_ok=True)
    return universe


def _print_changes(changes: Sequence[LockChange]) -> None:
    for c in changes:
        print(f"  {c.tool}: {', '.join(c.old) or '-'} -> {', '.join(c.new)}")


def lock(
    ctx: Context, mise: Mise, managers: Managers, *, check: bool = False, accept: Sequence[str] | None = None
) -> Exit:
    """Refresh env/mise.lock for every OS family; `--check` changes nothing. `--accept` records installed host versions
    (no keys: every host package of this machine); nothing else moves a host entry."""
    if accept is not None:
        return _accept(ctx, mise, managers, accept)
    universe = _universe(ctx)
    if check:
        return Exit.OK if mise.lock_check(universe) == 0 else Exit.ERROR
    changes = mise.lock(universe, ctx.cfg.lock_platforms)
    write_atomic(ctx.env_dir / "mise.lock", (universe / LOCK).read_bytes())
    print(f"env/mise.lock: {len(changes)} version changes")
    _print_changes(changes)
    _print_tracked(ctx)
    return Exit.OK


def _accept(ctx: Context, mise: Mise, managers: Managers, keys: Sequence[str]) -> Exit:
    desired = resolve(ctx.catalog, ctx.selection, ctx.host)
    mine = {lock_key(pkg, ctx.host) for _, pkg in host_packages(desired)}
    if unknown := [k for k in keys if k not in mine]:
        print(f"error: not a host package of this machine: {', '.join(unknown)}", file=sys.stderr)
        return Exit.ERROR
    installed = _probe(ctx, mise, managers, desired)
    lock = accept_installed(ctx.lock, desired, ctx.host, installed, [LockKey(k) for k in keys] if keys else mine)
    _record(ctx, lock)
    _print_tracked(ctx)
    return Exit.OK


def _record(ctx: Context, lock: HostLock) -> None:
    for key in sorted(k for k, v in lock.accepted.items() if v != ctx.lock.accepted.get(k)):
        print(f"host.lock: {key} = {lock.accepted[key]}")
    write_host_lock(ctx.env_dir / "host.lock", lock, ctx.catalog)


def upgrade(ctx: Context, mise: Mise, managers: Managers, targets: Sequence[str], *, everything: bool = False) -> Exit:
    """No targets: show candidates, change nothing. With items or --all: bump their tools in env/mise.lock, upgrade
    their host packages and record what installed in env/host.lock, for the user to commit. The next `apply` installs
    the bumped tools."""
    desired = resolve(ctx.catalog, ctx.selection, ctx.host)
    if not targets and not everything:
        return _upgrade_preview(ctx, mise, desired)
    if unknown := [t for t in targets if t not in ctx.catalog.items]:
        print(f"error: not a catalog item: {', '.join(unknown)}", file=sys.stderr)
        return Exit.ERROR
    items = [ctx.catalog.items[ItemId(t)] for t in targets]
    tools = sorted({src.id for item in items for h in universe_hosts() for src in item.sources_for(h) if isinstance(src, Tool)})
    if everything or tools:
        universe = _universe(ctx)
        changes = mise.lock(universe, ctx.cfg.lock_platforms, bump="all" if everything else tuple(tools))
        write_atomic(ctx.env_dir / "mise.lock", (universe / LOCK).read_bytes())
        print(f"env/mise.lock: {len(changes)} version changes (`ireru apply` installs them)")
        _print_changes(changes)
    packages = [p for r in desired if everything or r.item in targets for p in r.sources if isinstance(p, Package)]
    movable: list[Package] = []
    for p in packages:
        if p.lock is LockPolicy.IGNORE:
            print(f"upgrade: {p.kind}:{p.id} skipped: lock = \"ignore\" (it updates itself)")
        elif p.hand_pin is not None:
            print(f"upgrade: {p.kind}:{p.id} skipped: held by the catalog's version = \"{p.hand_pin}\"")
        else:
            movable.append(p)
    problems: list[str] = []
    hosted = [lock_key(p, ctx.host) for p in movable if p.info.route is not Route.NATIVE]
    if hosted:
        installed = _probe(ctx, mise, managers, desired)
        requests = {k: Latest("installed") if k in hosted else r for k, r in _plan(ctx, desired, ctx.lock, installed).requests.items()}
        compiled = compile_machine(desired, ctx.host, requests, ctx.cfg.plugins)
        write_atomic(mise.config_dir / FRAGMENT, render_machine(compiled, min_mise=ctx.cfg.mise, selection_label=selection_label(ctx.selection)))
        print("host packages: mise bootstrap packages upgrade " + " ".join(hosted))
        if (code := mise.packages_upgrade(hosted)) != 0:
            problems.append(f"host packages: `mise bootstrap packages upgrade` exited {code}")
    for p in movable:
        if p.info.route is Route.NATIVE and isinstance(p.kind, Kind):
            if not managers[p.kind].available():
                problems.append(f"native: {p.kind}:{p.id}: {p.kind} is not available on this machine")
                continue
            outcome = managers[p.kind].upgrade(p.id)
            print(f"native: {p.kind}:{p.id} {outcome.installed or 'not installed'}: {outcome.detail}")
            if not outcome.ok:
                problems.append(f"native: {p.kind}:{p.id}: {outcome.detail}")
    if movable:
        installed = _probe(ctx, mise, managers, desired)
        lock = accept_installed(ctx.lock, desired, ctx.host, installed, [lock_key(p, ctx.host) for p in movable])
        _record(ctx, lock)
        write_atomic(mise.config_dir / FRAGMENT, _plan(ctx, desired, lock, installed).text)
    _print_tracked(ctx)
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    return Exit.ERROR if problems else Exit.OK


def _upgrade_preview(ctx: Context, mise: Mise, desired: Desired) -> Exit:
    """Tools: `mise lock --bump --dry-run`. Host packages: mise's own `upgrade --dry-run`, against a staged fragment
    that names every package at `latest`. Native managers have no preview."""
    changes = mise.lock(_universe(ctx), ctx.cfg.lock_platforms, bump="all", dry_run=True)
    print(f"tools: {len(changes)} candidates")
    _print_changes(changes)
    latest: dict[LockKey, Request] = {lock_key(pkg, ctx.host): Latest("no-entry") for _, pkg in host_packages(desired)}
    staged = compile_machine(desired, ctx.host, latest, ctx.cfg.plugins)
    if staged.packages:
        print("host packages: mise bootstrap packages upgrade --dry-run")
        with tempfile.TemporaryDirectory(prefix="ireru-upgrade-") as tmp:
            write_atomic(Path(tmp) / FRAGMENT, render_machine(staged, min_mise=ctx.cfg.mise, selection_label="upgrade preview"))
            mise.staged(Path(tmp)).packages_upgrade([], dry_run=True)
    if staged.native:
        print(f"native: {len(staged.native)} packages, no preview")
    return Exit.OK


def _interactive() -> bool:
    """Prompts only on a terminal. Anywhere else a verb takes its default and says so. Windows calls the NUL device
    a tty too, so there the console itself must answer."""
    if not sys.stdin.isatty():
        return False
    if sys.platform != "win32":
        return True
    import ctypes
    import msvcrt

    handle = msvcrt.get_osfhandle(sys.stdin.fileno())
    return bool(ctypes.windll.kernel32.GetConsoleMode(handle, ctypes.byref(ctypes.c_ulong())))


def _shown(ctx: Context, path: Path) -> str:
    for base, prefix in ((ctx.repo, ""), (Path.home(), "~/")):
        if path.is_relative_to(base):
            return prefix + path.relative_to(base).as_posix()
    return str(path)


def _save(ctx: Context, sel: Selection | None, seen: Seen) -> Path:
    """Write the selection (None: leave it) and the history. Returns the selection's path."""
    path = selection_path(ctx.env_dir, ctx.state_dir, ctx.code)
    if sel is not None:
        write_selection(path, sel)
    if seen != ctx.seen:
        write_seen(ctx.state_dir / "seen.toml", seen)
    return path


def _known(cat: Catalog, ref: Ref) -> bool:
    match ref:
        case ItemRef(item):
            return item in cat.items
        case GroupRef(group):
            return group in cat.groups
        case _ as unreachable:
            assert_never(unreachable)


def _refs(ctx: Context, texts: Sequence[str]) -> tuple[Ref, ...] | None:
    """`lazygit` or `group:cli`, each checked against the catalog. None after printing every unknown one."""
    refs = tuple(dict.fromkeys(parse_ref(t) for t in texts))
    unknown = [r for r in refs if not _known(ctx.catalog, r)]
    for ref in unknown:
        if isinstance(ref, GroupRef):
            print(f"error: no group `{ref.group}`: groups are the files in env/catalog/", file=sys.stderr)
        else:
            print(f"error: `{ref.item}` is not in the catalog: add it to a file in env/catalog/, then run `ireru lock`", file=sys.stderr)
    return None if unknown else refs


def _items(cat: Catalog, refs: Sequence[Ref]) -> frozenset[ItemId]:
    return frozenset(selected(cat, Selection(machine=None, presets=(), add=tuple(refs), skip=(), lock_mode=None)))


def use(ctx: Context, refs: Sequence[str]) -> Exit:
    """Select items or groups on this machine (an explicit `use` also lifts a `skip`), then offer to apply."""
    parsed = _refs(ctx, refs)
    if parsed is None:
        return Exit.ERROR
    sel = ctx.selection
    new = replace(sel, add=(*sel.add, *(r for r in parsed if r not in sel.add)), skip=tuple(r for r in sel.skip if r not in parsed))
    seen = Seen(ctx.seen.offered | _items(ctx.catalog, parsed))
    path = _save(ctx, new, seen)
    print(f"use {' '.join(refs)}: wrote {_shown(ctx, path)}")
    active = selected(ctx.catalog, new)
    for ref in new.skip:  # skip beats add: an item under a skipped group stays skipped
        if still := sorted(_items(ctx.catalog, [ref]) & _items(ctx.catalog, parsed) - active.keys()):
            print(f"warning: {' '.join(still)} stays skipped by `{ref_text(ref)}` in skip; remove that entry to install it")
    if _interactive() and input("Apply now? [y/N] ").strip().lower() in ("y", "yes"):
        applied = replace(ctx, selection=new, seen=seen)
        return apply(applied, open_mise(applied), MANAGERS, ask=False)
    print("`ireru apply` installs it")
    return Exit.OK


def skip(ctx: Context, refs: Sequence[str]) -> Exit:
    """Never install these here, and never offer them again. Nothing installed is removed."""
    parsed = _refs(ctx, refs)
    if parsed is None:
        return Exit.ERROR
    sel = ctx.selection
    new = replace(sel, add=tuple(r for r in sel.add if r not in parsed), skip=(*sel.skip, *(r for r in parsed if r not in sel.skip)))
    path = _save(ctx, new, Seen(ctx.seen.offered | _items(ctx.catalog, parsed)))
    print(f"skip {' '.join(refs)}: wrote {_shown(ctx, path)}. Nothing installed is removed.")
    return Exit.OK


def offer(ctx: Context) -> Exit:
    """Ask once about each item that applies here and was never selected, skipped or offered. Off a terminal, list
    them and record nothing."""
    pending = model_pending(ctx.catalog, ctx.selection, ctx.seen, ctx.host)
    if not pending:
        print("nothing new to offer")
        return Exit.OK
    if not _interactive():
        print("not decided on this machine (`ireru use <id>` or `ireru skip <id>`):")
        for iid in pending:
            print(f"  {iid} ({ctx.catalog.items[iid].group})")
        return Exit.OK
    add: list[Ref] = []
    skipped: list[Ref] = []
    for iid in pending:
        item = ctx.catalog.items[iid]
        print(f"{iid} ({item.group})" + (f": {item.note}" if item.note else ""))
        answer = None
        while answer not in ("", "a", "n", "s"):
            answer = input("  (a)dd / (n)ot now / (s)kip forever [n]: ").strip().lower()
        if answer == "a":
            add.append(ItemRef(iid))
        elif answer == "s":
            skipped.append(ItemRef(iid))
    sel = ctx.selection
    new = replace(sel, add=(*sel.add, *add), skip=(*sel.skip, *skipped)) if add or skipped else None
    path = _save(ctx, new, Seen(ctx.seen.offered | frozenset(pending)))
    if new is not None:
        print(f"wrote {_shown(ctx, path)}")
    if add:
        print("`ireru apply` installs " + " ".join(ref_text(r) for r in add))
    return Exit.OK


def _pick(prompt: str, default: Sequence[str], choices: Sequence[str]) -> tuple[str, ...]:
    """Names separated by spaces or commas; enter takes the default, `none` picks nothing."""
    while True:
        answer = input(f"{prompt} [{' '.join(default) or 'none'}]: ").replace(",", " ").split()
        if not answer:
            return tuple(default)
        if answer == ["none"]:
            return ()
        if not (unknown := [a for a in answer if a not in choices]):
            return tuple(dict.fromkeys(answer))
        print(f"  not one of these: {' '.join(unknown)}")


def _listing(label: str, rows: Sequence[str]) -> None:
    for i, row in enumerate(rows):
        print(f"{label if i == 0 else '':<10}{row}")


def init(ctx: Context) -> Exit:
    """Give this machine its code, then pick presets and add-ons and write the selection. Every item that applies here
    is recorded as offered, so `offer` asks only about what arrives later.

    A stored code always wins, so only the first run, or one that replaces a broken machine.toml, derives one. Off a
    terminal: an existing selection is kept, and a new one gets the first preset in env/presets.toml."""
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
    ctx = replace(ctx, code=code)  # load_context did not read the code, so it read the local selection
    sel_path = selection_path(ctx.env_dir, ctx.state_dir, code)
    sel, warnings = load_selection(sel_path, code, ctx.catalog)
    if sel_path != ctx.state_dir / "selection.toml":
        for warning in warnings:
            print(f"warning: {warning}", file=sys.stderr)
    cat = ctx.catalog
    print(f"Host: {ctx.host.family} (tags: {' '.join(ctx.host.tags)})")
    in_presets = {g for p in cat.presets.values() for g in p.groups}
    here = {i.group for i in cat.items.values() if i.sources_for(ctx.host)}
    addons = [g for g in cat.groups if g not in in_presets and g in here]
    chosen: list[str] = [r.group for r in sel.add if isinstance(r, GroupRef) and r.group in addons]
    presets: tuple[str, ...] = sel.presets or (next(iter(cat.presets)),)
    seen = Seen(ctx.seen.offered | {i.id for i in cat.items.values() if i.sources_for(ctx.host)})
    if _interactive():
        _listing("Presets:", [f"{p.id} ({'+' if p.extends else ''}{' '.join(p.groups)})" for p in cat.presets.values()])
        presets = _pick("Presets", presets, list(cat.presets))
        if addons:
            _listing("Add-ons:", [f"{g} ({cat.groups[g]})" for g in addons])
            chosen = list(_pick("Add", chosen, addons))
    elif sel_path.exists():
        print(f"not a terminal: kept {_shown(ctx, sel_path)}")
        _save(ctx, None, seen)
        return Exit.OK
    else:
        print(f"not a terminal: picked preset `{presets[0]}`, the first in env/presets.toml (rerun `ireru init` in a terminal to choose)")
    others = tuple(r for r in sel.add if not (isinstance(r, GroupRef) and r.group in addons))
    new = replace(sel, presets=tuple(PresetId(p) for p in presets), add=(*others, *(GroupRef(GroupId(g)) for g in chosen)))
    changed = not sel_path.exists() or (set(new.presets), set(new.add)) != (set(sel.presets), set(sel.add))
    _save(ctx, new if changed else None, seen)
    if changed:
        where = "this machine only" if sel_path.is_relative_to(ctx.state_dir) else "tracked: review, then commit"
        print(f"wrote {_shown(ctx, sel_path)}   ({where}; offered items are recorded in seen.toml)")
    else:
        print(f"unchanged: {_shown(ctx, sel_path)}")
    return Exit.OK
