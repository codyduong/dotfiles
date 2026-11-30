"""The user's files, in and out. tomllib output enters here and leaves as frozen types.

"Which files make the model" has one answer: this module. Each file has exactly one writer function:
  env/tool.toml, env/catalog/*, env/presets.toml, env/scripts/*   the user (text editor); no code writes them
  env/host.lock                                                   locks.write_host_lock
  env/mise.lock                                                   mise (mise.lock_universe), nobody else
  selection (local or env/machines/<name>.toml)                   write_selection
  seen.toml                                                       write_seen
Writers always target the checkout or the state dir, never a deployed copy.
"""

from __future__ import annotations

import tomllib
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

from .kinds import Pin, PluginKind
from .model import (
    Catalog,
    GroupId,
    ItemId,
    LockMode,
    PluginDecl,
    Seen,
    Selection,
    parse_catalog,
    parse_selection,
)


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
    lock_platforms: tuple[str, ...]  # mise lock platforms of the universe lock
    plugins: Mapping[str, PluginDecl]
    registries: Mapping[str, RegistryDecl]


def load_tool_config(env_dir: Path) -> ToolConfig:
    raw = tomllib.loads((env_dir / "tool.toml").read_text(encoding="utf-8"))
    plugins = {
        name: PluginDecl(PluginKind(name), str(body["plugin"]), Pin(body.get("pin", "rolling")))
        for name, body in raw.get("kinds", {}).items()
    }
    registries = {
        name: RegistryDecl(name, str(b["git"]), str(b["rev"]), frozenset(b.get("allow", [])))
        for name, b in raw.get("registries", {}).items()
    }
    return ToolConfig(
        mise=str(raw["bootstrap"]["mise"]),
        uv=str(raw["bootstrap"]["uv"]),
        lock_mode=LockMode(raw.get("host_lock", {}).get("mode", "new-installs")),
        lock_platforms=tuple(str(p) for p in raw["lock"]["platforms"]),
        plugins=plugins,
        registries=registries,
    )


def load_catalog(env_dir: Path, cfg: ToolConfig, registry_dirs: Mapping[str, Path] | None = None) -> Catalog:
    """env/catalog/*.toml (group = file stem, files in name order) + env/presets.toml.
    Registry items arrive as `<registry>/<item>` from registry.sync()'s checkouts; see registry.py."""
    files: dict[GroupId, Mapping[str, object]] = {}
    for f in sorted((env_dir / "catalog").glob("*.toml")):
        files[GroupId(f.stem)] = tomllib.loads(f.read_text(encoding="utf-8"))
    presets = tomllib.loads((env_dir / "presets.toml").read_text(encoding="utf-8"))
    return parse_catalog(files, presets, cfg.plugins)


def load_selection(path: Path, default_machine: str) -> Selection:
    return parse_selection(tomllib.loads(path.read_text(encoding="utf-8")), default_machine)


def load_seen(path: Path) -> Seen:
    if not path.exists():
        return Seen(frozenset())
    raw = tomllib.loads(path.read_text(encoding="utf-8"))
    return Seen(frozenset(ItemId(i) for i in raw.get("offered", [])))


def write_selection(path: Path, sel: Selection) -> None:
    raise NotImplementedError("tomlw.dumps; atomic replace; sorted lists so a tracked machine file diffs cleanly")


def write_seen(path: Path, seen: Seen) -> None:
    raise NotImplementedError("tomlw.dumps; atomic replace; local file, never tracked")
