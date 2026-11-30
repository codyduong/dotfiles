"""`locks.decide` over every cell: mode x pin class x installed state x lock policy x hand pin x lock entry x
can_downgrade. The oracle is design.md's "first match wins" table written as data rows; every row must answer at
least one cell. `test_named_cells` pins literal answers so the oracle cannot just mirror the code."""

from __future__ import annotations

import itertools
from collections.abc import Callable
from dataclasses import dataclass

from ireru.kinds import Kind, KindInfo, Pin, Route, info
from ireru.locks import Downgrade, Installed, Latest, Order, Pinned, Request, decide, version_order
from ireru.model import LockMode, LockPolicy, Package, PkgId

ACCEPTED = "2.0"
HAND = "5.0"
UNORDERABLE = "Unknown"  # winget reports this; no manager can order it
# None: absent. 1.0 behind both targets, 2.0 at the lock entry, 3.0 ahead of the lock but behind the hand pin, 6.0
# ahead of both.
INSTALLED = (None, "1.0", "2.0", "3.0", "6.0", UNORDERABLE)


def float_order(a: str, b: str) -> Order:
    if UNORDERABLE in (a, b):
        return Order.UNKNOWN
    return Order.OLDER if float(a) < float(b) else Order.NEWER if float(a) > float(b) else Order.SAME


def have(version: str | None) -> Installed | None:
    return None if version is None else Installed(version)


@dataclass(frozen=True, slots=True)
class Cell:
    mode: LockMode
    pin: Pin
    installed: str | None
    policy: LockPolicy
    hand: str | None
    accepted: str | None
    can_downgrade: bool


def _move_to(c: Cell, target: str) -> Request:
    if c.installed is None or c.installed == target or float_order(c.installed, target) is Order.OLDER:
        return Pinned(target, retry_unpinned=False)
    return Downgrade(target) if c.can_downgrade else Latest("ahead-of-lock")


# (row name, condition, outcome): design.md "The host-package lock", first match wins.
SPEC: tuple[tuple[str, Callable[[Cell], bool], Callable[[Cell], Request]], ...] = (
    ("lock = ignore", lambda c: c.policy is LockPolicy.IGNORE, lambda c: Latest("ignored")),
    ("hand pin", lambda c: c.hand is not None, lambda c: _move_to(c, HAND)),
    ("NONE or ROLLING", lambda c: c.pin in (Pin.NONE, Pin.ROLLING), lambda c: Latest("rolling")),
    ("no accepted entry", lambda c: c.accepted is None, lambda c: Latest("no-entry")),
    (
        "strict or exact",
        lambda c: c.policy is LockPolicy.STRICT or c.mode is LockMode.EXACT,
        lambda c: _move_to(c, ACCEPTED),
    ),
    ("new-installs, installed", lambda c: c.installed is not None, lambda c: Latest("installed")),
    ("new-installs, absent", lambda c: True, lambda c: Pinned(ACCEPTED, retry_unpinned=True)),
)


def package(pin: Pin, policy: LockPolicy, hand: str | None, *, can_downgrade: bool) -> Package:
    ki = KindInfo(Route.MISE_PKG, pin, can_downgrade=can_downgrade, opts=frozenset(), case_insensitive_ids=False)
    return Package(Kind.WINGET, PkgId("Some.Package"), ki, hand, policy, None, {})


def test_every_cell_matches_the_spec_table() -> None:
    hits = dict.fromkeys((name for name, _, _ in SPEC), 0)
    cells = [
        Cell(*values)
        for values in itertools.product(LockMode, Pin, INSTALLED, LockPolicy, (None, HAND), (None, ACCEPTED), (False, True))
    ]
    assert len(cells) == 2 * 5 * 6 * 3 * 2 * 2 * 2
    for c in cells:
        name, _, outcome = next(row for row in SPEC if row[1](c))
        hits[name] += 1
        got = decide(package(c.pin, c.policy, c.hand, can_downgrade=c.can_downgrade), c.accepted, have(c.installed), c.mode)
        assert got == outcome(c), (name, c)
    assert all(hits.values()), hits


