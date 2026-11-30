"""The host-package lock policy: how a pin class, a mode and what is installed turn into one request per package.

env/host.lock records what some machine accepted. Whether that version installs again later depends on the
source's pin class (kinds.py), so the policy never promises more than the source can do:

  IMMUTABLE      pinned in both modes
  PRUNABLE       pinned; a version the source dropped is caught by `probe_before_pin`, and the source's
                 `unoffered` policy skips the package (`Withheld`) or installs latest
  RELEASE_BOUND  as PRUNABLE, with the distro release in the key (`apt:git@ubuntu-24.04`)
  ROLLING        recorded for reports only; never emitted as a pin

Moving an installed package DOWN needs a manager that can (`KindInfo.can_downgrade`); where it cannot, or where
`version_order` cannot order the two versions, the answer is `ahead-of-lock`, never a pin that could fail the whole batch.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass
from enum import Enum
from typing import Literal, NewType, assert_never

from .host import Host
from .kinds import Pin, id_key
from .model import Catalog, CatalogError, Desired, Found, LockMode, LockPolicy, Package, Unoffered, host_packages

LockKey = NewType("LockKey", str)  # "winget:Git.Git" | "apt:git@ubuntu-24.04" | "psgallery:PSFzf"


@dataclass(frozen=True, slots=True)
class HostLock:
    accepted: Mapping[LockKey, str]


@dataclass(frozen=True, slots=True)
class Pinned:
    version: str
    retry_unpinned: bool  # True: a version the source dropped falls back to latest as `degraded`, not `unsatisfiable`


@dataclass(frozen=True, slots=True)
class Downgrade:
    """Move an installed package down to `version`. Only for a manager that can (`KindInfo.can_downgrade`)."""

    version: str


@dataclass(frozen=True, slots=True)
class Latest:
    reason: Literal["ignored", "rolling", "no-entry", "installed", "ahead-of-lock", "unoffered"]


@dataclass(frozen=True, slots=True)
class Withheld:
    """Nothing installs: the source no longer offers `gone`, the version the package is held to, and the source's
    `unoffered` policy is `skip`. A warning, not a failed run."""

    gone: str


Install = Pinned | Downgrade | Latest
Request = Install | Withheld


class Order(Enum):
    """An installed version against another version of the same package."""

    OLDER = "older"
    SAME = "same"
    NEWER = "newer"
    UNKNOWN = "unknown"  # not both dotted numbers ("Unknown", "1:2.43.0-1ubuntu7.1", "2.4.0-beta0")


_DOTTED = re.compile(r"\d+(\.\d+)*")


def version_order(have: str, other: str) -> Order:
    """Dotted numbers only, compared part by part with trailing zeros ignored (`1.0` is `1.0.0`), as winget and NuGet
    compare them. Every other shape is UNKNOWN, so the policy pins nothing over it: dpkg's epochs and revisions, rpm's
    releases and prerelease tags each order their own way, and none is built."""
    if not (_DOTTED.fullmatch(have) and _DOTTED.fullmatch(other)):
        return Order.UNKNOWN
    left, right = (_trimmed(v) for v in (have, other))
    return Order.OLDER if left < right else Order.NEWER if left > right else Order.SAME


def _trimmed(version: str) -> tuple[int, ...]:
    parts = [int(p) for p in version.split(".")]
    while len(parts) > 1 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


@dataclass(frozen=True, slots=True)
class Installed:
    version: str | None  # None: installed, but its manager reports no version (winget's `<`), so nothing records one


# I/O seam: does the source still offer this exact version (`winget show --exact --version`, `apt-cache madison`,
# `dnf list --showduplicates`)?
Offers = Callable[[LockKey, str], bool]


class Shortfall(Enum):
    DEGRADED = "degraded"  # (a): the accepted version is gone from the source; latest installs instead
    UNSATISFIABLE = "unsatisfiable"  # (b), strict, a hand pin or a downgrade: the version is gone; latest instead


def lock_key(pkg: Package, host: Host) -> LockKey:
    scope = f"@{host.release}" if pkg.info.pin is Pin.RELEASE_BOUND and host.release else ""
    return LockKey(f"{pkg.kind}:{pkg.id}{scope}")


def installed_on(desired: Desired, host: Host, rows: Iterable[tuple[Found, str | None]]) -> dict[LockKey, Installed]:
    """What the probe saw, keyed like the lock. Probe rows are unscoped (`apt:git`, a bare psgallery name) and may
    differ in case where the manager ignores it; each lands on its desired package's scoped key.

    A version that does not start with a digit is no version: winget lists an entry with no manifest version
    (Microsoft.WindowsSDK.10.0.28000) as `<`, `> 1.2` or `Unknown`. Such a package is installed, and nothing records
    it in env/host.lock."""
    out: dict[LockKey, Installed] = {}
    for found, raw in rows:
        key = key_of(desired, host, found)
        version = raw if raw is not None and raw[:1].isdigit() else None
        if key is not None:
            out[key] = Installed(version)
    return out


def key_of(desired: Desired, host: Host, found: Found) -> LockKey | None:
    """The lock key of the desired package a probe row or an error line names; None when it names none."""
    for _, pkg in host_packages(desired):
        if pkg.kind == found.kind and id_key(pkg.kind, pkg.id) == id_key(found.kind, found.id):
            return lock_key(pkg, host)
    return None


def satisfied(here: Installed | None, req: Request) -> bool:
    """Does what is installed already answer the request? A withheld package asks for nothing."""
    match req:
        case Pinned(version) | Downgrade(version):
            return here is not None and here.version == version
        case Latest():
            return here is not None
        case Withheld():
            return True
        case _ as unreachable:
            assert_never(unreachable)


def decide(pkg: Package, accepted: str | None, installed: Installed | None, mode: LockMode) -> Request:
    """The whole lock policy, first match wins. (a) NEW_INSTALLS pins only what is not installed here; (b) EXACT
    moves every machine to the accepted version."""
    if pkg.lock is LockPolicy.IGNORE:
        return Latest("ignored")
    if pkg.hand_pin is not None:  # the user's word, not a lock entry: enforced in both modes
        return _enforce(pkg.hand_pin, installed, pkg.info.can_downgrade)
    if pkg.info.pin in (Pin.NONE, Pin.ROLLING):
        return Latest("rolling")
    if accepted is None:
        return Latest("no-entry")  # first sighting: install what the manager offers; apply records it
    if pkg.lock is LockPolicy.STRICT or mode is LockMode.EXACT:
        return _enforce(accepted, installed, pkg.info.can_downgrade)
    return Latest("installed") if installed is not None else Pinned(accepted, retry_unpinned=True)


def _enforce(target: str, installed: Installed | None, can_downgrade: bool) -> Request:
    """Fail closed: pin over an installed package only when it is the target or proven older than it. An install that
    is the target spelled differently (`2.5.22.0` for `2.5.22`) asks for nothing: `satisfied` and mise's pin compare
    exact strings, so pinning it would reinstall on every run."""
    have = installed.version if installed is not None else None
    if installed is None or have == target or (have is not None and version_order(have, target) is Order.OLDER):
        return Pinned(target, retry_unpinned=False)
    if have is not None and version_order(have, target) is Order.SAME:
        return Latest("installed")
    return Downgrade(target) if can_downgrade else Latest("ahead-of-lock")


def requests_for(
    desired: Desired,
    host: Host,
    lock: HostLock,
    installed: Mapping[LockKey, Installed],
    mode: LockMode,
    unoffered: Unoffered,
) -> dict[LockKey, Request]:
    """One request per host package of this host. `installed` is empty before the first probe. `unoffered` is the
    repo default, which an item that does not say has.

    Two items may share a package only with one policy: two answers for one key would make the emitted line
    depend on catalog order.
    """
    out: dict[LockKey, Request] = {}
    owner: dict[LockKey, tuple[str, tuple[LockPolicy, str | None, Unoffered]]] = {}
    problems: list[str] = []
    for item, pkg in host_packages(desired):
        key = lock_key(pkg, host)
        policy = (pkg.lock, pkg.hand_pin, _unoffered(pkg, unoffered))
        if key in owner:
            first, theirs = owner[key]
            if theirs != policy:
                problems.append(f"{key}: items {first} and {item} give it different `lock`/`version`/`unoffered`")
            continue
        owner[key] = (item, policy)
        out[key] = decide(pkg, lock.accepted.get(key), installed.get(key), mode)
    if problems:
        raise CatalogError(problems)
    return out


def _unoffered(pkg: Package, default: Unoffered) -> Unoffered:
    return pkg.unoffered or default


def unoffered_policies(desired: Desired, host: Host, default: Unoffered) -> dict[LockKey, Unoffered]:
    """Each host package's `unoffered` policy: its own, else the repo default. `requests_for` has already refused
    two items that give one key different policies."""
    return {lock_key(pkg, host): _unoffered(pkg, default) for _, pkg in host_packages(desired)}


def probe_before_pin(
    requests: Mapping[LockKey, Request],
    installed: Mapping[LockKey, Installed],
    offers: Offers,
    unoffered: Mapping[LockKey, Unoffered],
) -> tuple[dict[LockKey, Request], dict[LockKey, Shortfall]]:
    """Never hand mise a pin its source no longer offers: one failed pin fails the manager's whole batch. Only a
    pin that would install is probed. A gone version is `Withheld` under `skip`, or latest plus a shortfall under
    `latest`."""
    out = dict(requests)
    short: dict[LockKey, Shortfall] = {}
    for key, req in requests.items():
        gone = _gone(key, req, installed.get(key), offers)
        if gone is None:
            continue
        version, shortfall = gone
        match unoffered[key]:
            case Unoffered.SKIP:
                out[key] = Withheld(version)
            case Unoffered.LATEST:
                out[key] = Latest("unoffered")
                short[key] = shortfall
            case _ as unreachable:
                assert_never(unreachable)
    return out, short


def _gone(key: LockKey, req: Request, here: Installed | None, offers: Offers) -> tuple[str, Shortfall] | None:
    match req:
        case Pinned(version, retry_unpinned):
            if (here is not None and here.version == version) or offers(key, version):
                return None
            return version, Shortfall.DEGRADED if retry_unpinned else Shortfall.UNSATISFIABLE
        case Downgrade(version):
            return None if offers(key, version) else (version, Shortfall.UNSATISFIABLE)
        case Latest() | Withheld():
            return None
        case _ as unreachable:
            assert_never(unreachable)


def prune_orphans(lock: HostLock, catalog: Catalog) -> HostLock:
    """Keep the entries some catalog source still records, under any host tag: not ignored, not hand-pinned.
    Release-bound keys keep every release (`apt:git@ubuntu-24.04`, `apt:git@debian-13`)."""
    exact: set[str] = set()
    scoped: set[str] = set()
    for item in catalog.items.values():
        for sources in item.where.values():
            for src in sources:
                if isinstance(src, Package) and _records(src):
                    (scoped if src.info.pin is Pin.RELEASE_BOUND else exact).add(f"{src.kind}:{src.id}")
    return HostLock({k: v for k, v in lock.accepted.items() if k in exact or k in scoped or k.rpartition("@")[0] in scoped})


def record_first_seen(lock: HostLock, desired: Desired, host: Host, installed: Mapping[LockKey, Installed]) -> HostLock:
    """Add what this host installed that the lock has never seen. Never changes an existing entry, and never records
    an ignored or hand-pinned package, or one with no version."""
    new = {
        key: version
        for _, pkg in host_packages(desired)
        if _records(pkg) and (key := lock_key(pkg, host)) in installed and key not in lock.accepted
        if (version := installed[key].version) is not None
    }
    return HostLock({**lock.accepted, **new})


def unversioned(desired: Desired, host: Host, installed: Mapping[LockKey, Installed]) -> list[LockKey]:
    """Installed packages the lock would record, but whose manager reports no version for them."""
    return sorted(
        {key for _, pkg in host_packages(desired) if _records(pkg) and (key := lock_key(pkg, host)) in installed and installed[key].version is None}
    )


def accept_installed(lock: HostLock, desired: Desired, host: Host, installed: Mapping[LockKey, Installed], keys: Iterable[LockKey]) -> HostLock:
    """`lock --accept` and `upgrade`: record what is installed for `keys`, replacing what the lock held. Ignored and
    hand-pinned packages, and packages with no version, are never recorded."""
    wanted = set(keys)
    new = {
        key: version
        for _, pkg in host_packages(desired)
        if _records(pkg) and (key := lock_key(pkg, host)) in wanted and key in installed
        if (version := installed[key].version) is not None
    }
    return HostLock({**lock.accepted, **new})


def _records(pkg: Package) -> bool:
    return pkg.lock is not LockPolicy.IGNORE and pkg.hand_pin is None
