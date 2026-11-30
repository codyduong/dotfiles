"""The native managers against a fake process runner: what each would run, and what it reports back."""

from __future__ import annotations

import re
import shutil
import subprocess
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field

import pytest

from ireru.compile import NativeReq
from ireru.kinds import Kind
from ireru.locks import Install, Latest, Pinned
from ireru.native import Outcome, PkgManager, PsGallery
from ireru.tomlw import TomlValue

PWSH = ["pwsh", "-NoProfile", "-NonInteractive", "-Command"]


@dataclass
class FakeGallery:
    """Installed modules, and a gallery whose newest version of anything is 9.0.0."""

    modules: dict[str, list[str]]
    refuse: str | None = None  # the error text Install-PSResource gives, if it fails
    installs: list[dict[str, str]] = field(default_factory=list)

    def __call__(self, argv: Sequence[str], env: Mapping[str, str]) -> subprocess.CompletedProcess[str]:
        assert list(argv[:4]) == PWSH
        script, name = argv[4], env["IRERU_PSRESOURCE"]
        assert script.startswith("$PSStyle.OutputRendering = 'PlainText'; $ErrorActionPreference = 'Stop'; ")
        if "Get-InstalledPSResource" in script:
            matching = {m: vs for m, vs in self.modules.items() if name == "*" or name.casefold() == m.casefold()}
            rows = [f"{m}\t{v}" for m, vs in matching.items() for v in vs]
            return subprocess.CompletedProcess(argv, 0, "\n".join(rows) + "\n", "")
        if "Install-PSResource" in script or "Update-PSResource" in script:
            verb = "Install" if "Install-PSResource" in script else "Update"
            self.installs.append(
                {"verb": verb, "name": name}
                | {k: env[f"IRERU_PSRESOURCE_{k.upper()}"] for k in ("version", "prerelease") if f"IRERU_PSRESOURCE_{k.upper()}" in env}
            )
            if self.refuse is not None:
                return subprocess.CompletedProcess(argv, 1, "", f"{verb}-PSResource: {self.refuse}\n")
            self.modules.setdefault(name, []).append(env.get("IRERU_PSRESOURCE_VERSION") or "9.0.0")
            return subprocess.CompletedProcess(argv, 0, "", "")
        raise AssertionError(script)


def req(name: str, request: Install, opts: Mapping[str, TomlValue] | None = None) -> NativeReq:
    return NativeReq(Kind.PSGALLERY, name, request, opts or {})


def test_installed_reports_the_newest_version_of_each_module() -> None:
    fake = FakeGallery({"PSReadLine": ["2.4.0-beta0", "2.4.5"], "psake": ["4.9.0", "5.0.2", "4.9.1"], "X": ["1.0.0-rc1", "1.0.0"]})
    assert PsGallery(fake).installed() == {"PSReadLine": "2.4.5", "psake": "5.0.2", "X": "1.0.0"}


def test_a_hand_pin_that_is_installed_runs_nothing() -> None:
    fake = FakeGallery({"PSFzf": ["2.7.0", "2.5.22"]})
    assert PsGallery(fake).apply(req("psfzf", Pinned("2.5.22", retry_unpinned=False))) == Outcome(True, "2.5.22", "already installed")
    assert fake.installs == []


def test_a_pin_installs_beside_a_newer_version() -> None:
    fake = FakeGallery({"PSFzf": ["2.7.0"]})
    assert PsGallery(fake).apply(req("PSFzf", Pinned("2.5.22", retry_unpinned=True))) == Outcome(True, "2.5.22", "installed")
    assert fake.installs == [{"verb": "Install", "name": "PSFzf", "version": "2.5.22", "prerelease": ""}]
    assert fake.modules == {"PSFzf": ["2.7.0", "2.5.22"]}


def test_latest_never_moves_an_installed_module() -> None:
    fake = FakeGallery({"posh-git": ["1.1.0"]})
    assert PsGallery(fake).apply(req("posh-git", Latest("no-entry"))) == Outcome(True, "1.1.0", "already installed")
    assert fake.installs == []


