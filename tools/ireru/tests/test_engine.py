"""The effectful verbs (`apply`, `status`, `lock`, `upgrade`) end to end, against a fake mise process that behaves as
design/spikes.md measured mise 2026.11.14, and a fake PowerShell Gallery. Everything is written under a temporary
home and a temporary git checkout."""

from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tomllib
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import ClassVar

import pytest

from ireru.apply import Context, Exit, apply, load_context, lock, status, upgrade
from ireru.cli import main
from ireru.compile import FRAGMENT, NativeReq
from ireru.kinds import Kind
from ireru.locks import Pinned
from ireru.model import LockMode
from ireru.mise import Mise, Output, Ran, run_process
from ireru.native import NativeManager, Outcome
from ireru.select import offer

FIXTURES = Path(__file__).resolve().parent / "fixtures"


def _numbers(version: str) -> tuple[int, ...]:
    return tuple(int(p) for p in version.split("."))


class FakeMise:
    """The mise CLI as the spikes saw it: reads the fragment in the config dir it is pointed at; winget stops its batch
    at the first version it cannot find (S8); `install` needs `--locked` and a lock beside the fragment (S3); a config
    whose `min_version.hard` is above the running mise is refused, as mise 2026.11.14 does. Only a call whose output
ireru reads gets a pipe: the rest run on the terminal, where mise draws its progress."""

    def __init__(self) -> None:
        self.version = "2026.11.12"
        self.winget: dict[str, str] = {}  # installed package -> version
        self.offered: dict[str, list[str]] = {}  # package -> versions its source offers, newest last
        self.tools: set[str] = set()
        self.by_hand: dict[str, str] = {}  # config.toml [tools]
        self.broken: dict[str, str] = {}  # package -> the installer's exit code: every install of it fails
        self.scripts: dict[str, list[int]] = {}  # "meslo-font/test" -> exit codes in call order; the last repeats
        self.calls: list[str] = []
        self.error_lines = 1  # how many times mise's stderr names the package that failed

    def __call__(self, argv: Sequence[str], cwd: Path, env: Mapping[str, str], output: Output) -> Ran:
        args = list(argv[1:])
        config = Path(env["MISE_CONFIG_DIR"])
        fragment = tomllib.loads((config / FRAGMENT).read_text(encoding="utf-8")) if (config / FRAGMENT).exists() else {}
        packages: dict[str, str] = fragment.get("bootstrap", {}).get("packages", {})
        tools: dict[str, object] = fragment.get("tools", {})
        floor = str(fragment.get("min_version", {}).get("hard", "0"))
        if args[:1] not in (["--version"], ["self-update"]) and _numbers(floor) > _numbers(self.version):
            return Ran(1, "", f"mise ERROR mise version {floor} is required, but you are using {self.version}\n")
        match args:
            case ["exec", "--", "pwsh", "-NoProfile", "-NonInteractive", "-File", script]:
                assert env["MISE_EXEC_AUTO_INSTALL"] == "0" and env["MISE_LOCKED"] == "1" and output is Output.LIVE
                name = f"{Path(script).parent.name}/{Path(script).stem}"
                self.calls.append(f"exec {name}")
                codes = self.scripts.get(name, [0])
                return Ran(codes.pop(0) if len(codes) > 1 else codes[0], "", "")
            case ["--version"]:
                assert output is Output.PARSED
                return Ran(0, f"{self.version} windows-x64 (2026-11-24)\n", "")
            case ["bootstrap", "packages", "status", "--json"]:
                assert output is Output.PARSED
                rows = [self._row(pkg.partition(":")[2], want) for pkg, want in packages.items()]
                return Ran(0, json.dumps({"winget": {"available": True, "packages": rows}} if rows else {}), "")
        self.calls.append(" ".join(args))
        match args:
            case ["self-update", version, "--yes"]:
                assert output is Output.LIVE
                self.version = version
                return Ran(0, "", "")
            case ["bootstrap", "packages", "apply", "--yes", *dry]:
                assert output is Output.TEED  # mise names a failed package only on stderr (S8)
                for key, want in packages.items():
                    pkg = key.partition(":")[2]
                    have = self.winget.get(pkg)
                    if dry or (have is not None and want in ("latest", have)):
                        continue
                    if pkg in self.broken:
                        return Ran(1, "", f"mise ERROR winget install {pkg} failed with exit code: {self.broken[pkg]}\n" * self.error_lines)
                    version = self.offered[pkg][-1] if want == "latest" else want
                    if version not in self.offered.get(pkg, []):
                        return Ran(1, "", f"mise ERROR winget install {pkg} failed with exit code: 0x8a150017\n" * self.error_lines)
                    self.winget[pkg] = version
                return Ran(0, "", "")
            case ["bootstrap", "packages", "upgrade", "--yes", *rest]:
                assert output is Output.LIVE
                for key in [k for k in rest if k != "--dry-run"] or list(packages):
                    pkg = key.partition(":")[2]
                    if "--dry-run" not in rest and pkg in self.winget:
                        self.winget[pkg] = self.offered[pkg][-1]
                return Ran(0, "", "")
            case ["install", "--locked", *dry]:
                assert env["MISE_LOCKED"] == "1" and output is Output.LIVE
                if not (config / "mise.lock").exists():
                    return Ran(1, "", "mise ERROR No lockfile URL found (--locked mode)\n")
                if not dry:
                    self.tools |= set(tools)
                return Ran(0, "", "")
            case ["ls", "--global", "--json", *missing]:
                assert output is Output.PARSED
                listed = {key: (str(config / FRAGMENT), key in self.tools) for key in tools}
                listed |= {key: (str(config / "config.toml"), True) for key in self.by_hand}
                listing = {
                    key: [{"version": "1.0.0", "installed": installed, "source": {"type": "mise.toml", "path": path}}]
                    for key, (path, installed) in listed.items()
                    if not (missing and installed)
                }
                return Ran(0, json.dumps(listing), "")
            case ["lock", "--check"]:
                assert output is Output.LIVE
                return Ran(0, "", "")
            case ["lock", "--platform", _, "--json", *rest]:
                assert env["MISE_TRUSTED_CONFIG_PATHS"] == str(cwd) and output is Output.PARSED
                return self._lock(cwd, rest)
        raise AssertionError(f"unexpected mise call: {args}")

    def _row(self, pkg: str, want: str) -> dict[str, str]:
        have = self.winget.get(pkg)
        state = "missing" if have is None else "installed" if want in ("latest", have) else "version_mismatch"
        return {"package": pkg, "requested_version": want, "desired_state": "present", "state": state, "installed_version": have or ""}

    def _lock(self, universe: Path, rest: list[str]) -> Ran:
        """One line per tool; a bump moves the named tools (all, when none is named) to 2.0.0."""
        old = dict(line.split(" = ") for line in (universe / "mise.lock").read_text().splitlines()) if (universe / "mise.lock").exists() else {}
        named = [a for a in rest if not a.startswith("--")]
        configured = tomllib.loads((universe / "mise.toml").read_text(encoding="utf-8"))["tools"]
        new = old | {key: old.get(key, "1.0.0") for key in (named or configured)}
        if "--bump" in rest:
            new |= {key: "2.0.0" for key in (named or configured)}
        if "--dry-run" not in rest:
            (universe / "mise.lock").write_text("".join(f"{k} = {v}\n" for k, v in sorted(new.items())))
        changes = [
            {"name": k, "backend": k, "lockfile": "mise.lock", "old_versions": [old[k]] if k in old else [], "new_versions": [v]}
            for k, v in sorted(new.items())
            if old.get(k) != v
        ]
        return Ran(0, json.dumps(changes), "")


