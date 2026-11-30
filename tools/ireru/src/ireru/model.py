"""The source model: catalog items with per-host sources, presets, selection, seen. Pure and OS-agnostic.

TOML enters once, in parse.py, and leaves as the frozen types below. `Host` is an argument, never read from the
environment here, so any OS resolves on any machine.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from enum import StrEnum
from typing import Literal, NewType

from .host import Host, Tag
from .identity import MachineCode
from .kinds import Kind, KindInfo, Pin, PluginKind, id_key
from .tomlw import TomlValue

ItemId = NewType("ItemId", str)  # "ripgrep", or "community/ripgrep" for a registry item
GroupId = NewType("GroupId", str)  # the catalog file's stem: cli, dev, gaming
PresetId = NewType("PresetId", str)
PkgId = NewType("PkgId", str)  # the id inside a kind: "Git.Git", "github:wezterm/wezterm", "windows/.files/%APPDATA%"


class CatalogError(Exception):
    """Every problem found in one load, so the user fixes them in one pass."""

    def __init__(self, problems: Sequence[str]) -> None:
        super().__init__("\n".join(problems))
        self.problems = tuple(problems)


class LockPolicy(StrEnum):
    DEFAULT = "default"  # follow the effective host-lock mode
    STRICT = "strict"  # always enforce the accepted version, whatever the mode
    IGNORE = "ignore"  # never pinned, never recorded: self-updating apps


class Unoffered(StrEnum):
    """What happens when the source no longer offers the version a package is held to."""

    SKIP = "skip"  # install nothing and warn: the lock needs a resolution
    LATEST = "latest"  # install latest instead


class LockMode(StrEnum):
    NEW_INSTALLS = "new-installs"  # (a): a new install gets the accepted version; installed packages never move
    EXACT = "exact"  # (b): every machine is moved to the accepted version, downgrading where the manager can


class DeployMode(StrEnum):
    SYMLINK_EACH = "symlink-each"  # each file a symlink into the checkout, directories real
    COPY = "copy"


@dataclass(frozen=True, slots=True)
class PluginDecl:
    """A community provider: a mise package-manager plugin, declared in env/ireru.toml [kinds.<name>]."""

    name: PluginKind
    ref: str  # "https://github.com/someone/mise-foo#<40-hex sha>": pinned by commit, never by branch
    pin: Pin


@dataclass(frozen=True, slots=True)
class Tool:
    """A mise tool. The request stays as written (default "latest"); mise.lock pins it."""

    id: PkgId  # the mise tool spec: "ripgrep", "github:wezterm/wezterm"
    version: str | tuple[str, ...]
    opts: Mapping[str, TomlValue]  # mise tool options, passed through


@dataclass(frozen=True, slots=True)
class Package:
    """A host package, run by mise (`[bootstrap.packages]`, plugins) or by native.py."""

    kind: Kind | PluginKind
    id: PkgId
    info: KindInfo
    hand_pin: str | None  # catalog `version`: beats the lock, never recorded, never moved by `upgrade`
    lock: LockPolicy
    unoffered: Unoffered | None  # None: env/ireru.toml [host_lock] unoffered
    opts: Mapping[str, TomlValue]


@dataclass(frozen=True, slots=True)
class Script:
    id: PkgId  # env/scripts/<id>


@dataclass(frozen=True, slots=True)
class Dotfiles:
    path: str  # relative to the checkout
    target: str | None  # None: $HOME
    exclude: tuple[str, ...]
    mode: DeployMode | None  # None: the host's default


Source = Tool | Package | Script | Dotfiles


@dataclass(frozen=True, slots=True)
class Item:
    id: ItemId
    group: GroupId
    # tag -> sources. An empty tuple means "deliberately nothing here" and stops fall-through to `any`.
    # A tag that is absent means "not applicable". Both are quiet; neither is ever offered or reported.
    where: Mapping[Tag, tuple[Source, ...]]
    note: str

    def sources_for(self, host: Host) -> tuple[Source, ...]:
        for tag in host.tags:
            if tag in self.where:
                return self.where[tag]
        return ()


@dataclass(frozen=True, slots=True)
class Preset:
    id: PresetId
    description: str
    extends: tuple[PresetId, ...]
    groups: tuple[GroupId, ...]


@dataclass(frozen=True, slots=True)
class Catalog:
    items: Mapping[ItemId, Item]  # file order within a group file, files sorted by name: deploy order relies on it
    groups: Mapping[GroupId, str]  # group -> description
    presets: Mapping[PresetId, Preset]


@dataclass(frozen=True, slots=True)
class ItemRef:
    item: ItemId


@dataclass(frozen=True, slots=True)
class GroupRef:
    group: GroupId


Ref = ItemRef | GroupRef  # "ripgrep" or "group:gaming" in the file
SelectionKey = Literal["presets", "add", "skip"]


@dataclass(frozen=True, slots=True)
class Selection:
    """Intent. Written by `init`, `use`, `skip`. Machine-local by default; may be a tracked machines/<code>.toml."""

    machine: MachineCode | None  # this machine's code, from machine.toml, never from the file; None before `init`
    presets: tuple[PresetId, ...]
    add: tuple[Ref, ...]
    skip: tuple[Ref, ...]  # skip beats add beats preset
    lock_mode: LockMode | None  # per-machine override of env/ireru.toml [host_lock] mode
    # Names the catalog lacks, as written: resolution never sees them, and every rewrite keeps them, so an entry
    # takes effect again when its package comes back.
    stale: tuple[tuple[SelectionKey, str], ...] = ()
    label: str | None = None  # `label = "desktop"`: for people reading git; the tool never matches on it


@dataclass(frozen=True, slots=True)
class Seen:
    """History: items this machine was already offered. Local, never tracked, and its own file, so intent and
    history never share a writer."""

    offered: frozenset[ItemId]


@dataclass(frozen=True, slots=True)
class Resolved:
    item: ItemId
    sources: tuple[Source, ...]
    why: str  # "preset:workstation" | "add"


Desired = tuple[Resolved, ...]  # what THIS host should have, in catalog order


# --------------------------------------------------------------------------------------- resolution


def preset_groups(cat: Catalog, ids: Sequence[PresetId]) -> frozenset[GroupId]:
    """Union of the groups of the presets and everything they extend."""
    out: set[GroupId] = set()
    todo = list(ids)
    seen: set[PresetId] = set()
    while todo:
        pid = todo.pop()
        if pid in seen:
            continue
        seen.add(pid)
        out.update(cat.presets[pid].groups)
        todo.extend(cat.presets[pid].extends)
    return frozenset(out)


def _expand(cat: Catalog, refs: Sequence[Ref]) -> set[ItemId]:
    out: set[ItemId] = set()
    for r in refs:
        match r:
            case ItemRef(item):
                out.add(item)
            case GroupRef(group):
                out.update(i.id for i in cat.items.values() if i.group == group)
    return out


def selected(cat: Catalog, sel: Selection) -> dict[ItemId, str]:
    """Item -> why it is wanted. skip beats add beats preset."""
    wanted: dict[ItemId, str] = {}
    groups = preset_groups(cat, sel.presets)
    for item in cat.items.values():
        if item.group in groups:
            wanted[item.id] = f"preset:{item.group}"
    for iid in _expand(cat, sel.add):
        wanted.setdefault(iid, "add")
    for iid in _expand(cat, sel.skip):
        wanted.pop(iid, None)
    return wanted


def resolve(cat: Catalog, sel: Selection, host: Host) -> Desired:
    """What this host should have. Items with no source here are dropped quietly."""
    why = selected(cat, sel)
    out: list[Resolved] = []
    for iid, item in cat.items.items():  # catalog order, not set order: deploy overlays rely on it
        if iid in why and (srcs := item.sources_for(host)):
            out.append(Resolved(iid, srcs, why[iid]))
    return tuple(out)


def host_packages(desired: Desired) -> Iterator[tuple[ItemId, Package]]:
    for res in desired:
        for src in res.sources:
            if isinstance(src, Package):
                yield res.item, src


def pending(cat: Catalog, sel: Selection, seen: Seen, host: Host) -> tuple[ItemId, ...]:
    """Items that apply here and were neither selected, skipped nor offered. An item in a selected group is never
    pending: it installs on the next apply. Each pending item is offered once."""
    active = set(selected(cat, sel))
    skipped = _expand(cat, sel.skip)
    return tuple(
        i.id
        for i in cat.items.values()
        if i.id not in active and i.id not in skipped and i.id not in seen.offered and i.sources_for(host)
    )


# --------------------------------------------------------------------------------------- hand installs


@dataclass(frozen=True, slots=True)
class Found:
    """Something this machine reports as installed: a tool in the hand-owned mise `config.toml`, or a package in a
    host manager's explicitly installed set. Listing them is I/O (mise.py, native.py)."""

    kind: Kind | PluginKind
    id: PkgId


def unmanaged(desired: Desired, found: Iterable[Found]) -> tuple[Found, ...]:
    """Hand installs: what this machine has that its own selection does not emit, in probe order.

    Compared with `desired`, not the whole catalog: a package that is in the catalog but not selected here is still
    lost with the machine. `status` flags them; nothing removes them.
    """
    managed: set[tuple[str, str]] = set()
    for res in desired:
        for src in res.sources:
            match src:
                case Tool(id=tool):
                    managed.add((Kind.MISE, tool))
                case Package(kind=kind, id=pkg):
                    managed.add((kind, id_key(kind, pkg)))
    return tuple(f for f in found if (f.kind, id_key(f.kind, f.id)) not in managed)