def test_named_cells() -> None:
    """Literal answers from the per-manager table, with real manager kinds."""
    a, b = LockMode.NEW_INSTALLS, LockMode.EXACT

    def git(installed: str | None, mode: LockMode, *, hand: str | None = None, lock: LockPolicy = LockPolicy.DEFAULT,
            can_downgrade: bool = False, accepted: str | None = "2.53.0") -> Request:
        ki = KindInfo(Route.MISE_PKG, Pin.PRUNABLE, can_downgrade=can_downgrade, opts=frozenset(), case_insensitive_ids=True)
        pkg = Package(Kind.WINGET, PkgId("Git.Git"), ki, hand, lock, None, {})
        return decide(pkg, accepted, have(installed), mode)

    assert git("2.55.0", a) == Latest("installed")
    assert git(None, a) == Pinned("2.53.0", retry_unpinned=True)
    assert git(None, b) == Pinned("2.53.0", retry_unpinned=False)
    assert git("2.55.0", b) == Latest("ahead-of-lock")
    assert git("2.55.0", b, can_downgrade=True) == Downgrade("2.53.0")
    assert git("2.40.0", b) == Pinned("2.53.0", retry_unpinned=False)
    assert git("2.53.0", b) == Pinned("2.53.0", retry_unpinned=False)
    assert git("2.9.0", b, accepted="2.10.0") == Pinned("2.10.0", retry_unpinned=False)  # numbers, not strings
    assert git("2.53", b) == Latest("installed")  # the same version, spelled differently: nothing to pin
    assert git("2.5.22.0", b, accepted="2.5.22") == Latest("installed")
    assert git("2.5.22.0", a, hand="2.5.22") == Latest("installed")
    assert git("2.40.0", a, lock=LockPolicy.STRICT) == Pinned("2.53.0", retry_unpinned=False)
    assert git("2.55.0", a, lock=LockPolicy.STRICT) == Latest("ahead-of-lock")
    assert git("2.55.0", b, lock=LockPolicy.IGNORE, hand="2.0.0") == Latest("ignored")
    assert git(None, b, accepted=None) == Latest("no-entry")
    # Fail closed: a version the manager cannot order is never pinned over.
    assert git("Unknown", b) == Latest("ahead-of-lock")
    assert git("Unknown", b, can_downgrade=True) == Downgrade("2.53.0")
    assert git("> 1.0", b) == Latest("ahead-of-lock")
    assert git("Unknown", a) == Latest("installed")  # (a) never moves an installed package
    assert git("Unknown", a, hand="2.58.0") == Latest("ahead-of-lock")
    # A hand pin is enforced in both modes, against itself, not the lock entry.
    assert git("2.60.0", a, hand="2.58.0") == Latest("ahead-of-lock")
    assert git("2.55.0", a, hand="2.58.0") == Pinned("2.58.0", retry_unpinned=False)
    assert git(None, a, hand="2.58.0", accepted=None) == Pinned("2.58.0", retry_unpinned=False)

    apt = Package(Kind.APT, PkgId("git"), info(Kind.APT), None, LockPolicy.DEFAULT, None, {})
    assert decide(apt, "1:2.43.0-1ubuntu7.1", have("1:2.45.0-1"), b) == Latest("ahead-of-lock")
    assert decide(apt, "1:2.43.0-1ubuntu7.1", Installed(None), b) == Latest("ahead-of-lock")  # installed, no version
    pacman = Package(Kind.PACMAN, PkgId("git"), info(Kind.PACMAN), None, LockPolicy.STRICT, None, {})
    assert decide(pacman, "2.50.0-1", None, b) == Latest("rolling")
    posh = Package(Kind.PSGALLERY, PkgId("posh-git"), info(Kind.PSGALLERY), None, LockPolicy.DEFAULT, None, {})
    assert decide(posh, "1.1.0", None, a) == Pinned("1.1.0", retry_unpinned=True)


def test_version_order_compares_dotted_numbers_and_orders_nothing_else() -> None:
    assert version_order("2.55.0", "2.53.0") is Order.NEWER
    assert version_order("2.9", "2.10") is Order.OLDER
    assert version_order("1.0", "1.0.0") is Order.SAME
    assert version_order("10.0.26100.1", "10.0.26100") is Order.NEWER
    for other in ("1:2.43.0-1ubuntu7.1", "2.4.0-beta0", "Unknown", "v2.0", "> 1.0", "2..0"):
        assert version_order(other, "2.0") is Order.UNKNOWN
        assert version_order("2.0", other) is Order.UNKNOWN


def test_apt_and_dnf_never_downgrade() -> None:
    assert info(Kind.APT).can_downgrade is False
    assert info(Kind.DNF).can_downgrade is False