class FakeGallery:
    kind: ClassVar[Kind] = Kind.PSGALLERY

    def __init__(self) -> None:
        self.have: dict[str, str] = {}

    def available(self) -> bool:
        return True

    def installed(self) -> Mapping[str, str]:
        return dict(self.have)

    def apply(self, req: NativeReq) -> Outcome:
        self.have[req.id] = req.request.version if isinstance(req.request, Pinned) else "9.9.9"
        return Outcome(True, self.have[req.id], "installed")

    def upgrade(self, pkg: str) -> Outcome:
        self.have[pkg] = "9.9.9"
        return Outcome(True, "9.9.9", "upgraded")


@dataclass
class Machine:
    home: Path
    repo: Path
    mise: FakeMise
    gallery: FakeGallery

    def context(self) -> Context:
        return load_context()

    def runner(self) -> Mise:
        return Mise(Path("mise.exe"), self.home / ".config" / "mise", self.home / ".cache" / "ireru", run=self.mise)

    def managers(self) -> dict[Kind, NativeManager]:
        return {Kind.PSGALLERY: self.gallery}

    def git(self, *args: str) -> str:
        return subprocess.run(["git", "-C", str(self.repo), *args], capture_output=True, text=True, check=True).stdout


SELECTION = 'add = ["git", "gnupg", "powershell", "7zip", "docker-desktop", "jq", "posh-git", "mise-shims-path", "meslo-font"]\n'


