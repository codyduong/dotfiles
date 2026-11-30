"""Executors for the two managers mise has no built-in support for. Same shape as a mise-driven manager as far as
the lock logic can see: a request in (`Pinned` | `Latest`), the installed version out.

Why not Lua package plugins (round 1): a second language, two more repos, an API four months old, plugin packages
apply AFTER tools (step 17) so pwsh on Windows is only visible after a second run, and none of it is typed or
unit-tested here. Python is already the language; each manager is ~30 lines. A community provider that wants
mise's plugin API still works: declare it in env/tool.toml [kinds.<name>] and compile routes it to mise.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from typing import ClassVar, Protocol

from .compile import NativeReq
from .kinds import Kind


@dataclass(frozen=True, slots=True)
class Outcome:
    ok: bool
    installed: str | None  # version found after the attempt
    detail: str = ""


class NativeManager(Protocol):
    kind: ClassVar[Kind]

    def available(self) -> bool: ...
    def installed(self) -> Mapping[str, str]: ...
    def apply(self, req: NativeReq) -> Outcome: ...  # install or converge to the request; never downgrade on Latest
    def upgrade(self, pkg: str) -> Outcome: ...


class PkgManager:
    """Termux `pkg`. No root, no sudo, no pins: Termux's repo keeps only the newest build (rolling)."""

    kind: ClassVar[Kind] = Kind.PKG

    def available(self) -> bool:
        raise NotImplementedError("shutil.which('pkg') and TERMUX_VERSION")

    def installed(self) -> Mapping[str, str]:
        raise NotImplementedError("dpkg-query -W -f='${Package} ${Version}\\n'")

    def apply(self, req: NativeReq) -> Outcome:
        raise NotImplementedError("`pkg install -y <id>` unless installed; then re-read the version")

    def upgrade(self, pkg: str) -> Outcome:
        raise NotImplementedError("`pkg install -y <id>` upgrades an installed package in place")


class PsGallery:
    """PowerShell Gallery through PSResourceGet, CurrentUser scope: no elevation. Needs `pwsh` on PATH, which is
    why apply.py runs native managers after host packages and a PATH refresh."""

    kind: ClassVar[Kind] = Kind.PSGALLERY

    def available(self) -> bool:
        raise NotImplementedError("shutil.which('pwsh')")

    def installed(self) -> Mapping[str, str]:
        raise NotImplementedError("pwsh -NoProfile -c 'Get-InstalledPSResource | % { \"$($_.Name) $($_.Version)\" }'")

    def apply(self, req: NativeReq) -> Outcome:
        raise NotImplementedError("Install-PSResource -Name -Version <pin> -Scope CurrentUser -TrustRepository [-Prerelease]")

    def upgrade(self, pkg: str) -> Outcome:
        raise NotImplementedError("Install-PSResource -Name <pkg> (newest), then read the version")


MANAGERS: Mapping[Kind, NativeManager] = {Kind.PKG: PkgManager(), Kind.PSGALLERY: PsGallery()}
