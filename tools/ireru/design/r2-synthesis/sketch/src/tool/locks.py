"""The host-package lock: what each kind of host package may promise, and how a mode turns that into a request.

mise.lock (tools) is mise's and is never parsed here. This file owns only `env/host.lock`: one flat table of
`key = "version"` lines, written by exactly two code paths (first-seen record in `apply`, `upgrade`/`lock --accept`).

The lock records what some machine accepted. Whether that version can be installed again later depends on the
source, which is what `Pin` (kinds.py) says. So the lock is honest by construction:

  IMMUTABLE      psgallery          pinned in both modes; exact reinstall always works
  PRUNABLE       winget scoop choco pin; if the source dropped the version: (a) retry latest, mark degraded;
                                    (b) report `unsatisfiable` and keep going
  RELEASE_BOUND  apt dnf zypper apk key carries the distro release (`apt:git@ubuntu-24.04`); same behaviour as
                                    PRUNABLE; a machine on a release with no entry installs latest and records it
  ROLLING        pacman aur brew   recorded for `status`/alignment reports only; never emitted as a pin
                 brew-cask flatpak pkg
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Literal, NewType

from .host import Host
from .kinds import Kind, Pin, PluginKind, Route, info, route_of
from .model import Desired, LockMode, LockPolicy, Selection, Source

LockKey = NewType("LockKey", str)  # "winget:Git.Git" | "apt:git@ubuntu-24.04" | "psgallery:PSFzf"


@dataclass(frozen=True, slots=True)
class HostLock:
    accepted: Mapping[LockKey, str]


@dataclass(frozen=True, slots=True)
class Pinned:
    version: str
    retry_unpinned: bool  # (a): a pruned pin must not fail a new install. (b) and hand pins: report, do not retry.


@dataclass(frozen=True, slots=True)
class Latest:
    reason: Literal["ignored", "rolling", "no-entry", "installed"]


Request = Pinned | Latest


def pin_of(kind: Kind | PluginKind, plugins: Mapping[str, Pin]) -> Pin:
    return info(kind).pin if isinstance(kind, Kind) else plugins.get(str(kind), Pin.ROLLING)


def lock_key(src: Source, host: Host, pin: Pin) -> LockKey:
    scope = f"@{host.release}" if pin is Pin.RELEASE_BOUND and host.release else ""
    return LockKey(f"{src.kind}:{src.id}{scope}")


def effective_mode(repo_default: LockMode, selection: Selection) -> LockMode:
    """Precedence (low to high): env/tool.toml [host_lock] mode, then this machine's selection, then a per-source
    `lock = "strict"|"ignore"` (handled in `decide`). The CLI's `--mode` replaces the first two for one run."""
    return selection.lock_mode or repo_default


def decide(src: Source, pin: Pin, accepted: str | None, installed: str | None, mode: LockMode) -> Request:
    """The whole lock policy. Pure: every cell of the per-manager behaviour table is one line below.

    (a) NEW_INSTALLS: pin only when the package is not installed here. An installed package is never moved,
        so a newer install is never downgraded (winget refuses, and mise would see a pin mismatch).
    (b) EXACT: pin everywhere. Where the manager cannot honour it, mise skips with a warning and status says so.
    """
    if src.lock is LockPolicy.IGNORE:
        return Latest("ignored")
    if src.version is not None:  # a hand pin in the catalog is the user's word, not a lock entry
        return Pinned(str(src.version), retry_unpinned=False)
    if pin in (Pin.NONE, Pin.ROLLING):
        return Latest("rolling")
    if accepted is None:
        return Latest("no-entry")  # first sighting: install what the manager offers; apply records it
    strict = src.lock is LockPolicy.STRICT or mode is LockMode.EXACT
    if strict:
        return Pinned(accepted, retry_unpinned=False)
    return Latest("installed") if installed is not None else Pinned(accepted, retry_unpinned=True)


def requests_for(
    desired: Desired,
    host: Host,
    plugin_pins: Mapping[str, Pin],
    lock: HostLock,
    installed: Mapping[LockKey, str],
    mode: LockMode,
) -> dict[LockKey, Request]:
    """One request per host-package source of this host. `installed` is the probe (empty on the first pass)."""
    out: dict[LockKey, Request] = {}
    for res in desired:
        for src in res.sources:
            if route_of(src.kind) in (Route.MISE_PKG, Route.PLUGIN, Route.NATIVE):
                pin = pin_of(src.kind, plugin_pins)
                key = lock_key(src, host, pin)
                out[key] = decide(src, pin, lock.accepted.get(key), installed.get(key), mode)
    return out


def load_host_lock(path: Path) -> HostLock:
    raise NotImplementedError("tomllib; table [accepted]; missing file = empty lock")


def write_host_lock(path: Path, lock: HostLock) -> None:
    """Atomic (tmp file + os.replace), sorted, one line per key: a merge conflict is a one-line conflict.
    Writes into the CHECKOUT (repo_root()/env/host.lock), never a deployed copy."""
    raise NotImplementedError("tomlw.dumps({(): {'version': 1}, ('accepted',): {...}}, header=...)")


def record_first_seen(lock: HostLock, installed: Mapping[LockKey, str]) -> HostLock:
    """Add entries for packages installed here that the lock has never seen. Never changes an existing entry:
    in mode (a) an installed package that differs from the lock is `differs` in status, not a lock edit."""
    return HostLock({**installed, **lock.accepted})
