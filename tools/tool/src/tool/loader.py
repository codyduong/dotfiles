"""The user's files and this machine's state, in and out. TOML enters here and leaves as frozen types.

Writers, one per file: `write_selection` (init, use, skip), `write_seen` (init, offer, skip), `write_host_lock`
(apply, upgrade, lock --accept), `write_machine_state` (init). The rest of env/ is edited by hand; env/mise.lock is mise's. Every writer replaces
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
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .identity import Identity, MachineName, parse_identity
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
    Unoffered,
    parse_catalog,
    parse_selection,
    ref_text,
)
from .tomlw import Doc, TomlValue, dumps


@dataclass(frozen=True, slots=True)
class RegistryDecl:
    name: str
    git: str
    rev: str  # 40-hex commit, never a branch
    allow: frozenset[str]  # subset of {"scripts", "plugins"}; data is always allowed


@dataclass(frozen=True, slots=True)
class ToolConfig:
    mise: str  # exact mise version: stage0 installs it; min_version in generated config refuses older
    uv: str
    lock_mode: LockMode
    unoffered: Unoffered  # the default for a host package that does not say
    lock_platforms: tuple[str, ...]  # mise lock platforms of the universe lock
    plugins: Mapping[str, PluginDecl]
    registries: Mapping[str, RegistryDecl]


def repo_root(environ: Mapping[str, str], home: Path) -> Path:
    """The dotfiles checkout: $TOOL_HOME, else the path in ~/.config/tool/home (written by stage0), else ~/dotfiles."""
    if "TOOL_HOME" in environ:
        return Path(environ["TOOL_HOME"])
    pointer = state_dir(home) / "home"
    if pointer.is_file():
        return Path(pointer.read_text(encoding="utf-8").strip())
    return home / "dotfiles"


def state_dir(home: Path) -> Path:
    """Machine-local state (selection.toml, seen.toml, deployed.json): ~/.config/tool on every OS."""
    return home / ".config" / "tool"


def parse_tool_config(raw: Mapping[str, Any]) -> ToolConfig:
    """env/tool.toml, with every problem collected."""
    problems: list[str] = []

    def table(name: str) -> Mapping[str, Any]:
        value = raw.get(name, {})
        if isinstance(value, dict):
            return value
        problems.append(f"tool.toml: `{name}` must be a table")
        return {}

    def text(section: str, key: str) -> str:
        value = table(section).get(key)
        if isinstance(value, str):
            return value
        problems.append(f"tool.toml: [{section}] {key} must be a string")
        return ""

    mise, uv = text("bootstrap", "mise"), text("bootstrap", "uv")
    platforms = table("lock").get("platforms")
    if not (isinstance(platforms, list) and platforms and all(isinstance(p, str) for p in platforms)):
        problems.append("tool.toml: [lock] platforms must be a non-empty list of mise platforms")
        platforms = []
    lock_mode = LockMode.NEW_INSTALLS
    try:
        lock_mode = LockMode(table("host_lock").get("mode", LockMode.NEW_INSTALLS))
    except ValueError:
        problems.append(f"tool.toml: [host_lock] mode is one of {[m.value for m in LockMode]}")
    unoffered = Unoffered.SKIP
    try:
        unoffered = Unoffered(table("host_lock").get("unoffered", Unoffered.SKIP))
    except ValueError:
        problems.append(f"tool.toml: [host_lock] unoffered is one of {[u.value for u in Unoffered]}")
    built_in = {k.value for k in Kind}
    plugins: dict[str, PluginDecl] = {}
    for name, body in table("kinds").items():
        if name in built_in:
            problems.append(f"tool.toml: [kinds.{name}] shadows the built-in kind `{name}`")
            continue
        pin_classes = {p.value: p for p in Pin if p is not Pin.NONE}
        pin = pin_classes.get(body.get("pin", Pin.ROLLING.value), Pin.ROLLING)
        if body.get("pin", Pin.ROLLING.value) not in pin_classes:
            problems.append(f"tool.toml: [kinds.{name}] pin is one of {sorted(pin_classes)}")
        ref = body.get("plugin")
        if not isinstance(ref, str):
            problems.append(f'tool.toml: [kinds.{name}] needs `plugin = "<git url>#<sha>"`')
            continue
        plugins[name] = PluginDecl(PluginKind(name), ref, pin)
    registries: dict[str, RegistryDecl] = {}
    for name, body in table("registries").items():
        git, rev, allow = body.get("git"), body.get("rev"), body.get("allow", [])
        if not (isinstance(allow, list) and set(allow) <= {"scripts", "plugins"}):
            problems.append(f"tool.toml: [registries.{name}] allow is a list of scripts, plugins")
        elif not (isinstance(git, str) and isinstance(rev, str)):
            problems.append(f"tool.toml: [registries.{name}] needs `git` and `rev` strings")
        else:
            registries[name] = RegistryDecl(name, git, rev, frozenset(allow))
    if problems:
        raise CatalogError(problems)
    return ToolConfig(mise, uv, lock_mode, unoffered, tuple(platforms), plugins, registries)


def load_tool_config(env_dir: Path) -> ToolConfig:
    return parse_tool_config(tomllib.loads((env_dir / "tool.toml").read_text(encoding="utf-8")))


def load_catalog(env_dir: Path, cfg: ToolConfig) -> Catalog:
    """env/catalog/*.toml (group = file stem, files in name order) + env/presets.toml."""
    files: dict[GroupId, Mapping[str, object]] = {}
    for f in sorted((env_dir / "catalog").glob("*.toml")):
        files[GroupId(f.stem)] = tomllib.loads(f.read_text(encoding="utf-8"))
    presets = tomllib.loads((env_dir / "presets.toml").read_text(encoding="utf-8"))
    return parse_catalog(files, presets, cfg.plugins)


def selection_path(env_dir: Path, state: Path, name: MachineName | None) -> Path:
    """A tracked env/machines/<name>.toml, if present, IS the selection; otherwise the machine-local file. No name
    before `init`."""
    tracked = env_dir / "machines" / f"{name}.toml"
    return tracked if name is not None and tracked.is_file() else state / "selection.toml"


def tracked_machine(env_dir: Path, name: MachineName) -> str | None:
    """The `machine` that env/machines/<name>.toml records, if the file exists and says one."""
    path = env_dir / "machines" / f"{name}.toml"
    machine = tomllib.loads(path.read_text(encoding="utf-8")).get("machine") if path.is_file() else None
    return machine if isinstance(machine, str) else None


@dataclass(frozen=True, slots=True)
class MachineState:
    """~/.config/tool/machine.toml. Only the derived identity, plus, where the OS has no machine ID, the random ID
    that stands in for one. Neither file nor value is ever tracked."""

    identity: Identity
    random_id: str | None


def load_machine_state(path: Path) -> MachineState | None:
    """None before `init`."""
    if not path.exists():
        return None
    raw = tomllib.loads(path.read_text(encoding="utf-8"))
    random_id = raw.get("random_id")
    if not (isinstance(raw.get("identity"), str) and (random_id is None or isinstance(random_id, str))):
        raise ValueError(f"{path}: needs `identity` and an optional `random_id`, both strings")
    return MachineState(parse_identity(raw["identity"]), random_id)


def write_machine_state(path: Path, state: MachineState) -> None:
    root: dict[str, TomlValue] = {"identity": state.identity.text}
    if state.random_id is not None:
        root["random_id"] = state.random_id
    write_atomic(path, dumps({(): root}, header="Machine identity, written by `tool init`. Machine-local, never tracked."))


def os_machine_id(*, termux: bool) -> str | None:
    """The OS's own machine ID, or None where there is none (Termux, a Linux without /etc/machine-id). Confidential
    (machine-id(5)): callers hash it and never print, log or store it."""
    if termux:
        return None
    if sys.platform == "win32":
        import winreg

        # The 64-bit view: a 32-bit Python reads WOW6432Node by default, which has no MachineGuid.
        access = winreg.KEY_READ | winreg.KEY_WOW64_64KEY
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Cryptography", 0, access) as key:
            value, _ = winreg.QueryValueEx(key, "MachineGuid")
        return str(value)
    elif sys.platform == "darwin":
        out = subprocess.run(["ioreg", "-rd1", "-c", "IOPlatformExpertDevice"], capture_output=True, text=True, check=True)
        match = re.search(r'"IOPlatformUUID" = "([^"]+)"', out.stdout)
        return match.group(1) if match else None
    else:
        path = Path("/etc/machine-id")
        return (path.read_text(encoding="ascii").strip() or None) if path.is_file() else None


def load_selection(path: Path, default_machine: str, cat: Catalog) -> tuple[Selection, tuple[str, ...]]:
    """The selection and its warnings. No file yet (before `init`): nothing is selected."""
    if not path.exists():
        return Selection(default_machine, (), (), (), None), ()
    return parse_selection(tomllib.loads(path.read_text(encoding="utf-8")), default_machine, cat)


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
    "env/host.lock: written ONLY by `tool` (first sighting in apply; upgrade; lock --accept). Do not edit.\n"
    "One line per accepted package. Release-bound managers carry the distro release in the key."
)


def write_host_lock(path: Path, lock: HostLock, catalog: Catalog) -> None:
    """Sorted, one line per key, so a merge conflict is a one-line conflict. Every write prunes orphans, so an item's
    lock lines leave in the same commit as the item."""
    kept = prune_orphans(lock, catalog)
    doc: Doc = {(): {"version": 1}, ("accepted",): {k: v for k, v in kept.accepted.items()}}
    write_atomic(path, dumps(doc, header=_HOST_LOCK_HEADER))


def write_atomic(path: Path, text: str) -> None:
    """Temp file in the same directory, then os.replace: a crash leaves the old file or the new one, never half.
    The file keeps its mode; a new one gets 0644."""
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def write_selection(path: Path, sel: Selection) -> None:
    """Sorted lists, so a tracked machine file diffs cleanly. Order never mattered: skip beats add beats preset."""
    root: dict[str, TomlValue] = {
        "machine": sel.machine,
        "presets": sorted(sel.presets),
        "add": sorted(ref_text(r) for r in sel.add),
        "skip": sorted(ref_text(r) for r in sel.skip),
    }
    if sel.lock_mode is not None:
        root["lock_mode"] = sel.lock_mode.value
    header = "Machine selection, rewritten whole by `tool init`, `tool use` and `tool skip`: comments are not kept."
    write_atomic(path, dumps({(): root}, header=header))


def write_seen(path: Path, seen: Seen) -> None:
    header = "Offer history, written by `tool init`, `tool offer` and `tool skip`. Machine-local, never tracked."
    write_atomic(path, dumps({(): {"offered": sorted(seen.offered)}}, header=header))
