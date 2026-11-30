"""Which OS family a machine is, and which catalog tags it answers to. Pure: detection inputs are arguments.

The one place that knows Termux is not "linux" and which distro answers to which tags. `_TAGS` is the one table:
the tag vocabulary, detection and the universe hosts all derive from it.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from enum import StrEnum
from typing import Final, NewType

Tag = NewType("Tag", str)


class Family(StrEnum):
    WINDOWS = "windows"
    MACOS = "macos"
    UBUNTU = "ubuntu"
    DEBIAN = "debian"
    FEDORA = "fedora"
    ARCH = "arch"
    LINUX = "linux"  # any other distribution: Alpine, openSUSE, ...
    TERMUX = "termux"


# Family -> the tags it answers to, most specific first.
_TAGS: Final[Mapping[Family, tuple[Tag, ...]]] = {
    family: tuple(Tag(t) for t in tags.split())
    for family, tags in (
        (Family.WINDOWS, "windows any"),
        (Family.MACOS, "macos unix any"),
        (Family.UBUNTU, "ubuntu debian linux unix any"),
        (Family.DEBIAN, "debian linux unix any"),
        (Family.FEDORA, "fedora linux unix any"),
        (Family.ARCH, "arch linux unix any"),
        (Family.LINUX, "linux unix any"),
        (Family.TERMUX, "termux android unix any"),
    )
}

# Every tag a catalog line may use. A catalog key outside this set is a load error (typo guard).
KNOWN_TAGS: Final[frozenset[Tag]] = frozenset(t for tags in _TAGS.values() for t in tags)


@dataclass(frozen=True, slots=True)
class Host:
    family: Family
    release: str | None  # "ubuntu-24.04": scopes host-lock entries of release-bound managers

    @property
    def tags(self) -> tuple[Tag, ...]:
        return _TAGS[self.family]


def family_for(system: str, os_release: Mapping[str, str], *, termux: bool) -> Family:
    """The whole OS-detection policy. `system` is platform.system(); os_release is /etc/os-release as a dict."""
    if termux:  # first: Termux reports system == "Linux"
        return Family.TERMUX
    if system == "Windows":
        return Family.WINDOWS
    if system == "Darwin":
        return Family.MACOS
    if system == "Linux":
        ids = {os_release.get("ID", ""), *os_release.get("ID_LIKE", "").split()}
        if "ubuntu" in ids:
            return Family.UBUNTU
        if "debian" in ids:
            return Family.DEBIAN
        if ids & {"fedora", "rhel", "centos"}:
            return Family.FEDORA
        if ids & {"arch", "manjaro"}:
            return Family.ARCH
        return Family.LINUX
    raise ValueError(f"unsupported system: {system}")


# Distributions whose VERSION_ID is too fine to key a lock entry by. Alpine's repository is per major.minor
# (v3.23 serves 3.23.0 to 3.23.3); Tumbleweed's VERSION_ID is a snapshot date on a rolling repository. Alpine edge
# is rolling too: its VERSION_ID is the next release plus a suffix (`3.22.0_alpha20250108`), so a `_` marks it.
_MAJOR_MINOR: Final[frozenset[str]] = frozenset({"alpine"})
_ROLLING: Final[frozenset[str]] = frozenset({"opensuse-tumbleweed"})


def release_for(os_release: Mapping[str, str]) -> str | None:
    """`<ID>-<VERSION_ID>`, or `<ID>-<VERSION_CODENAME>` where there is no version (Debian testing and sid).
    None when os-release names neither, or the distribution is rolling: there is no release to scope an entry to."""
    distro = os_release.get("ID")
    if not distro or distro in _ROLLING:
        return None
    version = os_release.get("VERSION_ID")
    if version and distro in _MAJOR_MINOR:
        if "_" in version:
            return None
        version = ".".join(version.split(".")[:2])
    version = version or os_release.get("VERSION_CODENAME")
    return f"{distro}-{version}" if version else None


def host_from(system: str, os_release: Mapping[str, str], *, termux: bool) -> Host:
    return Host(family_for(system, os_release, termux=termux), release_for(os_release))


def universe_hosts() -> tuple[Host, ...]:
    """One host per family, for the universe lock and `compile --host`. No release: a universe host stands for every
    release of its family."""
    return tuple(Host(family, None) for family in Family)
