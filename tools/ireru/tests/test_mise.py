"""The mise CLI contract: the exact argv, cwd and environment each call sends, and how each reply is read."""

from __future__ import annotations

import json
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

import pytest

from ireru.kinds import Kind, PluginKind
from ireru.mise import Applied, Bump, Failed, LockChange, Mise, MiseError, Output, PkgState, Ran
from ireru.model import Found, PkgId

EXE = Path("C:/Users/me/.local/bin/mise.exe")
CONFIG = Path("C:/Users/me/.config/mise")
CWD = Path("C:/Users/me/.cache/ireru")


@dataclass
class Call:
    argv: list[str]
    cwd: Path
    env: dict[str, str]
    output: Output


@dataclass
class Recorder:
    """Records every call and answers each with the next reply."""

    replies: list[Ran] = field(default_factory=list)
    calls: list[Call] = field(default_factory=list)

    def __call__(self, argv: Sequence[str], cwd: Path, env: Mapping[str, str], output: Output) -> Ran:
        self.calls.append(Call(list(argv), cwd, dict(env), output))
        return self.replies.pop(0) if self.replies else Ran(0, "", "")

    def mise(self) -> Mise:
        return Mise(EXE, CONFIG, CWD, run=self)

    def only(self) -> Call:
        assert len(self.calls) == 1
        return self.calls[0]


def extra_env(call: Call, *names: str) -> dict[str, str]:
    return {n: call.env[n] for n in ("MISE_CONFIG_DIR", *names)}


def test_install_locked_dry_run_runs_locked_on_the_terminal() -> None:
    r = Recorder([Ran(1, "", "")])
    assert r.mise().install_locked(dry_run=True) == 1
    call = r.only()
    assert (call.argv, call.cwd, call.output) == ([str(EXE), "install", "--locked", "--dry-run"], CWD, Output.LIVE)
    assert extra_env(call, "MISE_LOCKED") == {"MISE_CONFIG_DIR": str(CONFIG), "MISE_LOCKED": "1"}


@pytest.mark.parametrize(
    ("bump", "dry_run", "tail"),
    [
        (None, False, []),
        (("jq", "node"), False, ["--bump", "jq", "node"]),
        ("all", True, ["--bump", "--dry-run"]),
    ],
)
def test_lock_runs_in_the_universe_dir_and_reads_the_changes(bump: Bump, dry_run: bool, tail: list[str]) -> None:
    universe = Path("C:/Users/me/.cache/ireru/universe")
    changes = [{"name": "jq", "backend": "aqua:jqlang/jq", "lockfile": "mise.lock", "old_versions": ["1.7.1"], "new_versions": ["1.8.1"]}]
    r = Recorder([Ran(0, json.dumps(changes), "")])
    got = r.mise().lock(universe, ["windows-x64", "linux-x64"], bump=bump, dry_run=dry_run)
    assert got == (LockChange("jq", ("1.7.1",), ("1.8.1",)),)
    call = r.only()
    assert call.argv == [str(EXE), "lock", "--platform", "windows-x64,linux-x64", "--json", *tail]
    assert (call.cwd, call.output) == (universe, Output.PARSED)
    assert extra_env(call, "MISE_TRUSTED_CONFIG_PATHS") == {"MISE_CONFIG_DIR": str(CONFIG), "MISE_TRUSTED_CONFIG_PATHS": str(universe)}


def test_packages_upgrade_names_each_package() -> None:
    r = Recorder()
    assert r.mise().packages_upgrade(["apt:git", "apt:neovim"]) == 0
    assert (r.only().argv, r.only().output) == ([str(EXE), "bootstrap", "packages", "upgrade", "--yes", "apt:git", "apt:neovim"], Output.LIVE)
    r = Recorder()
    r.mise().packages_upgrade([], dry_run=True)
    assert r.only().argv == [str(EXE), "bootstrap", "packages", "upgrade", "--yes", "--dry-run"]


