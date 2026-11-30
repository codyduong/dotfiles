"""Every invocation of mise: the whole mise CLI contract, as compile.py is the whole config contract.

The surface: `install --locked`, `ls --global --json`, `lock` (run in the universe dir), `bootstrap packages
status|apply|upgrade`, `exec`, `--version`, `self-update`. Call shapes, JSON fields and exit codes are the ones
design/spikes.md measured on mise 2026.11.14. Every call runs from a neutral cwd, so no project config shadows the
global one (S5), and names its config dir, so the dir ireru writes is the dir mise reads. Results are parsed into the
types below; no JSON dict leaves this module.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import threading
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
from typing import Any, Literal

from . import session
from .kinds import Kind, PluginKind
from .model import Found, PkgId

PkgStateName = Literal[
    "installed", "missing", "version_mismatch", "needs_repair", "absent", "unexpectedly_installed", "skipped", "error"
]


class MiseError(Exception):
    pass


@dataclass(frozen=True, slots=True)
class Ran:
    code: int
    out: str  # stdout when PARSED, else ""
    err: str  # stderr when PARSED or TEED, else ""


class Output(Enum):
    """Where a call's output goes. A pipe hides the terminal from mise, which then draws no progress, so only a call
    whose output ireru reads pipes it."""

    PARSED = "parsed"  # stdout captured for parsing; stderr echoed line by line as it arrives, and kept
    TEED = "teed"  # stdout to the terminal; stderr echoed and kept, because mise names a failed package only there (S8)
    LIVE = "live"  # the terminal itself: mise draws its own progress


# argv, cwd, env, output. The one seam to the process: tests replace it with a fake mise.
Runner = Callable[[Sequence[str], Path, Mapping[str, str], Output], Ran]


def run_process(argv: Sequence[str], cwd: Path, env: Mapping[str, str], output: Output) -> Ran:
    """A piped stderr is still echoed as it arrives: `lock` and the probes take minutes."""
    sys.stdout.flush()  # our own lines first: the child writes to the same stdout
    if output is Output.LIVE:
        return Ran(subprocess.run(argv, cwd=cwd, env=env).returncode, "", "")
    lines: list[str] = []
    out: list[str] = []
    pipe = subprocess.PIPE if output is Output.PARSED else None
    with subprocess.Popen(argv, cwd=cwd, env=env, stdout=pipe, stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace") as p:
        stdout, stderr = p.stdout, p.stderr
        assert stderr is not None  # stderr=PIPE
        reader = threading.Thread(target=lambda: out.append(stdout.read() if stdout is not None else ""))
        reader.start()  # a full stdout pipe would block the child while this thread reads stderr
        for line in stderr:
            session.echo(line)
            lines.append(line)
        reader.join()
    return Ran(p.returncode, "".join(out), "".join(lines))


@dataclass(frozen=True, slots=True)
class PkgState:
    found: Found  # manager and package as mise reports them; locks.installed_on keys them
    state: PkgStateName
    installed: bool
    version: str | None  # `installed_version` verbatim, the string a pin must equal (S7); None when it is empty


@dataclass(frozen=True, slots=True)
class ToolRow:
    key: str  # the config key as written: "ripgrep", "github:wezterm/wezterm"
    version: str
    installed: bool
    source: Path | None  # the config file that requested it


@dataclass(frozen=True, slots=True)
class LockChange:
    tool: str
    old: tuple[str, ...]
    new: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class Failed:
    found: Found
    code: str  # the installer's exit code as mise prints it: "0x8a150017"
    version_gone: bool  # the manager has no such version (S8); any other failure is the installer's own


@dataclass(frozen=True, slots=True)
class Applied:
    code: int
    failed: tuple[Failed, ...]  # packages mise named as failed; empty when it named none


Bump = tuple[str, ...] | Literal["all"] | None

# "mise ERROR winget install jqlang.jq failed with exit code: 0x8a150017" [S:winget.rs:188-189]
_FAILED = re.compile(r"\b([a-z][a-z0-9-]*) install (\S+) failed with exit code: (\S+)", re.MULTILINE)

# The exit code that means "No version found matching: <v>" (S8, measured for a fresh install and an upgrade). An
# unpinned install that fails for another reason prints the same mise line with another code.
_VERSION_GONE = {"winget": "0x8a150017"}


def _config_dir(home: Path, environ: Mapping[str, str]) -> Path:
    """Where mise reads global config: $MISE_CONFIG_DIR, else $XDG_CONFIG_HOME/mise, else ~/.config/mise
    [S:crates/mise-util/src/env.rs:88-144]."""
    if "MISE_CONFIG_DIR" in environ:
        return Path(environ["MISE_CONFIG_DIR"])
    return Path(environ.get("XDG_CONFIG_HOME") or home / ".config") / "mise"


def _exe_path(home: Path, environ: Mapping[str, str], *, termux: bool) -> Path:
    """The mise stage0 installed: ~/.local/bin, or Termux's `pkg` one. $IRERU_MISE names another, as $IRERU_HOME names
    another checkout."""
    if "IRERU_MISE" in environ:
        return Path(environ["IRERU_MISE"])
    if termux:
        return Path(environ["PREFIX"]) / "bin" / "mise"
    return home / ".local" / "bin" / ("mise.exe" if sys.platform == "win32" else "mise")


def _flag(dry_run: bool) -> list[str]:
    return ["--dry-run"] if dry_run else []


def _kind(manager: str) -> Kind | PluginKind:
    try:
        return Kind(manager)
    except ValueError:
        return PluginKind(manager)


class Mise:
    def __init__(self, exe: Path, config_dir: Path, cwd: Path, run: Runner = run_process) -> None:
        """`exe` is an absolute path, never looked up on PATH: an older mise may come first there. `cwd` is neutral:
        no mise config sits in it or above it."""
        self.exe, self.config_dir, self.cwd, self._run = exe, config_dir, cwd, run

    @classmethod
    def discover(cls, home: Path, environ: Mapping[str, str], *, termux: bool) -> Mise:
        """The mise stage0 installed, reading the global config dir, run from ~/.cache/ireru, where no project config
        is."""
        exe = _exe_path(home, environ, termux=termux)
        if not exe.is_file():
            raise MiseError(f"no mise at {exe}: stage0 installs the pinned one there (or set IRERU_MISE)")
        cwd = home / ".cache" / "ireru"
        cwd.mkdir(parents=True, exist_ok=True)
        return cls(exe, _config_dir(home, environ), cwd)

    def staged(self, config_dir: Path) -> Mise:
        """The same mise reading another config dir. Dry runs and probes stage their config there."""
        return Mise(self.exe, config_dir, self.cwd, self._run)

    def _call(self, args: Sequence[str], *, output: Output, cwd: Path | None = None, env: Mapping[str, str] = {}) -> Ran:
        full = {**os.environ, "MISE_CONFIG_DIR": str(self.config_dir), **env}
        return self._run([str(self.exe), *args], cwd or self.cwd, full, output)

    def _json(self, args: Sequence[str], *, cwd: Path | None = None, env: Mapping[str, str] = {}) -> Any:  # Any: parsed here
        ran = self._call(args, output=Output.PARSED, cwd=cwd, env=env)
        if ran.code != 0:
            raise MiseError(f"`mise {' '.join(args)}` exited {ran.code}")
        return json.loads(ran.out)

    def version(self) -> str:
        """`mise --version` prints '2026.11.14 windows-x64 (2026-11-24)'."""
        ran = self._call(["--version"], output=Output.PARSED)
        if ran.code != 0:
            raise MiseError(f"`mise --version` exited {ran.code}")
        return ran.out.split()[0]

    def self_update(self, version: str) -> int:
        """Refused where a package manager installed mise; the caller reports it."""
        return self._call(["self-update", version, "--yes"], output=Output.LIVE).code

    # ---- tools: the stable core ------------------------------------------------------------------

    def install_locked(self, *, dry_run: bool = False) -> int:
        """Exit 1 when any tool failed; the others are installed anyway (S3). Plain `mise install` would prune the
        deployed superset lock (S3), so it is never run."""
        args = ["install", "--locked", *_flag(dry_run)]
        return self._call(args, output=Output.LIVE, env={"MISE_LOCKED": "1"}).code

    def ls_global(self, *, missing: bool = False) -> tuple[ToolRow, ...]:
        """`{key: [{version, installed, source: {type, path}}]}`; `{}` when empty, exit 0 either way (S5)."""
        raw = self._json(["ls", "--global", "--json", *(["--missing"] if missing else [])])
        return tuple(
            ToolRow(key, str(row["version"]), bool(row["installed"]), Path(row["source"]["path"]) if row.get("source") else None)
            for key, rows in raw.items()
            for row in rows
        )

    def lock(self, universe_dir: Path, platforms: Sequence[str], *, bump: Bump = None, dry_run: bool = False) -> tuple[LockChange, ...]:
        """Project scope in the universe dir, trusted for this process only (S2). `[]` when no version changed."""
        args = ["lock", "--platform", ",".join(platforms), "--json", *(["--bump"] if bump is not None else []), *_flag(dry_run)]
        if isinstance(bump, tuple):
            args.extend(bump)
        raw = self._json(args, cwd=universe_dir, env={"MISE_TRUSTED_CONFIG_PATHS": str(universe_dir)})
        return tuple(LockChange(c["name"], tuple(c["old_versions"]), tuple(c["new_versions"])) for c in raw)

    def lock_check(self, universe_dir: Path) -> int:
        """The CI gate. It cannot catch a `github:`/`http:` tool locked for the wrong OS (S1); parse_catalog does."""
        return self._call(["lock", "--check"], output=Output.LIVE, cwd=universe_dir, env={"MISE_TRUSTED_CONFIG_PATHS": str(universe_dir)}).code

    # ---- host packages: the young surface, kept behind this one class ---------------------------

    def packages_status(self) -> tuple[PkgState, ...]:
        """`{manager: {available, packages: [{package, requested_version, desired_state, state, installed_version}]}}`."""
        raw = self._json(["bootstrap", "packages", "status", "--json"])
        states: list[PkgState] = []
        for manager, body in raw.items():
            for p in body["packages"]:
                have = str(p["installed_version"] or "")
                states.append(PkgState(Found(_kind(manager), PkgId(p["package"])), p["state"], bool(have), have or None))
        return tuple(states)

    def packages_apply(self, *, dry_run: bool = False) -> Applied:
        """winget stops its batch at the first failed package (S8), and only mise's error line names it."""
        ran = self._call(["bootstrap", "packages", "apply", "--yes", *_flag(dry_run)], output=Output.TEED)
        if ran.code == 0:
            return Applied(0, ())
        failed = (Failed(Found(_kind(m), PkgId(p)), c, c.lower() == _VERSION_GONE.get(m)) for m, p, c in _FAILED.findall(ran.err))
        return Applied(ran.code, tuple(failed))

    def packages_upgrade(self, keys: Sequence[str], *, dry_run: bool = False) -> int:
        """No keys: every configured package that is installed."""
        return self._call(["bootstrap", "packages", "upgrade", "--yes", *_flag(dry_run), *keys], output=Output.LIVE).code

    # ---- misc -----------------------------------------------------------------------------------

    def exec(self, argv: Sequence[str]) -> int:
        """Scripts see mise tools on PATH. Nothing installs here: `apply`'s tools phase does that, `--locked`."""
        return self._call(["exec", "--", *argv], output=Output.LIVE, env={"MISE_LOCKED": "1", "MISE_EXEC_AUTO_INSTALL": "0"}).code