def test_prerelease_comes_from_the_catalog_option_or_the_version_string() -> None:
    fake = FakeGallery({})
    gallery = PsGallery(fake)
    assert gallery.apply(req("alias-tips", Latest("no-entry"), {"prerelease": True})) == Outcome(True, "9.0.0", "installed")
    assert gallery.apply(req("PSReadLine", Pinned("2.4.0-beta0", retry_unpinned=True))) == Outcome(True, "2.4.0-beta0", "installed")
    assert gallery.apply(req("posh-git", Latest("no-entry"))) == Outcome(True, "9.0.0", "installed")
    assert fake.installs == [
        {"verb": "Install", "name": "alias-tips", "version": "", "prerelease": "1"},
        {"verb": "Install", "name": "PSReadLine", "version": "2.4.0-beta0", "prerelease": "1"},
        {"verb": "Install", "name": "posh-git", "version": "", "prerelease": ""},
    ]


def test_a_failed_install_reports_the_cmdlet_error() -> None:
    fake = FakeGallery({"PSFzf": ["2.7.0"]}, refuse="No match was found for the specified search criteria")
    assert PsGallery(fake).apply(req("PSFzf", Pinned("2.5.99", retry_unpinned=False))) == Outcome(
        False, "2.7.0", "Install-PSResource: No match was found for the specified search criteria"
    )


def test_upgrade_updates_and_reads_back_the_newest() -> None:
    fake = FakeGallery({"posh-git": ["1.1.0"]})
    gallery = PsGallery(fake)
    assert gallery.upgrade("posh-git") == Outcome(True, "9.0.0", "upgraded")
    assert gallery.upgrade("posh-git") == Outcome(True, "9.0.0", "already the newest")
    assert fake.installs == [{"verb": "Update", "name": "posh-git"}, {"verb": "Update", "name": "posh-git"}]


@dataclass
class FakeTermux:
    packages: dict[str, str]
    fail: bool = False
    calls: list[list[str]] = field(default_factory=list)

    def __call__(self, argv: Sequence[str], env: Mapping[str, str]) -> subprocess.CompletedProcess[str]:
        if argv[0] == "dpkg-query":
            assert list(argv) == ["dpkg-query", "-W", "-f=${Package}\t${Version}\t${db:Status-Status}\n"]
            rows = [f"{p}\t{v}\tinstalled" for p, v in self.packages.items()] + ["gone\t1.0\tconfig-files"]
            return subprocess.CompletedProcess(argv, 0, "\n".join(rows) + "\n", "")
        self.calls.append(list(argv))
        if self.fail:
            return subprocess.CompletedProcess(argv, 100, "", "E: Unable to locate package nope\n")
        self.packages[argv[-1]] = "2.0"
        return subprocess.CompletedProcess(argv, 0, "", "")


def test_pkg_lists_installed_packages_only() -> None:
    assert PkgManager(FakeTermux({"git": "2.47.1"})).installed() == {"git": "2.47.1"}


def test_pkg_installs_what_is_missing_and_leaves_the_rest() -> None:
    fake = FakeTermux({"git": "2.47.1"})
    pkg = PkgManager(fake)
    assert pkg.apply(NativeReq(Kind.PKG, "git", Latest("rolling"), {})) == Outcome(True, "2.47.1", "already installed")
    assert pkg.apply(NativeReq(Kind.PKG, "ripgrep", Latest("rolling"), {})) == Outcome(True, "2.0", "installed")
    assert pkg.upgrade("git") == Outcome(True, "2.0", "installed")
    keep = ["-o", "Dpkg::Options::=--force-confold"]
    assert fake.calls == [["pkg", "install", "-y", *keep, "ripgrep"], ["pkg", "install", "-y", *keep, "git"]]


def test_pkg_cannot_pin_and_reports_a_failed_install() -> None:
    fake = FakeTermux({"git": "2.47.1"}, fail=True)
    pkg = PkgManager(fake)
    assert pkg.apply(NativeReq(Kind.PKG, "git", Pinned("2.47.1", retry_unpinned=False), {})) == Outcome(
        True, "2.47.1", "already installed"
    )
    assert pkg.apply(NativeReq(Kind.PKG, "git", Pinned("2.40", retry_unpinned=False), {})) == Outcome(
        False, "2.47.1", "pkg keeps only the newest build; it cannot install 2.40"
    )
    assert pkg.apply(NativeReq(Kind.PKG, "nope", Latest("rolling"), {})) == Outcome(False, None, "E: Unable to locate package nope")


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="needs pwsh")
def test_the_real_pwsh_lists_installed_modules_read_only() -> None:
    """The PowerShell text itself, against this machine: it parses, and every version reads as one."""
    for name, version in PsGallery().installed().items():
        assert re.fullmatch(r"\d+(\.\d+){1,3}(-[0-9A-Za-z.]+)?", version), (name, version)
