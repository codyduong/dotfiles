"""Executors for the managers mise does not drive. To the lock policy they look like a mise-driven manager: a request
in (`Pinned` | `Downgrade` | `Latest`), the installed version out.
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
    detail: str


class NativeManager(Protocol):
    kind: ClassVar[Kind]

    def available(self) -> bool: ...
    def installed(self) -> Mapping[str, str]: ...  # bare package name -> version; locks.installed_on keys them
    def apply(self, req: NativeReq) -> Outcome: ...  # install or converge to the request; never downgrade on Latest
    def upgrade(self, pkg: str) -> Outcome: ...


class PkgManager:
    """Termux `pkg`. No root, no sudo, no pins: Termux's repo keeps only the newest build."""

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
    """PowerShell Gallery through PSResourceGet, CurrentUser scope: no elevation. Needs `pwsh` on PATH, so it runs
    after host packages and a PATH refresh."""

    kind: ClassVar[Kind] = Kind.PSGALLERY

    def available(self) -> bool:
        raise NotImplementedError("shutil.which('pwsh')")

    def installed(self) -> Mapping[str, str]:
        raise NotImplementedError("pwsh -NoProfile -c 'Get-InstalledPSResource | % { \"$($_.Name) $($_.Version)\" }'")

    def apply(self, req: NativeReq) -> Outcome:
        raise NotImplementedError("Install-PSResource -Name -Version <pin> -Scope CurrentUser -TrustRepository [-Prerelease]")

    def upgrade(self, pkg: str) -> Outcome:
        raise NotImplementedError("Install-PSResource -Name <pkg> (newest), then read the version")


MANAGERS: Mapping[Kind, NativeManager] = {m.kind: m for m in (PkgManager(), PsGallery())}
