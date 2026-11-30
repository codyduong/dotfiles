"""Executors for the managers mise does not drive. To the lock policy they look like a mise-driven manager: a request
in (`Pinned` | `Downgrade` | `Latest`), the installed version out.

Every process goes through `Run`, so tests drive the managers with a fake and no package is touched.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import ClassVar, Protocol, assert_never

from .compile import NativeReq
from .kinds import Kind
from .locks import Downgrade, Install, Latest, Pinned


@dataclass(frozen=True, slots=True)
class Outcome:
    ok: bool
    installed: str | None  # version found after the attempt
    detail: str


class NativeManager(Protocol):
    kind: ClassVar[Kind]
    noun: ClassVar[str]  # what it manages, plural: "PowerShell modules"

    def available(self) -> bool: ...
    def installed(self) -> Mapping[str, str]: ...  # bare package name -> version; locks.installed_on keys them
    def apply(self, req: NativeReq) -> Outcome: ...  # install or converge to the request; never downgrade on Latest
    def upgrade(self, pkg: str) -> Outcome: ...


# argv, extra environment -> the finished process (text, never raises on a non-zero exit)
Run = Callable[[Sequence[str], Mapping[str, str]], subprocess.CompletedProcess[str]]


def run_process(argv: Sequence[str], env: Mapping[str, str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        list(argv),
        env={**os.environ, **env},
        stdin=subprocess.DEVNULL,  # output is captured, so a prompt would hang unseen: fail it instead
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )


def _wanted(request: Install) -> str | None:
    """The exact version a request needs, or None for whatever is newest."""
    match request:
        case Pinned(version, _) | Downgrade(version):
            return version
        case Latest():
            return None
        case _ as unreachable:
            assert_never(unreachable)


def _failure(proc: subprocess.CompletedProcess[str]) -> str:
    return (proc.stderr.strip() or proc.stdout.strip() or f"exit {proc.returncode}").splitlines()[-1]


@dataclass(frozen=True, slots=True)
class PkgManager:
    """Termux `pkg`. No root, no sudo, no pins: Termux's repo keeps only the newest build."""

    kind: ClassVar[Kind] = Kind.PKG
    noun: ClassVar[str] = "Termux packages"
    run: Run = field(default=run_process)

    def available(self) -> bool:
        return "TERMUX_VERSION" in os.environ and shutil.which("pkg") is not None

    def installed(self) -> Mapping[str, str]:
        proc = self.run(["dpkg-query", "-W", "-f=${Package}\t${Version}\t${db:Status-Status}\n"], {})
        rows = (line.split("\t") for line in proc.stdout.splitlines())
        return {r[0]: r[1] for r in rows if len(r) == 3 and r[2] == "installed"}

    def apply(self, req: NativeReq) -> Outcome:
        have = self.installed().get(req.id)
        if (version := _wanted(req.request)) is not None:
            if have == version:
                return Outcome(True, have, "already installed")
            return Outcome(False, have, f"pkg keeps only the newest build; it cannot install {version}")
        if have is not None:
            return Outcome(True, have, "already installed")
        return self._install(req.id)

    def upgrade(self, pkg: str) -> Outcome:
        return self._install(pkg)  # `pkg install` upgrades an installed package in place

    def _install(self, pkg: str) -> Outcome:
        # A changed config file of an upgraded package: keep the one on the machine instead of asking.
        proc = self.run(["pkg", "install", "-y", "-o", "Dpkg::Options::=--force-confold", pkg], {})
        have = self.installed().get(pkg)
        if proc.returncode != 0 or have is None:
            return Outcome(False, have, _failure(proc))
        return Outcome(True, have, "installed")