@pytest.fixture
def machine(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Machine:
    """A Windows machine (`1ff435`) whose checkout is a git copy of the fixtures, with Git newer than the lock and
    Docker installed. GnuPG's accepted 2.5.24 is gone from winget. No real git config or hook variable is inherited."""
    for name in [n for n in os.environ if n.startswith("GIT_")]:
        monkeypatch.delenv(name)
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", os.devnull)
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    for name in ("MISE_CONFIG_DIR", "XDG_CONFIG_HOME"):
        monkeypatch.delenv(name, raising=False)
    repo, home = tmp_path / "repo", tmp_path / "home"
    shutil.copytree(FIXTURES / "env", repo / "env")
    (repo / "env" / "mise.lock").write_text("jq = 1.0.0\n", encoding="utf-8")
    m = Machine(home, repo, FakeMise(), FakeGallery())
    m.git("init", "-q")
    m.git("add", "-A")
    m.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "fixtures")
    state = home / ".config" / "ireru"
    state.mkdir(parents=True)
    (state / "machine.toml").write_text('code = "1ff435"\n', encoding="utf-8")
    (state / "selection.toml").write_text(SELECTION, encoding="utf-8")
    monkeypatch.setenv("IRERU_HOME", str(repo))
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    monkeypatch.setattr("ireru.apply.platform.system", lambda: "Windows")
    monkeypatch.setattr("ireru.session.refresh_env", lambda: m.mise.calls.append("refresh PATH"))
    catalog = [tomllib.loads(f.read_text(encoding="utf-8")) for f in (repo / "env" / "catalog").glob("*.toml")]
    offered = sorted({item for doc in catalog for item in doc if item != "description"})
    (state / "seen.toml").write_text(f"offered = {json.dumps(offered)}\n", encoding="utf-8")
    m.mise.winget = {"Git.Git": "2.55.0", "Docker.DockerDesktop": "4.40.0"}
    m.mise.offered = {
        "7zip.7zip": ["25.01"],
        "Docker.DockerDesktop": ["4.40.0"],
        "Git.Git": ["2.53.0", "2.55.0", "2.56.0"],
        "GnuPG.GnuPG": ["2.4.7", "2.5.26"],
        "Microsoft.PowerShell": ["7.6.1", "7.6.2"],
    }
    m.mise.scripts = {"meslo-font/test": [1, 0]}
    return m


def run_apply(m: Machine, capsys: pytest.CaptureFixture[str], *, dry_run: bool = False) -> tuple[Exit, str, str]:
    code = apply(m.context(), m.runner(), m.managers(), dry_run=dry_run, offer=offer)
    out, err = capsys.readouterr()
    return code, out, err


PLAN = """\
Plan for 1ff435 (windows), host-lock mode new-installs{suffix}
  mise tools     1
  host packages  5 (2 pinned)
  native         1
  dotfiles       0 roots
  scripts        2
"""

WITHHELD = (
    "warning: winget:GnuPG.GnuPG is held to 2.5.24, which its source no longer offers: nothing installed. "
    "Fix env/host.lock with `ireru upgrade` or `ireru lock --accept`\n"
)


