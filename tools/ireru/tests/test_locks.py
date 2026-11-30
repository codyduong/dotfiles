"""Probe keying, request conflicts, orphan pruning, first-sighting records, and probe-before-pin."""

from __future__ import annotations

import pytest

from ireru.host import host_from
from ireru.identity import MachineCode
from ireru.kinds import Kind, PluginKind
from ireru.locks import (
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
    installed_on,
    probe_before_pin,
    prune_orphans,
    record_first_seen,
    requests_for,
    unoffered_policies,
)
from ireru.model import (
    CatalogError,
    Found,
    GroupId,
    ItemId,
    ItemRef,
    LockMode,
    PkgId,
    Selection,
    Unoffered,
    resolve,
)
from ireru.parse import parse_catalog

UBUNTU = host_from("Linux", {"ID": "ubuntu", "ID_LIKE": "debian", "VERSION_ID": "24.04"}, termux=False)
WINDOWS = host_from("Windows", {}, termux=False)

CATALOG = parse_catalog(
    {
        GroupId("core"): {
            "git": {"windows": "winget:Git.Git", "debian": "apt:git", "termux": "pkg:git"},
            "pg": {"macos": "brew:postgresql@17", "debian": "apt:PostgreSQL"},
            "rg": {"any": "mise:ripgrep"},
            "posh": {"windows": "psgallery:posh-git"},
            "fzf": {"windows": {"use": "psgallery:PSFzf", "version": "2.5.22"}},
            "chrome": {"windows": {"use": "winget:Google.Chrome", "lock": "ignore"}},
            "terminal": {"windows": {"use": "winget:Microsoft.WindowsTerminal", "unoffered": "latest"}},
        }
    },
    {},
    {},
)


def everything() -> Selection:
    return Selection(MachineCode("1ff435"), (), tuple(ItemRef(ItemId(i)) for i in CATALOG.items), (), None)


def never(kind: Kind | PluginKind, a: str, b: str) -> Order:
    raise AssertionError("not ordered here")


def test_probe_rows_land_on_scoped_and_case_folded_keys() -> None:
    rows = [
        (Found(Kind.APT, PkgId("git")), "1:2.43.0-1ubuntu7.1"),  # unscoped, as mise reports it
        (Found(Kind.APT, PkgId("postgresql")), "16"),  # apt names are case-sensitive: not catalog "PostgreSQL"
        (Found(Kind.APT, PkgId("curl")), "8.5"),  # not desired here
    ]
    got = installed_on(resolve(CATALOG, everything(), UBUNTU), UBUNTU, rows, never)
    assert {k: v.version for k, v in got.items()} == {LockKey("apt:git@ubuntu-24.04"): "1:2.43.0-1ubuntu7.1"}

    rows = [
        (Found(Kind.WINGET, PkgId("GIT.GIT")), "2.55.0"),  # winget ids ignore case
        (Found(Kind.PSGALLERY, PkgId("Posh-Git")), "1.1.0"),  # a bare native name, in another case
    ]
    asked: list[tuple[str, str, str]] = []

    def order(kind: Kind | PluginKind, a: str, b: str) -> Order:
        asked.append((kind, a, b))
        return Order.NEWER

    got = installed_on(resolve(CATALOG, everything(), WINDOWS), WINDOWS, rows, order)
    assert {k: v.version for k, v in got.items()} == {
        LockKey("winget:Git.Git"): "2.55.0",
        LockKey("psgallery:posh-git"): "1.1.0",
    }
    assert got[LockKey("winget:Git.Git")].vs("2.53.0") is Order.NEWER
    assert asked == [(Kind.WINGET, "2.55.0", "2.53.0")]  # the installed version first, as the manager orders it


def test_two_items_with_one_source_must_agree_on_policy() -> None:
    cat = parse_catalog(
        {
            GroupId("a"): {
                "x": {"windows": "winget:Git.Git"},
                "y": {"windows": {"use": "winget:Git.Git", "lock": "ignore"}},
                "z": {"windows": {"use": "winget:Git.Git", "unoffered": "latest"}},
            }
        },
        {},
        {},
    )
    sel = Selection(MachineCode("1ff435"), (), (ItemRef(ItemId("x")), ItemRef(ItemId("y")), ItemRef(ItemId("z"))), (), None)
    with pytest.raises(CatalogError) as e:
        requests_for(resolve(cat, sel, WINDOWS), WINDOWS, HostLock({}), {}, LockMode.NEW_INSTALLS, Unoffered.SKIP)
    assert e.value.problems == (
        "winget:Git.Git: items x and y give it different `lock`/`version`/`unoffered`",
        "winget:Git.Git: items x and z give it different `lock`/`version`/`unoffered`",
    )


def test_an_unset_unoffered_is_the_repo_default_when_items_are_compared() -> None:
    cat = parse_catalog(
        {GroupId("a"): {"x": {"windows": {"use": "winget:Git.Git", "unoffered": "skip"}}, "y": {"windows": "winget:Git.Git"}}},
        {},
        {},
    )
    desired = resolve(cat, Selection(MachineCode("1ff435"), (), (ItemRef(ItemId("x")), ItemRef(ItemId("y"))), (), None), WINDOWS)
    assert requests_for(desired, WINDOWS, HostLock({}), {}, LockMode.NEW_INSTALLS, Unoffered.SKIP) == {
        LockKey("winget:Git.Git"): Latest("no-entry")
    }
    with pytest.raises(CatalogError) as e:
        requests_for(desired, WINDOWS, HostLock({}), {}, LockMode.NEW_INSTALLS, Unoffered.LATEST)
    assert e.value.problems == ("winget:Git.Git: items x and y give it different `lock`/`version`/`unoffered`",)


