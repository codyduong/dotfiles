"""What a source kind IS: which executor handles it, and how its versions can be pinned.

One table (`info`) owns both facts. Validation (model), routing (compile) and lock policy (locks) all
read it, so adding a package manager is one `Kind` member plus one `match` arm, and the type checker
fails the build if an arm is missing (`assert_never`). Nothing else lists kinds.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from typing import NewType, assert_never


class Kind(StrEnum):
    # mise [tools]: any mise tool spec (core, aqua, github, http, npm, cargo, pipx ...) is the id after "mise:"
    MISE = "mise"
    # host managers that `mise bootstrap packages` already drives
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
    # managers mise lacks, executed by native.py
    PKG = "pkg"  # Termux
    PSGALLERY = "psgallery"
    # not packages
    SCRIPT = "script"  # env/scripts/<id>/{test,run}: idempotent, `test` exits 0 when already satisfied
    DOTFILES = "dotfiles"  # a tree in the checkout deployed into $HOME (deploy.py)


# A community provider is a mise package-manager plugin declared in env/tool.toml [kinds.<name>].
PluginKind = NewType("PluginKind", str)


class Route(StrEnum):
    TOOL = "tool"  # compiled into [tools]; versions pinned by mise.lock
    MISE_PKG = "mise-pkg"  # compiled into [bootstrap.packages]; executed by `mise bootstrap packages`
    PLUGIN = "plugin"  # same, plus [bootstrap.plugins]
    NATIVE = "native"  # executed by native.py
    LOCAL = "local"  # scripts and dotfiles


class Pin(StrEnum):
    """Can this source reinstall an old version later? Decides what the host lock may promise."""

    NONE = "none"  # tools (mise.lock owns it), scripts, dotfiles: no host-lock entry
    IMMUTABLE = "immutable"  # every published version stays installable (PSGallery)
    PRUNABLE = "prunable"  # old versions vanish with no release boundary (winget, scoop, choco)
    RELEASE_BOUND = "release-bound"  # a build lives while its distro release's repo carries it (apt, dnf, ...)
    ROLLING = "rolling"  # only the newest build installs (pacman, aur, brew, casks, flatpak, Termux pkg)


@dataclass(frozen=True, slots=True)
class KindInfo:
    route: Route
    pin: Pin


def info(kind: Kind) -> KindInfo:
    match kind:
        case Kind.MISE:
            return KindInfo(Route.TOOL, Pin.NONE)
        case Kind.WINGET | Kind.SCOOP | Kind.CHOCO:
            return KindInfo(Route.MISE_PKG, Pin.PRUNABLE)
        case Kind.APT | Kind.DNF | Kind.ZYPPER | Kind.APK:
            return KindInfo(Route.MISE_PKG, Pin.RELEASE_BOUND)
        case Kind.PACMAN | Kind.AUR | Kind.BREW | Kind.BREW_CASK | Kind.FLATPAK | Kind.FLATPAK_USER:
            return KindInfo(Route.MISE_PKG, Pin.ROLLING)
        case Kind.PKG:
            return KindInfo(Route.NATIVE, Pin.ROLLING)
        case Kind.PSGALLERY:
            return KindInfo(Route.NATIVE, Pin.IMMUTABLE)
        case Kind.SCRIPT | Kind.DOTFILES:
            return KindInfo(Route.LOCAL, Pin.NONE)
        case _ as unreachable:
            assert_never(unreachable)


def route_of(kind: Kind | PluginKind) -> Route:
    return info(kind).route if isinstance(kind, Kind) else Route.PLUGIN