APPLIED = (
    "host packages: mise bootstrap packages apply: checking 5 with winget, one at a time (this takes a while)\n"
    "host packages: the pinned version of winget:GnuPG.GnuPG did not install; asking again\n"
    "host packages: mise bootstrap packages apply: checking 4 with winget, one at a time (this takes a while)\n"
    "native: psgallery:posh-git 1.1.0: installed\n"
    "tools: mise install --locked\n"
    "script mise-shims-path: satisfied\n"
    "script meslo-font: done\n"
    "host.lock: recorded first sightings: winget:7zip.7zip 25.01\n"
    "Tracked files changed (review, then commit; ireru never commits):\n"
    "   M env/host.lock\n"
)


def test_apply_adopts_what_is_installed_retries_a_gone_pin_and_records_first_sightings(
    machine: Machine, capsys: pytest.CaptureFixture[str]
) -> None:
    code, out, err = run_apply(machine, capsys)
    assert out == PLAN.format(suffix=":") + APPLIED
    assert err == WITHHELD
    assert code is Exit.OK
    assert machine.mise.winget == {
        "7zip.7zip": "25.01",
        "Docker.DockerDesktop": "4.40.0",
        "Git.Git": "2.55.0",
        "Microsoft.PowerShell": "7.6.1",
    }
    assert machine.mise.calls == [
        "bootstrap packages apply --yes",
        "bootstrap packages apply --yes",
        "refresh PATH",
        "install --locked",
        "refresh PATH",
        "exec mise-shims-path/test",
        "refresh PATH",
        "exec meslo-font/test",
        "exec meslo-font/run",
        "refresh PATH",
        "exec meslo-font/test",
    ]
    lock = tomllib.loads((machine.repo / "env" / "host.lock").read_text(encoding="utf-8"))["accepted"]
    assert lock["winget:7zip.7zip"] == "25.01" and lock["winget:Git.Git"] == "2.53.0"
    config = machine.home / ".config" / "mise"
    assert sorted(p.relative_to(config).as_posix() for p in config.rglob("*") if p.is_file()) == [
        "conf.d/50-ireru-generated.toml",
        "mise.lock",
    ]
    assert (config / "mise.lock").read_bytes() == (machine.repo / "env" / "mise.lock").read_bytes()


@pytest.mark.parametrize("listed", ["<", "> 24.0", "Unknown", "v25.01"])
def test_a_package_winget_lists_with_no_version_is_adopted_and_never_recorded(
    machine: Machine, capsys: pytest.CaptureFixture[str], listed: str
) -> None:
    machine.mise.winget["7zip.7zip"] = listed
    machine.mise.winget["Docker.DockerDesktop"] = listed  # lock = "ignore": no version is ever recorded, so no note
    code, out, err = run_apply(machine, capsys)
    assert out == PLAN.format(suffix=":") + (
        "host packages: winget:7zip.7zip is installed, but its manager reports no version: adopted; env/host.lock records none\n"
        "host packages: mise bootstrap packages apply: checking 5 with winget, one at a time (this takes a while)\n"
        "host packages: the pinned version of winget:GnuPG.GnuPG did not install; asking again\n"
        "host packages: mise bootstrap packages apply: checking 4 with winget, one at a time (this takes a while)\n"
        "native: psgallery:posh-git 1.1.0: installed\n"
        "tools: mise install --locked\n"
        "script mise-shims-path: satisfied\n"
        "script meslo-font: done\n"
    )
    assert (code, err) == (Exit.OK, WITHHELD)
    assert machine.mise.winget["7zip.7zip"] == listed
    assert machine.git("status", "--porcelain") == ""
    assert status(machine.context(), machine.runner(), machine.managers()) is Exit.ACTIONABLE
    assert capsys.readouterr().out == (
        "Status of 1ff435 (windows), host-lock mode new-installs:\n"
        "  missing    winget:GnuPG.GnuPG (2.5.24)\n"
    )


