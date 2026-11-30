"""Host detection policy, from injected inputs: every OS is a unit test on any machine."""

from __future__ import annotations

import pytest

from ireru.host import Family, Host, Tag, family_for, host_from, release_for, universe_hosts


@pytest.mark.parametrize(
    ("system", "os_release", "termux", "expected"),
    [
        ("Windows", {}, False, Family.WINDOWS),
        ("Darwin", {}, False, Family.MACOS),
        ("Linux", {"ID": "ubuntu", "ID_LIKE": "debian"}, False, Family.UBUNTU),
        ("Linux", {"ID": "linuxmint", "ID_LIKE": "ubuntu debian"}, False, Family.UBUNTU),
        ("Linux", {"ID": "debian"}, False, Family.DEBIAN),
        ("Linux", {"ID": "rocky", "ID_LIKE": "rhel centos fedora"}, False, Family.FEDORA),
        ("Linux", {"ID": "manjaro", "ID_LIKE": "arch"}, False, Family.ARCH),
        ("Linux", {"ID": "alpine"}, False, Family.LINUX),
        ("Linux", {"ID": "opensuse-tumbleweed", "ID_LIKE": "opensuse suse"}, False, Family.LINUX),
        ("Linux", {}, True, Family.TERMUX),  # Termux reports Linux; it must never answer to `linux`
    ],
)
def test_family_for(system: str, os_release: dict[str, str], termux: bool, expected: Family) -> None:
    assert family_for(system, os_release, termux=termux) is expected


def test_unsupported_system_is_an_error() -> None:
    with pytest.raises(ValueError, match="unsupported system: FreeBSD"):
        family_for("FreeBSD", {}, termux=False)


@pytest.mark.parametrize(
    ("os_release", "expected"),
    [
        ({"ID": "ubuntu", "VERSION_ID": "24.04", "VERSION_CODENAME": "noble"}, "ubuntu-24.04"),
        ({"ID": "debian", "VERSION_CODENAME": "trixie"}, "debian-trixie"),  # testing and sid have no VERSION_ID
        ({"ID": "alpine", "VERSION_ID": "3.21.0"}, "alpine-3.21"),  # a point release keeps its repo: v3.21
        ({"ID": "alpine", "VERSION_ID": "3.20.3"}, "alpine-3.20"),
        ({"ID": "opensuse-tumbleweed", "VERSION_ID": "20241104"}, None),  # a snapshot date, not a release
        ({"ID": "alpine", "VERSION_ID": "3.22.0_alpha20250108"}, None),  # edge: rolling, not 3.22 (unverified on edge)
        ({"ID": "opensuse-leap", "VERSION_ID": "15.6"}, "opensuse-leap-15.6"),
        ({"ID": "arch", "BUILD_ID": "rolling"}, None),
        ({"ID": "debian"}, None),
        ({}, None),
    ],
)
def test_release_for(os_release: dict[str, str], expected: str | None) -> None:
    assert release_for(os_release) == expected


def test_host_from() -> None:
    assert host_from("Linux", {"ID": "ubuntu", "ID_LIKE": "debian", "VERSION_ID": "24.04"}, termux=False) == Host(Family.UBUNTU, "ubuntu-24.04")
    phone = host_from("Linux", {}, termux=True)
    assert phone == Host(Family.TERMUX, None)
    assert phone.tags == tuple(Tag(t) for t in ("termux", "android", "unix", "any"))
    assert host_from("Windows", {}, termux=False).tags == (Tag("windows"), Tag("any"))


def test_universe_hosts_cover_every_family() -> None:
    assert universe_hosts() == tuple(Host(family, None) for family in Family)
