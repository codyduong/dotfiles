"""The user's files and this machine's state, in and out. TOML enters here and leaves as frozen types.

Writers, one per file: `write_selection` (init, use, skip), `write_seen` (init, offer, skip), `write_host_lock`
(apply, upgrade, lock --accept), `write_machine_code` (init). The rest of env/ is edited by hand; env/mise.lock is mise's. Every writer replaces
its file atomically, in the checkout or the state dir, never in a deployed copy.
"""

from __future__ import annotations

import os
import re
import stat
import subprocess
import sys
import tempfile
import tomllib
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Final

from .identity import MachineCode, parse_code
from .kinds import Kind, Pin, PluginKind
from .locks import HostLock, LockKey, prune_orphans
from .model import (
    Catalog,
    CatalogError,
    GroupId,
    ItemId,
    LockMode,
    PluginDecl,
    Seen,
    Selection,
    SelectionKey,
    Unoffered,
)
from .parse import parse_catalog, parse_selection, ref_text
from .tomlw import Doc, TomlValue, dumps


@dataclass(frozen=True, slots=True)
class RegistryDecl:
    name: str
    git: str
    rev: str  # 40-hex commit, never a branch
    allow: frozenset[str]  # subset of {"scripts", "plugins"}; data is always allowed


@dataclass(frozen=True, slots=True)
class IreruConfig:
    mise: str  # exact mise version: stage0 installs it; min_version in generated config refuses older
    uv: str
    lock_mode: LockMode
    unoffered: Unoffered  # the default for a host package that does not say
    lock_platforms: tuple[str, ...]  # mise lock platforms of the universe lock
    plugins: Mapping[str, PluginDecl]
    registries: Mapping[str, RegistryDecl]


def repo_root(environ: Mapping[str, str], home: Path) -> Path:
    """The dotfiles checkout: $IRERU_HOME, else the path in ~/.config/ireru/home (written by stage0), else ~/dotfiles."""
    if "IRERU_HOME" in environ:
        return Path(environ["IRERU_HOME"])
    pointer = state_dir(home) / "home"
    if pointer.is_file():
        return Path(pointer.read_text(encoding="utf-8").strip())
    return home / "dotfiles"


def state_dir(home: Path) -> Path:
    """Machine-local state (selection.toml, seen.toml, deployed.json): ~/.config/ireru on every OS."""
    return home / ".config" / "ireru"


def parse_ireru_config(raw: Mapping[str, Any]) -> IreruConfig:
    """env/ireru.toml, with every problem collected."""
    problems: list[str] = []

    def table(name: str) -> Mapping[str, Any]:
        value = raw.get(name, {})
        if isinstance(value, dict):
            return value
        problems.append(f"ireru.toml: `{name}` must be a table")
        return {}

    bootstrap = table("bootstrap")

    def text(key: str) -> str:
        value = bootstrap.get(key)
        if isinstance(value, str):
            return value
        problems.append(f"ireru.toml: [bootstrap] {key} must be a string")
        return ""

    mise, uv = text("mise"), text("uv")
    platforms = table("lock").get("platforms")
    if not (isinstance(platforms, list) and platforms and all(isinstance(p, str) for p in platforms)):
        problems.append("ireru.toml: [lock] platforms must be a non-empty list of mise platforms")
        platforms = []
    host_lock = table("host_lock")
    lock_mode = LockMode.NEW_INSTALLS
    try:
        lock_mode = LockMode(host_lock.get("mode", LockMode.NEW_INSTALLS))
    except ValueError:
        problems.append(f"ireru.toml: [host_lock] mode is one of {[m.value for m in LockMode]}")
    unoffered = Unoffered.SKIP
    try:
        unoffered = Unoffered(host_lock.get("unoffered", Unoffered.SKIP))
    except ValueError:
        problems.append(f"ireru.toml: [host_lock] unoffered is one of {[u.value for u in Unoffered]}")
    built_in = {k.value for k in Kind}
    plugins: dict[str, PluginDecl] = {}
    for name, body in table("kinds").items():
        if name in built_in:
            problems.append(f"ireru.toml: [kinds.{name}] shadows the built-in kind `{name}`")
            continue
        pin_classes = {p.value: p for p in Pin if p is not Pin.NONE}
        pin = pin_classes.get(body.get("pin", Pin.ROLLING.value), Pin.ROLLING)
        if body.get("pin", Pin.ROLLING.value) not in pin_classes:
            problems.append(f"ireru.toml: [kinds.{name}] pin is one of {sorted(pin_classes)}")
        ref = body.get("plugin")
        if not isinstance(ref, str):
            problems.append(f'ireru.toml: [kinds.{name}] needs `plugin = "<git url>#<sha>"`')
            continue
        plugins[name] = PluginDecl(PluginKind(name), ref, pin)
    registries: dict[str, RegistryDecl] = {}
    for name, body in table("registries").items():
        git, rev, allow = body.get("git"), body.get("rev"), body.get("allow", [])
        if not (isinstance(allow, list) and set(allow) <= {"scripts", "plugins"}):
            problems.append(f"ireru.toml: [registries.{name}] allow is a list of scripts, plugins")
        elif not (isinstance(git, str) and isinstance(rev, str)):
            problems.append(f"ireru.toml: [registries.{name}] needs `git` and `rev` strings")
        else:
            registries[name] = RegistryDecl(name, git, rev, frozenset(allow))
    if problems:
        raise CatalogError(problems)
    return IreruConfig(mise, uv, lock_mode, unoffered, tuple(platforms), plugins, registries)