def test_after_apply_status_agrees_and_a_rerun_changes_nothing(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    run_apply(machine, capsys)
    fragment = (machine.home / ".config" / "mise" / FRAGMENT).read_bytes()
    assert status(machine.context(), machine.runner(), machine.managers()) is Exit.ACTIONABLE
    assert capsys.readouterr().out == (
        "Status of 1ff435 (windows), host-lock mode new-installs:\n"
        "  missing    winget:GnuPG.GnuPG (2.5.24)\n"
    )
    before = dict(machine.mise.winget)
    machine.mise.calls.clear()
    code, out, err = run_apply(machine, capsys)
    assert (code, err) == (Exit.OK, WITHHELD)
    assert out == PLAN.replace("2 pinned", "1 pinned").format(suffix=":") + (
        "host packages: mise bootstrap packages apply: checking 5 with winget, one at a time (this takes a while)\n"
        "host packages: the pinned version of winget:GnuPG.GnuPG did not install; asking again\n"
        "host packages: mise bootstrap packages apply: checking 4 with winget, one at a time (this takes a while)\n"
        "tools: mise install --locked\n"
        "script mise-shims-path: satisfied\n"
        "script meslo-font: satisfied\n"
        "Tracked files changed (review, then commit; ireru never commits):\n"
        "   M env/host.lock\n"
    )
    assert machine.mise.winget == before
    assert (machine.home / ".config" / "mise" / FRAGMENT).read_bytes() == fragment


def test_under_unoffered_latest_a_gone_pin_installs_latest_and_exits_degraded(
    machine: Machine, capsys: pytest.CaptureFixture[str]
) -> None:
    cfg = machine.repo / "env" / "ireru.toml"
    cfg.write_text(cfg.read_text(encoding="utf-8").replace('unoffered = "skip"', 'unoffered = "latest"'), encoding="utf-8")
    code, out, err = run_apply(machine, capsys)
    assert code is Exit.DEGRADED
    assert err == ""
    assert "host packages: winget:GnuPG.GnuPG degraded: its accepted version is gone from the source; latest instead\n" in out
    assert machine.mise.winget["GnuPG.GnuPG"] == "2.5.26"


def test_a_gone_pin_that_mise_names_twice_is_asked_for_again_once(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    machine.mise.error_lines = 2
    code, out, err = run_apply(machine, capsys)
    assert (code, err) == (Exit.OK, WITHHELD)
    assert out == PLAN.format(suffix=":") + APPLIED
    assert "GnuPG.GnuPG" not in machine.mise.winget
    assert machine.mise.winget["Microsoft.PowerShell"] == "7.6.1"


def test_a_pin_that_fails_for_another_reason_is_an_error_not_a_gone_version(
    machine: Machine, capsys: pytest.CaptureFixture[str]
) -> None:
    machine.mise.broken = {"Microsoft.PowerShell": "0x80070643"}  # the installer failed: offered, but not installed
    code, out, err = run_apply(machine, capsys)
    assert code is Exit.ERROR
    assert err == WITHHELD + "error: host packages: winget:Microsoft.PowerShell did not install: winget exit code 0x80070643\n"
    assert out.startswith(
        PLAN.format(suffix=":")
        + "host packages: mise bootstrap packages apply: checking 5 with winget, one at a time (this takes a while)\n"
        "host packages: the pinned version of winget:GnuPG.GnuPG did not install; asking again\n"
        "host packages: mise bootstrap packages apply: checking 4 with winget, one at a time (this takes a while)\n"
        "native: psgallery:posh-git 1.1.0: installed\n"
    )
    assert "Microsoft.PowerShell" not in machine.mise.winget


def test_exact_mode_moves_an_older_install_up_to_the_lock_and_leaves_a_newer_one(
    machine: Machine, capsys: pytest.CaptureFixture[str]
) -> None:
    machine.mise.winget["Git.Git"] = "2.40.0"  # the lock says 2.53.0
    machine.mise.winget["Microsoft.PowerShell"] = "7.6.2"  # the lock says 7.6.1; winget cannot downgrade
    ctx = load_context(mode_override=LockMode.EXACT)
    assert apply(ctx, machine.runner(), machine.managers()) is Exit.OK
    assert (machine.mise.winget["Git.Git"], machine.mise.winget["Microsoft.PowerShell"]) == ("2.53.0", "7.6.2")


def test_apply_reports_a_dotfile_it_could_not_place(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    for root in ("shared/home", "windows/.files/%USERPROFILE%", "windows/.files/%LOCALAPPDATA%", "windows/.files/%APPDATA%"):
        (machine.repo / root).mkdir(parents=True)
    (machine.repo / "shared" / "home" / ".gitconfig").write_text("[user]\n", encoding="utf-8")
    (machine.home / ".gitconfig").mkdir()  # a directory where the file goes
    (machine.home / ".config" / "ireru" / "selection.toml").write_text(SELECTION.replace('"git", ', '"git", "dotfiles", '), encoding="utf-8")
    code, out, _ = run_apply(machine, capsys)
    assert code is Exit.OK
    assert "\ndotfiles: 0 copied, 0 linked, 0 unchanged\n  blocked  ~/.gitconfig  (kept; not a file this deploy may replace)\n" in out


def test_dry_run_writes_nothing_and_says_what_would_happen(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    code, out, err = run_apply(machine, capsys, dry_run=True)
    assert out == PLAN.format(suffix=", dry run:") + (
        "host packages: mise bootstrap packages apply --dry-run: checking 5 with winget, one at a time (this takes a while)\n"
        "native: would install psgallery:posh-git (1.1.0)\n"
        "tools: mise install --locked --dry-run\n"
        "script mise-shims-path: satisfied\n"
        "script meslo-font: would run\n"
    )
    assert (code, err) == (Exit.OK, "")
    assert machine.mise.winget == {"Git.Git": "2.55.0", "Docker.DockerDesktop": "4.40.0"}
    assert machine.gallery.have == {}
    assert not (machine.home / ".config" / "mise").exists()
    assert machine.git("status", "--porcelain") == ""


def at_a_terminal(monkeypatch: pytest.MonkeyPatch, *lines: str) -> None:
    """A person at a terminal: `input()` reads these lines from stdin."""
    monkeypatch.setattr("ireru.session.interactive", lambda: True)
    monkeypatch.setattr("sys.stdin", io.StringIO("".join(f"{line}\n" for line in lines)))


def test_on_a_terminal_apply_asks_first_and_a_no_changes_nothing(
    machine: Machine, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    at_a_terminal(monkeypatch, "n")
    code, out, err = run_apply(machine, capsys)
    assert out == PLAN.format(suffix=":") + "Apply? [y/N] nothing applied\n"
    assert (code, err) == (Exit.OK, "")
    assert machine.mise.calls == []
    assert machine.mise.winget == {"Git.Git": "2.55.0", "Docker.DockerDesktop": "4.40.0"}
    assert not (machine.home / ".config" / "mise").exists()
    assert machine.git("status", "--porcelain") == ""


def test_ending_input_at_the_apply_prompt_is_a_no(
    machine: Machine, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    at_a_terminal(monkeypatch)
    code, out, err = run_apply(machine, capsys)
    assert out == PLAN.format(suffix=":") + "Apply? [y/N] \nnothing applied\n"
    assert (code, err) == (Exit.OK, "")
    assert machine.mise.calls == []


def test_on_a_terminal_apply_ends_with_offer(
    machine: Machine, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    seen = machine.home / ".config" / "ireru" / "seen.toml"
    seen.write_text(seen.read_text(encoding="utf-8").replace('"lazygit", ', ""), encoding="utf-8")
    at_a_terminal(monkeypatch, "y", "n")
    code, out, err = run_apply(machine, capsys)
    assert out == PLAN.format(suffix=":") + "Apply? [y/N] " + APPLIED + "lazygit (cli)\n  (a)dd / (n)ot now / (s)kip forever [n]: "
    assert (code, err) == (Exit.OK, WITHHELD)
    assert '"lazygit"' in seen.read_text(encoding="utf-8")


def test_off_a_terminal_apply_neither_asks_nor_offers(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    seen = machine.home / ".config" / "ireru" / "seen.toml"
    seen.write_text(seen.read_text(encoding="utf-8").replace('"lazygit", ', ""), encoding="utf-8")
    code, out, _ = run_apply(machine, capsys)
    assert (code, out) == (Exit.OK, PLAN.format(suffix=":") + APPLIED)
    assert '"lazygit"' not in seen.read_text(encoding="utf-8")


def test_a_mise_off_the_pin_self_updates_before_any_other_change(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    machine.mise.version = "2026.11.10"
    _, out, _ = run_apply(machine, capsys)
    assert out.startswith(PLAN.format(suffix=":") + "mise: self-update 2026.11.10 -> 2026.11.12\nhost packages: mise bootstrap packages apply: checking 5 with winget, one at a time (this takes a while)\n")
    assert machine.mise.calls[0] == "self-update 2026.11.12 --yes"


def test_a_mise_off_the_pin_is_left_alone_when_the_answer_is_no(
    machine: Machine, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    machine.mise.version = "2026.11.10"
    at_a_terminal(monkeypatch, "n")
    code, out, _ = run_apply(machine, capsys)
    assert (code, out) == (Exit.OK, PLAN.format(suffix=":") + "mise: self-update 2026.11.10 -> 2026.11.12\nApply? [y/N] nothing applied\n")
    assert (machine.mise.calls, machine.mise.version) == ([], "2026.11.10")


def test_a_mise_off_the_pin_is_left_alone_without_a_tracked_lock(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    machine.mise.version = "2026.11.10"
    (machine.repo / "env" / "mise.lock").unlink()
    assert run_apply(machine, capsys)[0] is Exit.ERROR
    assert (machine.mise.calls, machine.mise.version) == ([], "2026.11.10")


def test_apply_refuses_tools_without_a_tracked_lock(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    (machine.repo / "env" / "mise.lock").unlink()
    code, out, err = run_apply(machine, capsys)
    assert (code, err) == (Exit.ERROR, "error: env/mise.lock is missing: run `ireru lock` first\n")
    assert machine.mise.calls == []


def test_status_on_a_fresh_machine_lists_what_apply_would_do(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    machine.mise.by_hand = {"fzf": "0.60.0"}
    machine.mise.winget["7zip.7zip"] = "24.09"
    assert status(machine.context(), machine.runner(), machine.managers()) is Exit.ACTIONABLE
    config = machine.home / ".config" / "mise"
    assert capsys.readouterr().out == (
        "Status of 1ff435 (windows), host-lock mode new-installs:\n"
        f"  stale      {config / FRAGMENT} (`ireru apply` rewrites it)\n"
        f"  stale      {config / 'mise.lock'} (`ireru apply` rewrites it)\n"
        "  missing    psgallery:posh-git (1.1.0)\n"
        "  missing    winget:GnuPG.GnuPG (2.5.24)\n"
        "  missing    winget:Microsoft.PowerShell (7.6.1)\n"
        "  unrecorded winget:7zip.7zip 24.09 (`ireru apply` records them)\n"
        "  script     meslo-font: its test fails\n"
        "  hand       tool fzf: requested outside this selection\n"
    )


def test_lock_refreshes_the_tracked_lock_from_the_universe(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    assert lock(machine.context(), machine.runner(), machine.managers()) is Exit.OK
    out = capsys.readouterr().out
    assert out.startswith("env/mise.lock: 30 version changes\n  aqua:LGUG2Z/komorebi: - -> 1.0.0\n")
    assert out.endswith("Tracked files changed (review, then commit; ireru never commits):\n   M env/mise.lock\n")
    assert "jq = 1.0.0\n" in (machine.repo / "env" / "mise.lock").read_text(encoding="utf-8")
    assert lock(machine.context(), machine.runner(), machine.managers(), check=True) is Exit.OK


def test_lock_accept_records_what_is_installed(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    assert lock(machine.context(), machine.runner(), machine.managers(), accept=["winget:Git.Git"]) is Exit.OK
    assert capsys.readouterr().out == (
        "host.lock: winget:Git.Git = 2.55.0\n"
        "Tracked files changed (review, then commit; ireru never commits):\n"
        "   M env/host.lock\n"
    )
    assert lock(machine.context(), machine.runner(), machine.managers(), accept=["winget:Nope"]) is Exit.ERROR
    assert capsys.readouterr().err == "error: not a host package of this machine: winget:Nope\n"


def test_upgrade_without_targets_changes_nothing(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    assert upgrade(machine.context(), machine.runner(), machine.managers(), []) is Exit.OK
    out = capsys.readouterr().out
    assert out.startswith("tools: 31 candidates\n")
    assert out.endswith("host packages: mise bootstrap packages upgrade --dry-run\nnative: 1 packages, no preview\n")
    assert machine.mise.calls[-1] == "bootstrap packages upgrade --yes --dry-run"
    assert machine.git("status", "--porcelain") == ""


def test_upgrade_bumps_tools_and_records_upgraded_host_versions(machine: Machine, capsys: pytest.CaptureFixture[str]) -> None:
    assert upgrade(machine.context(), machine.runner(), machine.managers(), ["git", "jq", "docker-desktop"]) is Exit.OK
    assert capsys.readouterr().out == (
        "env/mise.lock: 1 version changes (`ireru apply` installs them)\n"
        "  jq: 1.0.0 -> 2.0.0\n"
        'upgrade: winget:Docker.DockerDesktop skipped: lock = "ignore" (it updates itself)\n'
        "host packages: mise bootstrap packages upgrade winget:Git.Git\n"
        "host.lock: winget:Git.Git = 2.56.0\n"
        "Tracked files changed (review, then commit; ireru never commits):\n"
        "   M env/host.lock\n"
        "   M env/mise.lock\n"
    )
    assert machine.mise.winget["Git.Git"] == "2.56.0"


def test_upgrade_names_a_release_bound_package_to_mise_without_its_release(
    machine: Machine, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("ireru.apply.platform.system", lambda: "Linux")
    monkeypatch.setattr("ireru.apply.platform.freedesktop_os_release", lambda: {"ID": "ubuntu", "ID_LIKE": "debian", "VERSION_ID": "24.04"})
    assert upgrade(machine.context(), machine.runner(), machine.managers(), ["git"]) is Exit.OK
    assert "host packages: mise bootstrap packages upgrade apt:git\n" in capsys.readouterr().out
    assert machine.mise.calls == ["bootstrap packages upgrade --yes apt:git"]


def test_run_process_echoes_stderr_and_keeps_it(capfd: pytest.CaptureFixture[str]) -> None:
    script = "import sys; sys.stdout.buffer.write(b'out\\n'); print('mise ERROR winget install X failed with', file=sys.stderr); sys.exit(1)"
    ran = run_process([sys.executable, "-c", script], Path.cwd(), dict(os.environ), Output.TEED)
    assert (ran.code, ran.out, ran.err) == (1, "", "mise ERROR winget install X failed with\n")
    assert capfd.readouterr() == ("out\n", "mise ERROR winget install X failed with\n")


def test_run_process_captures_a_large_stdout_while_echoing_stderr(capfd: pytest.CaptureFixture[str]) -> None:
    script = "import sys; sys.stdout.write('x' * 200000); print('progress', file=sys.stderr)"
    ran = run_process([sys.executable, "-c", script], Path.cwd(), dict(os.environ), Output.PARSED)
    assert (ran.code, len(ran.out), ran.err) == (0, 200000, "progress\n")
    assert capfd.readouterr() == ("", "progress\n")


def test_run_process_live_hands_the_child_ireru_s_own_streams(capfd: pytest.CaptureFixture[str]) -> None:
    script = "import sys; sys.stdout.buffer.write(b'out\\n'); sys.stderr.buffer.write(b'progress\\n'); sys.exit(3)"
    ran = run_process([sys.executable, "-c", script], Path.cwd(), dict(os.environ), Output.LIVE)
    assert ran == Ran(3, "", "")
    assert capfd.readouterr() == ("out\n", "progress\n")


def test_the_cli_names_the_missing_mise(machine: Machine, capsys: pytest.CaptureFixture[str], monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("IRERU_MISE", raising=False)
    exe = machine.home / ".local" / "bin" / ("mise.exe" if sys.platform == "win32" else "mise")
    assert main(["status"]) == Exit.ERROR
    assert capsys.readouterr().err == f"error: no mise at {exe}: stage0 installs the pinned one there (or set IRERU_MISE)\n"