def test_packages_status_reads_every_manager_and_keeps_the_version_verbatim() -> None:
    status = {
        "winget": {
            "available": True,
            "packages": [
                {"package": "Git.Git", "requested_version": "latest", "desired_state": "present", "state": "installed", "installed_version": "2.55.0"},
                {"package": "jqlang.jq", "requested_version": "1.8.1", "desired_state": "present", "state": "missing", "installed_version": None},
                {"package": "Microsoft.WindowsSDK.10.0.28000", "requested_version": "latest", "desired_state": "present", "state": "installed", "installed_version": "<"},
            ],
        },
        "foo": {"available": True, "packages": [{"package": "bar", "requested_version": "latest", "desired_state": "present", "state": "missing", "installed_version": ""}]},
    }
    r = Recorder([Ran(0, json.dumps(status), "")])
    assert r.mise().packages_status() == (
        PkgState(Found(Kind.WINGET, PkgId("Git.Git")), "installed", True, "2.55.0"),
        PkgState(Found(Kind.WINGET, PkgId("jqlang.jq")), "missing", False, None),
        PkgState(Found(Kind.WINGET, PkgId("Microsoft.WindowsSDK.10.0.28000")), "installed", True, "<"),
        PkgState(Found(PluginKind("foo"), PkgId("bar")), "missing", False, None),
    )
    assert (r.only().argv, r.only().output) == ([str(EXE), "bootstrap", "packages", "status", "--json"], Output.PARSED)


def test_packages_status_refuses_a_failed_call() -> None:
    r = Recorder([Ran(2, "", "")])
    with pytest.raises(MiseError, match=r"^`mise bootstrap packages status --json` exited 2$"):
        r.mise().packages_status()


def test_packages_apply_tells_a_version_winget_lacks_from_an_installer_failure() -> None:
    err = (
        "mise ERROR winget install jqlang.jq failed with exit code: 0x8a150017\n"
        "mise ERROR winget install Microsoft.PowerShell failed with exit code: 0x80070643\n"
    )
    r = Recorder([Ran(1, "", err)])
    assert r.mise().packages_apply() == Applied(
        1,
        (
            Failed(Found(Kind.WINGET, PkgId("jqlang.jq")), "0x8a150017", version_gone=True),
            Failed(Found(Kind.WINGET, PkgId("Microsoft.PowerShell")), "0x80070643", version_gone=False),
        ),
    )
    assert (r.only().argv, r.only().output) == ([str(EXE), "bootstrap", "packages", "apply", "--yes"], Output.TEED)
    assert Recorder([Ran(0, "", err)]).mise().packages_apply() == Applied(0, ())


def test_exec_never_installs_and_stays_locked() -> None:
    r = Recorder()
    r.mise().exec(["pwsh", "-File", "test.ps1"])
    call = r.only()
    assert (call.argv, call.output) == ([str(EXE), "exec", "--", "pwsh", "-File", "test.ps1"], Output.LIVE)
    assert extra_env(call, "MISE_LOCKED", "MISE_EXEC_AUTO_INSTALL") == {
        "MISE_CONFIG_DIR": str(CONFIG),
        "MISE_LOCKED": "1",
        "MISE_EXEC_AUTO_INSTALL": "0",
    }


def test_self_update_and_lock_check_run_on_the_terminal() -> None:
    universe = Path("C:/Users/me/.cache/ireru/universe")
    r = Recorder([Ran(0, "", ""), Ran(1, "", "")])
    assert (r.mise().self_update("2026.11.14"), r.mise().lock_check(universe)) == (0, 1)
    assert [(c.argv, c.cwd, c.output) for c in r.calls] == [
        ([str(EXE), "self-update", "2026.11.14", "--yes"], CWD, Output.LIVE),
        ([str(EXE), "lock", "--check"], universe, Output.LIVE),
    ]


def test_discover_reads_the_config_dir_and_the_mise_from_the_environment(tmp_path: Path) -> None:
    exe = tmp_path / "mise-2026.11.14.exe"
    exe.write_bytes(b"")
    environ = {"IRERU_MISE": str(exe), "XDG_CONFIG_HOME": str(tmp_path / "xdg")}
    mise = Mise.discover(tmp_path, environ, termux=False)
    assert (mise.exe, mise.config_dir, mise.cwd) == (exe, tmp_path / "xdg" / "mise", tmp_path / ".cache" / "ireru")
    assert mise.cwd.is_dir()
    mise = Mise.discover(tmp_path, {**environ, "MISE_CONFIG_DIR": str(tmp_path / "cfg")}, termux=False)
    assert mise.config_dir == tmp_path / "cfg"
    with pytest.raises(MiseError, match="^no mise at "):
        Mise.discover(tmp_path, {"PREFIX": str(tmp_path / "usr")}, termux=True)