def load_ireru_config(env_dir: Path) -> IreruConfig:
    return parse_ireru_config(tomllib.loads((env_dir / "ireru.toml").read_text(encoding="utf-8")))


def load_catalog(env_dir: Path, cfg: IreruConfig) -> Catalog:
    """env/catalog/*.toml (group = file stem, files in name order) + env/presets.toml."""
    files: dict[GroupId, Mapping[str, object]] = {}
    for f in sorted((env_dir / "catalog").glob("*.toml")):
        files[GroupId(f.stem)] = tomllib.loads(f.read_text(encoding="utf-8"))
    presets = tomllib.loads((env_dir / "presets.toml").read_text(encoding="utf-8"))
    return parse_catalog(files, presets, cfg.plugins)


def machine_path(env_dir: Path, code: MachineCode) -> Path:
    """The tracked selection file of one machine."""
    return env_dir / "machines" / f"{code}.toml"


def selection_path(env_dir: Path, state: Path, code: MachineCode | None) -> Path:
    """A tracked env/machines/<code>.toml, if present, IS the selection; otherwise the machine-local file. No code
    before `init`."""
    if code is not None and (tracked := machine_path(env_dir, code)).is_file():
        return tracked
    return state / "selection.toml"


def load_machine_code(path: Path) -> MachineCode | None:
    """~/.config/ireru/machine.toml: this machine's code, never tracked. None before `init`."""
    if not path.exists():
        return None
    code = tomllib.loads(path.read_text(encoding="utf-8")).get("code")
    if not isinstance(code, str):
        raise ValueError("needs a `code` string")
    return parse_code(code)


def write_machine_code(path: Path, code: MachineCode) -> None:
    header = "Machine identity, written by `ireru init`. Machine-local, never tracked."
    write_atomic(path, dumps({(): {"code": code}}, header=header))


# machine-id(5): /etc/machine-id, else the D-Bus copy older systems keep. "uninitialized" means early boot.
_LINUX_MACHINE_IDS: Final = (Path("/etc/machine-id"), Path("/var/lib/dbus/machine-id"))


def os_machine_id(*, termux: bool) -> str | None:
    """The OS's own machine ID, or None where it has none or cannot give one (Termux, a missing registry value, no
    ioreg). Confidential (machine-id(5)): callers hash it and never print, log or store it."""
    if termux:
        return None
    if sys.platform == "win32":
        import winreg

        # The 64-bit view: a 32-bit Python reads WOW6432Node by default, which has no MachineGuid.
        access = winreg.KEY_READ | winreg.KEY_WOW64_64KEY
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Cryptography", 0, access) as key:
                value, _ = winreg.QueryValueEx(key, "MachineGuid")
        except OSError:
            return None
        return str(value)
    elif sys.platform == "darwin":
        try:
            out = subprocess.run(["ioreg", "-rd1", "-c", "IOPlatformExpertDevice"], capture_output=True, text=True, check=True)
        except (OSError, subprocess.CalledProcessError):
            return None
        match = re.search(r'"IOPlatformUUID" = "([^"]+)"', out.stdout)
        return match.group(1) if match else None
    else:
        for path in _LINUX_MACHINE_IDS:
            try:
                text = path.read_text(encoding="ascii").strip()
            except (OSError, UnicodeDecodeError):  # missing, unreadable or not ASCII: try the next, then give None
                text = ""
            if text and text != "uninitialized":
                return text
        return None