# Plain error text, and stop at the first error so the exit code says whether the cmdlet worked. Arguments travel in
# environment variables, never spliced into the script.
_PS_PRELUDE = "$PSStyle.OutputRendering = 'PlainText'; $ErrorActionPreference = 'Stop'; "
_PS_LIST = (
    "Get-InstalledPSResource -Name $env:IRERU_PSRESOURCE -ErrorAction SilentlyContinue | ForEach-Object { "
    """"{0}`t{1}{2}" -f $_.Name, $_.Version, $(if ($_.Prerelease) { '-' + $_.Prerelease } else { '' }) }"""
)
_PS_INSTALL = (
    "$p = @{ Name = $env:IRERU_PSRESOURCE; Repository = 'PSGallery'; Scope = 'CurrentUser'; TrustRepository = $true; "
    "AcceptLicense = $true; Quiet = $true }; "
    "if ($env:IRERU_PSRESOURCE_VERSION) { $p.Version = $env:IRERU_PSRESOURCE_VERSION }; "
    "if ($env:IRERU_PSRESOURCE_PRERELEASE) { $p.Prerelease = $true }; "
    "Install-PSResource @p"
)
_PS_UPDATE = (
    "Update-PSResource -Name $env:IRERU_PSRESOURCE -Repository PSGallery -Scope CurrentUser -TrustRepository "
    "-AcceptLicense -Quiet"
)


def _version_key(version: str) -> tuple[tuple[int, ...], bool, str]:
    """NuGet order, as far as PSGallery modules need it: numeric parts, then a release above its prereleases."""
    core, _, pre = version.partition("-")
    return tuple(int(p) if p.isdigit() else 0 for p in core.split(".")), not pre, pre.casefold()


def _newest(versions: Sequence[str]) -> str | None:
    return max(versions, key=_version_key) if versions else None


@dataclass(frozen=True, slots=True)
class PsGallery:
    """PowerShell Gallery through PSResourceGet (in the box from pwsh 7.4), CurrentUser scope: no elevation. Needs
    `pwsh` on PATH, so it runs after host packages and a PATH refresh. Versions sit side by side, so a pin installs
    next to a newer version instead of replacing it."""

    kind: ClassVar[Kind] = Kind.PSGALLERY
    noun: ClassVar[str] = "PowerShell modules"
    run: Run = field(default=run_process)

    def available(self) -> bool:
        return shutil.which("pwsh") is not None

    def _pwsh(self, script: str, env: Mapping[str, str]) -> subprocess.CompletedProcess[str]:
        return self.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", _PS_PRELUDE + script], env)

    def _versions(self, name: str = "*") -> dict[str, list[str]]:
        """Name -> every installed version, `2.4.0-beta0` style. The name as PowerShell reports it."""
        out: dict[str, list[str]] = {}
        for line in self._pwsh(_PS_LIST, {"IRERU_PSRESOURCE": name}).stdout.splitlines():
            found, _, version = line.partition("\t")
            if version:
                out.setdefault(found, []).append(version)
        return out

    def _of(self, name: str) -> list[str]:
        return [v for vs in self._versions(name).values() for v in vs]

    def installed(self) -> Mapping[str, str]:
        """The newest installed version of each module: the one `Import-Module` loads."""
        return {name: v for name, vs in self._versions().items() if (v := _newest(vs)) is not None}

    def apply(self, req: NativeReq) -> Outcome:
        version = _wanted(req.request)
        have = self._of(req.id)
        if version is None and have:
            return Outcome(True, _newest(have), "already installed")
        if version is not None and version.casefold() in (v.casefold() for v in have):
            return Outcome(True, version, "already installed")
        prerelease = req.opts.get("prerelease") is True or (version is not None and "-" in version)
        env = {"IRERU_PSRESOURCE": req.id, "IRERU_PSRESOURCE_VERSION": version or ""}
        proc = self._pwsh(_PS_INSTALL, {**env, "IRERU_PSRESOURCE_PRERELEASE": "1" if prerelease else ""})
        after = self._of(req.id)
        got = _newest(after) if version is None else next((v for v in after if v.casefold() == version.casefold()), None)
        if proc.returncode != 0 or got is None:
            return Outcome(False, _newest(after), _failure(proc))
        return Outcome(True, got, "installed")

    def upgrade(self, pkg: str) -> Outcome:
        before = _newest(self._of(pkg))
        proc = self._pwsh(_PS_UPDATE, {"IRERU_PSRESOURCE": pkg})
        after = _newest(self._of(pkg))
        if proc.returncode != 0 or after is None:
            return Outcome(False, after, _failure(proc))
        return Outcome(True, after, "upgraded" if after != before else "already the newest")


MANAGERS: Mapping[Kind, NativeManager] = {m.kind: m for m in (PkgManager(), PsGallery())}
