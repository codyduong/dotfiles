"""Where am I running? The one place that knows Termux is not "linux" and which tags a distro answers to.

The catalog says things like `termux = "pkg:git"` or `debian = "apt:git"`; `Host.tags` is the ordered list
of tags this machine answers to, most specific first. `tags_for` is the whole OS-detection policy and is a
pure function of (system, os-release, termux flag), so tests cover every OS from one machine.
"""

from __future__ import annotations

import os
import platform
import sys
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Final, NewType

Tag = NewType("Tag", str)

# Every tag a catalog line may use. A catalog key outside this set is a load error (typo guard).
KNOWN_TAGS: Final[frozenset[Tag]] = frozenset(
    Tag(t)
    for t in ("any", "unix", "linux", "windows", "macos", "debian", "ubuntu", "fedora", "arch", "termux", "android")
)


@dataclass(frozen=True, slots=True)
class Host:
    name: str  # machine name: names the tracked machine file (if any) and the report
    tags: tuple[Tag, ...]  # ("ubuntu", "debian", "linux", "unix", "any"), most specific first
    mise_os: str  # what mise calls this OS in `os = [...]`: windows | linux | macos | android
    release: str | None  # "ubuntu-24.04": scopes host-lock entries of release-bound managers; None elsewhere


# One row per OS family a catalog line can target. `universe_hosts` feeds the universe lock.
def _t(*tags: str) -> tuple[Tag, ...]:
    return tuple(Tag(t) for t in tags)


def tags_for(system: str, os_release: Mapping[str, str], *, termux: bool) -> tuple[Tag, ...]:
    """The only OS-detection policy. `system` is platform.system(); os_release is /etc/os-release as a dict."""
    if termux:  # checked first: Termux reports system == "Linux" and mise reports os = "android"
        return _t("termux", "android", "unix", "any")
    if system == "Windows":
        return _t("windows", "any")
    if system == "Darwin":
        return _t("macos", "unix", "any")
    if system == "Linux":
        ids = {os_release.get("ID", ""), *os_release.get("ID_LIKE", "").split()}
        if "ubuntu" in ids:
            return _t("ubuntu", "debian", "linux", "unix", "any")
        if "debian" in ids:
            return _t("debian", "linux", "unix", "any")
        if ids & {"fedora", "rhel", "centos"}:
            return _t("fedora", "linux", "unix", "any")
        if ids & {"arch", "manjaro"}:
            return _t("arch", "linux", "unix", "any")
        return _t("linux", "unix", "any")
    raise ValueError(f"unsupported system: {system}")


def release_for(tags: tuple[Tag, ...], os_release: Mapping[str, str]) -> str | None:
    """Release-bound managers (apt, dnf, ...) keep a build only while its release's repo carries it."""
    if {Tag("debian"), Tag("fedora")} & set(tags):
        return f"{os_release.get('ID', '')}-{os_release.get('VERSION_ID', '')}"
    return None


def mise_os_for(tags: tuple[Tag, ...]) -> str:
    for tag, name in (("windows", "windows"), ("macos", "macos"), ("termux", "android"), ("linux", "linux")):
        if Tag(tag) in tags:
            return name
    raise ValueError(f"no mise OS for tags {tags}")


def detect() -> Host:
    """IO shell around the pure functions above."""
    termux = "TERMUX_VERSION" in os.environ or Path("/data/data/com.termux/files/usr").is_dir()
    system = platform.system()
    osr: Mapping[str, str] = platform.freedesktop_os_release() if system == "Linux" and not termux else {}
    tags = tags_for(system, osr, termux=termux)
    mos = mise_os_for(tags)
    return Host(
        name=platform.node(),
        tags=tags,
        mise_os=mos,
        release=release_for(tags, osr),
    )


def universe_hosts() -> tuple[Host, ...]:
    """Every OS family the catalog can target. The universe lock is computed for all of them."""
    rows = [
        ("windows", _t("windows", "any"), "windows"),
        ("macos", _t("macos", "unix", "any"), "macos"),
        ("ubuntu", _t("ubuntu", "debian", "linux", "unix", "any"), "linux"),
        ("fedora", _t("fedora", "linux", "unix", "any"), "linux"),
        ("arch", _t("arch", "linux", "unix", "any"), "linux"),
        ("termux", _t("termux", "android", "unix", "any"), "android"),
    ]
    return tuple(Host(n, t, o, None) for n, t, o in rows)


def refresh_env() -> None:
    """Windows only: winget (and any installer) never refreshes the running process's PATH. Rebuild it.

    TODO: read HKLM\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment:Path and HKCU\\Environment:Path
    with winreg (stdlib), expand %VARS%, join machine then user, then append entries the current PATH had that the
    registry lacks. No-op on other platforms. This is the install.ps1 failure mode; mise documents the same
    limit for itself [D:bootstrap/packages/index.md "winget ... never use sudo", S:package_plugin.rs:228-237].
    """
    if sys.platform != "win32":
        return
    raise NotImplementedError


def repo_root() -> Path:
    """The dotfiles checkout. Order: $TOOL_HOME, ~/.config/tool/home (one line, written by stage0), ~/dotfiles.
    The engine reads and writes the checkout, never a deployed copy, and never names the repo itself."""
    raise NotImplementedError


def state_dir() -> Path:
    """Machine-local state: selection.toml, seen.toml, deployed.json. ~/.config/tool on every OS (mise's own
    Windows config also lives under ~/.config/mise, so this is no stranger there)."""
    raise NotImplementedError