def load_selection(path: Path, machine: MachineCode | None, cat: Catalog) -> tuple[Selection, tuple[str, ...]]:
    """The selection and its warnings. No file yet (before `init`): nothing is selected."""
    if not path.exists():
        return Selection(machine, (), (), (), None), ()
    return parse_selection(tomllib.loads(path.read_text(encoding="utf-8")), machine, cat)


def load_seen(path: Path) -> Seen:
    if not path.exists():
        return Seen(frozenset())
    raw = tomllib.loads(path.read_text(encoding="utf-8"))
    return Seen(frozenset(ItemId(i) for i in raw.get("offered", [])))


def load_host_lock(path: Path) -> HostLock:
    """A missing file is an empty lock: a new checkout has accepted nothing yet."""
    if not path.exists():
        return HostLock({})
    raw = tomllib.loads(path.read_text(encoding="utf-8"))
    if raw.get("version") != 1:
        raise ValueError(f"{path}: host.lock version {raw.get('version')!r} is not 1")
    accepted = raw.get("accepted", {})
    if not all(isinstance(v, str) for v in accepted.values()):
        raise ValueError(f"{path}: every [accepted] value must be a version string")
    return HostLock({LockKey(k): v for k, v in accepted.items()})


_HOST_LOCK_HEADER = (
    "env/host.lock: written ONLY by `ireru` (first sighting in apply; upgrade; lock --accept). Do not edit.\n"
    "One line per accepted package. Release-bound managers carry the distro release in the key."
)


def write_host_lock(path: Path, lock: HostLock, catalog: Catalog) -> None:
    """Sorted, one line per key, so a merge conflict is a one-line conflict. Every write prunes orphans, so an item's
    lock lines leave in the same commit as the item."""
    kept = prune_orphans(lock, catalog)
    doc: Doc = {(): {"version": 1}, ("accepted",): {k: v for k, v in kept.accepted.items()}}
    write_atomic(path, dumps(doc, header=_HOST_LOCK_HEADER))


def write_atomic(path: Path, text: str | bytes) -> None:
    """Temp file in the same directory, then os.replace: a crash leaves the old file or the new one, never half.
    Text is written as UTF-8 with its own line ends; bytes as they are. The file keeps its mode; a new one gets 0644."""
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode("utf-8") if isinstance(text, str) else text)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def write_selection(path: Path, sel: Selection) -> None:
    """Sorted lists, so a tracked machine file diffs cleanly. Order never mattered: skip beats add beats preset.
    Stale names go back where they were written."""

    def entries(key: SelectionKey, live: Iterable[str]) -> list[str]:
        return sorted([*live, *(text for k, text in sel.stale if k == key)])

    root: dict[str, TomlValue] = {
        "presets": entries("presets", sel.presets),
        "add": entries("add", map(ref_text, sel.add)),
        "skip": entries("skip", map(ref_text, sel.skip)),
    }
    if sel.label is not None:
        root["label"] = sel.label
    if sel.lock_mode is not None:
        root["lock_mode"] = sel.lock_mode.value
    header = "Machine selection, rewritten whole by `ireru init`, `ireru use` and `ireru skip`: comments are not kept."
    write_atomic(path, dumps({(): root}, header=header))


def write_seen(path: Path, seen: Seen) -> None:
    header = "Offer history, written by `ireru init`, `ireru offer` and `ireru skip`. Machine-local, never tracked."
    write_atomic(path, dumps({(): {"offered": sorted(seen.offered)}}, header=header))


def tracked_changes(repo: Path) -> tuple[str, ...]:
    """`git status --porcelain env/`: the tracked files a verb changed, for the user to review and commit."""
    out = subprocess.run(["git", "-C", str(repo), "status", "--porcelain", "--", "env/"], capture_output=True, text=True, check=True)
    return tuple(out.stdout.splitlines())