def test_unoffered_policy_per_key_falls_back_to_the_repo_default() -> None:
    desired = resolve(CATALOG, everything(), WINDOWS)
    assert unoffered_policies(desired, WINDOWS, Unoffered.SKIP) == {
        LockKey("winget:Git.Git"): Unoffered.SKIP,
        LockKey("psgallery:posh-git"): Unoffered.SKIP,
        LockKey("psgallery:PSFzf"): Unoffered.SKIP,
        LockKey("winget:Google.Chrome"): Unoffered.SKIP,
        LockKey("winget:Microsoft.WindowsTerminal"): Unoffered.LATEST,
    }
    assert unoffered_policies(desired, WINDOWS, Unoffered.LATEST)[LockKey("winget:Git.Git")] is Unoffered.LATEST


def test_prune_keeps_every_release_and_drops_orphans_ignored_and_hand_pinned() -> None:
    lock = HostLock(
        {
            LockKey("winget:Git.Git"): "2.53.0",
            LockKey("apt:git@ubuntu-24.04"): "1:2.43.0-1ubuntu7.1",
            LockKey("apt:git@debian-13"): "1:2.47.0-1",
            LockKey("apt:git"): "1:2.43.0",  # recorded on a host with no release
            LockKey("pkg:git"): "2.56.1",
            LockKey("brew:postgresql@17"): "17.6",  # "@17" is part of a brew id, not a release
            LockKey("brew:postgresql"): "18.0",
            LockKey("winget:Old.Gone"): "1.0",
            LockKey("pkg:git@ubuntu-24.04"): "2.56.1",  # pkg is not release-bound
            LockKey("winget:Google.Chrome"): "131.0",  # now lock = "ignore"
            LockKey("psgallery:PSFzf"): "2.5.22",  # now hand-pinned
            LockKey("psgallery:posh-git"): "1.1.0",
        }
    )
    assert prune_orphans(lock, CATALOG) == HostLock(
        {
            LockKey("winget:Git.Git"): "2.53.0",
            LockKey("apt:git@ubuntu-24.04"): "1:2.43.0-1ubuntu7.1",
            LockKey("apt:git@debian-13"): "1:2.47.0-1",
            LockKey("apt:git"): "1:2.43.0",
            LockKey("pkg:git"): "2.56.1",
            LockKey("brew:postgresql@17"): "17.6",
            LockKey("psgallery:posh-git"): "1.1.0",
        }
    )


def test_record_first_seen_skips_ignored_and_hand_pinned_and_never_moves_an_entry() -> None:
    desired = resolve(CATALOG, everything(), WINDOWS)
    installed = {
        LockKey(k): Installed(v, lambda other: Order.UNKNOWN)
        for k, v in {
            "winget:Git.Git": "2.55.0",
            "psgallery:posh-git": "1.1.0",
            "psgallery:PSFzf": "2.5.22",
            "winget:Google.Chrome": "131.0",
        }.items()
    }
    lock = HostLock({LockKey("winget:Git.Git"): "2.53.0"})
    assert record_first_seen(lock, desired, WINDOWS, installed) == HostLock(
        {LockKey("winget:Git.Git"): "2.53.0", LockKey("psgallery:posh-git"): "1.1.0"}
    )


def test_probe_before_pin_skips_or_demotes_only_gone_versions_that_would_install() -> None:
    k = {name: LockKey(f"winget:{name}") for name in ("New", "Strict", "Here", "Down", "Kept", "Float")}
    requests: dict[LockKey, Request] = {
        k["New"]: Pinned("1.0", retry_unpinned=True),
        k["Strict"]: Pinned("1.0", retry_unpinned=False),
        k["Here"]: Pinned("1.0", retry_unpinned=False),
        k["Down"]: Downgrade("1.0"),
        k["Kept"]: Pinned("2.0", retry_unpinned=True),
        k["Float"]: Latest("rolling"),
    }
    installed = {
        k["Here"]: Installed("1.0", lambda other: Order.SAME),
        k["Down"]: Installed("3.0", lambda other: Order.NEWER),
    }
    asked: list[tuple[LockKey, str]] = []

    def offers(key: LockKey, version: str) -> bool:
        asked.append((key, version))
        return key == k["Kept"]

    out, short = probe_before_pin(requests, installed, offers, dict.fromkeys(k.values(), Unoffered.LATEST))
    assert asked == [(k["New"], "1.0"), (k["Strict"], "1.0"), (k["Down"], "1.0"), (k["Kept"], "2.0")]
    assert out == {
        k["New"]: Latest("unoffered"),
        k["Strict"]: Latest("unoffered"),
        k["Here"]: Pinned("1.0", retry_unpinned=False),
        k["Down"]: Latest("unoffered"),
        k["Kept"]: Pinned("2.0", retry_unpinned=True),
        k["Float"]: Latest("rolling"),
    }
    assert short == {
        k["New"]: Shortfall.DEGRADED,
        k["Strict"]: Shortfall.UNSATISFIABLE,
        k["Down"]: Shortfall.UNSATISFIABLE,
    }

    out, short = probe_before_pin(requests, installed, offers, dict.fromkeys(k.values(), Unoffered.SKIP))
    assert out == {
        k["New"]: Withheld("1.0"),
        k["Strict"]: Withheld("1.0"),
        k["Here"]: Pinned("1.0", retry_unpinned=False),
        k["Down"]: Withheld("1.0"),
        k["Kept"]: Pinned("2.0", retry_unpinned=True),
        k["Float"]: Latest("rolling"),
    }
    assert short == {}  # withheld is a warning: never a degraded or unsatisfiable exit
