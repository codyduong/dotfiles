"""What a source kind IS: its executor, how its versions pin, what options it takes, how its ids compare.

`info` is the one table. Validation (model), routing (compile) and lock policy (locks) all read it, so a new
package manager is one `Kind` member plus one arm, and `assert_never` fails the type check if the arm is missing.
Only this file lists every kind; an executor in native.py names the one kind it runs.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from typing import NewType, assert_never


class Kind(StrEnum):
    MISE = "mise"  # any mise tool spec after "mise:" (core, aqua, github, http, npm, cargo, pipx ...)
    # host managers that `mise bootstrap packages` drives
    WINGET = "winget"
    SCOOP = "scoop"
    CHOCO = "choco"
    APT = "apt"
    DNF = "dnf"
    ZYPPER = "zypper"
    APK = "apk"
    PACMAN = "pacman"
    AUR = "aur"
    BREW = "brew"
    BREW_CASK = "brew-cask"
    FLATPAK = "flatpak"
    FLATPAK_USER = "flatpak-user"
    # managers mise lacks, run by native.py
    PKG = "pkg"  # Termux
    PSGALLERY = "psgallery"
    # not packages
    SCRIPT = "script"  # env/scripts/<id>/{test,run}: `test` exits 0 when already satisfied
    DOTFILES = "dotfiles"  # a tree in the checkout, deployed into $HOME


# A community provider: a mise package-manager plugin declared in env/ireru.toml [kinds.<name>].
PluginKind = NewType("PluginKind", str)


class Route(StrEnum):
    TOOL = "tool"  # [tools]; versions pinned by mise.lock
    MISE_PKG = "mise-pkg"  # [bootstrap.packages]
    PLUGIN = "plugin"  # [bootstrap.packages] plus [bootstrap.plugins]
    NATIVE = "native"  # native.py
    SCRIPT = "script"
    DOTFILES = "dotfiles"


class Pin(StrEnum):
    """Can this source reinstall an old version later? Decides what the host lock may promise."""

    NONE = "none"  # tools (mise.lock owns them), scripts, dotfiles: no host-lock entry
    IMMUTABLE = "immutable"  # every published version stays installable
    PRUNABLE = "prunable"  # old versions vanish with no release boundary
    RELEASE_BOUND = "release-bound"  # a build lives while its distro release's repo carries it
    ROLLING = "rolling"  # only the newest build installs


@dataclass(frozen=True, slots=True)
class KindInfo:
    route: Route
    pin: Pin
    # Can the manager move an installed package DOWN to a pin? When False, `locks.decide` reports `ahead-of-lock`
    # instead of emitting a pin that would fail the manager's whole batch. Flipping it needs a downgrade executor only.
    can_downgrade: bool
    # Option keys besides `use`, `version` and `lock`. None: any key, passed to mise as a tool option.
    opts: frozenset[str] | None
    case_insensitive_ids: bool  # "Git.Git" and "git.git" are one package

    @property
    def takes_version_list(self) -> bool:
        return self.route is Route.TOOL

    @property
    def takes_hand_pin(self) -> bool:
        return self.pin in (Pin.IMMUTABLE, Pin.PRUNABLE, Pin.RELEASE_BOUND)


def info(kind: Kind) -> KindInfo:
    match kind:
        case Kind.MISE:
            return KindInfo(Route.TOOL, Pin.NONE, can_downgrade=False, opts=None, case_insensitive_ids=False)
        case Kind.WINGET | Kind.SCOOP | Kind.CHOCO:
            return KindInfo(Route.MISE_PKG, Pin.PRUNABLE, can_downgrade=False, opts=frozenset(), case_insensitive_ids=True)
        case Kind.APT | Kind.DNF:  # mise passes no downgrade flag to either
            return KindInfo(Route.MISE_PKG, Pin.RELEASE_BOUND, can_downgrade=False, opts=frozenset(), case_insensitive_ids=False)
        case Kind.ZYPPER | Kind.APK:  # unverified, so no downgrade
            return KindInfo(Route.MISE_PKG, Pin.RELEASE_BOUND, can_downgrade=False, opts=frozenset(), case_insensitive_ids=False)
        case Kind.PACMAN | Kind.AUR | Kind.BREW | Kind.BREW_CASK | Kind.FLATPAK | Kind.FLATPAK_USER:
            return KindInfo(Route.MISE_PKG, Pin.ROLLING, can_downgrade=False, opts=frozenset(), case_insensitive_ids=False)
        case Kind.PKG:
            return KindInfo(Route.NATIVE, Pin.ROLLING, can_downgrade=False, opts=frozenset(), case_insensitive_ids=False)
        case Kind.PSGALLERY:
            return KindInfo(
                Route.NATIVE, Pin.IMMUTABLE, can_downgrade=False, opts=frozenset({"prerelease"}), case_insensitive_ids=True
            )
        case Kind.SCRIPT:
            return KindInfo(Route.SCRIPT, Pin.NONE, can_downgrade=False, opts=frozenset(), case_insensitive_ids=False)
        case Kind.DOTFILES:
            return KindInfo(
                Route.DOTFILES, Pin.NONE, can_downgrade=False, opts=frozenset({"target", "exclude", "mode"}), case_insensitive_ids=False
            )
        case _ as unreachable:
            assert_never(unreachable)


def plugin_info(pin: Pin) -> KindInfo:
    """A plugin kind: its pin class comes from its [kinds.<name>] declaration; it takes no options."""
    return KindInfo(Route.PLUGIN, pin, can_downgrade=False, opts=frozenset(), case_insensitive_ids=False)


def id_key(kind: Kind | PluginKind, pkg: str) -> str:
    """The form in which two ids of one kind are the same package."""
    return pkg.casefold() if isinstance(kind, Kind) and info(kind).case_insensitive_ids else pkg
