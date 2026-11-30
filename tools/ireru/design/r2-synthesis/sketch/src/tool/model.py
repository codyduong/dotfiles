"""The source model: catalog of logical items with per-host sources, presets, selection, seen.

Everything here is pure and OS-agnostic. TOML is parsed once at the boundary (`parse_catalog`,
`parse_selection`) into the frozen types below; nothing downstream sees a raw dict. Mise vocabulary
(`os = [...]`, env, conf.d) appears nowhere in this file: a mise change cannot reach the model.

Dominant access patterns and how the structures serve them:
  * "what does this host install?"  `resolve(catalog, selection, host)`: one pass over selected items, one
    `Item.sources_for(host)` lookup each (a tag-ordered dict probe).
  * "what is new in the repo that I was never asked about?"  `pending(...)`: set difference, no state but `Seen`.
  * "compile for host X without being on X"  Host is an argument, never read from the environment here.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from enum import StrEnum
from typing import Any, NewType

from .host import KNOWN_TAGS, Host, Tag
from .kinds import Kind, PluginKind, Pin, Route, info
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


class _Bad(Exception):  # internal: one problem at one place
    pass


class LockPolicy(StrEnum):
    DEFAULT = "default"  # follow the effective host-lock mode
    STRICT = "strict"  # always enforce the accepted version, whatever the mode
    IGNORE = "ignore"  # never pinned, never recorded: self-updating apps


@dataclass(frozen=True, slots=True)
class PluginDecl:
    """A community provider: a mise package-manager plugin, declared in env/tool.toml [kinds.<name>]."""

    name: PluginKind
    ref: str  # "https://github.com/someone/mise-foo#<40-hex sha>": pinned by commit, never by branch
    pin: Pin


@dataclass(frozen=True, slots=True)
class Source:
    """One concrete way to get a thing on one kind of host."""

    kind: Kind | PluginKind
    id: PkgId
    # mise tools: the version request (default "latest"; pinning is mise.lock's job).
    # host kinds: a hand pin that beats the lock. Never recorded, never moved by `upgrade`.
    version: str | tuple[str, ...] | None
    lock: LockPolicy
    opts: Mapping[str, TomlValue]  # tools: passed through to mise verbatim; other kinds: validated keys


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


# --------------------------------------------------------------------------------------- selection


@dataclass(frozen=True, slots=True)
class ItemRef:
    item: ItemId


@dataclass(frozen=True, slots=True)
class GroupRef:
    group: GroupId


Ref = ItemRef | GroupRef  # "ripgrep" or "group:gaming" in the file


class LockMode(StrEnum):
    NEW_INSTALLS = "new-installs"  # (a): a new install gets the accepted version; installed packages never move
    EXACT = "exact"  # (b): every machine is moved to the accepted version, downgrading if the manager can


@dataclass(frozen=True, slots=True)
class Selection:
    """Intent. Written by `init`, `use`, `skip`. Machine-local by default; may be a tracked machines/<name>.toml."""

    machine: str
    presets: tuple[PresetId, ...]
    add: tuple[Ref, ...]
    skip: tuple[Ref, ...]  # skip beats add beats preset
    lock_mode: LockMode | None  # per-machine override of env/tool.toml [host_lock] mode


@dataclass(frozen=True, slots=True)
class Seen:
    """History. Which items this machine has already been offered. Always local, never tracked, own file:
    intent (tracked or not) and history never share a writer (separate-before-serializing-shared-state)."""

    offered: frozenset[ItemId]


@dataclass(frozen=True, slots=True)
class Resolved:
    item: ItemId
    sources: tuple[Source, ...]
    why: str  # "preset:workstation" | "group:gaming" | "add"


Desired = tuple[Resolved, ...]  # what THIS host should have, in catalog order


# --------------------------------------------------------------------------------------- parsing


def parse_ref(text: str) -> Ref:
    return GroupRef(GroupId(text.removeprefix("group:"))) if text.startswith("group:") else ItemRef(ItemId(text))


def _split_source(spec: str) -> tuple[str, PkgId]:
    kind, sep, rest = spec.partition(":")
    if not sep or not rest:
        raise _Bad(f'"{spec}" is not "kind:id"')
    return kind, PkgId(rest)


_OWN_KEYS = frozenset({"use", "version", "lock"})
# Keys a non-tool kind accepts besides our own. Tools pass any key through to mise, which validates it.
_ALLOWED_OPTS: dict[Kind, frozenset[str]] = {
    Kind.DOTFILES: frozenset({"target", "exclude", "mode"}),
    Kind.PSGALLERY: frozenset({"prerelease"}),
}


def parse_source(raw: Any, plugins: Mapping[str, PluginDecl]) -> Source:  # Any: tomllib output, validated here
    table: Mapping[str, Any] = {"use": raw} if isinstance(raw, str) else _as_table(raw)
    use = table.get("use")
    if not isinstance(use, str):
        raise _Bad('a source needs `use = "kind:id"`')
    kind_text, pkg = _split_source(use)
    kind: Kind | PluginKind
    if kind_text in plugins:
        kind = plugins[kind_text].name
    else:
        try:
            kind = Kind(kind_text)
        except ValueError:
            raise _Bad(f'unknown kind "{kind_text}" (built in, or declared in tool.toml [kinds])') from None
    version = table.get("version")
    if isinstance(version, list):
        version = tuple(str(v) for v in version)
    elif version is not None and not isinstance(version, str):
        raise _Bad("`version` must be a string (or a list of strings for a mise tool)")
    lock = LockPolicy(str(table.get("lock", "default")))
    opts = {k: v for k, v in table.items() if k not in _OWN_KEYS}
    if isinstance(kind, Kind) and info(kind).route is not Route.TOOL:
        extra = set(opts) - _ALLOWED_OPTS.get(kind, frozenset())
        if extra:
            raise _Bad(f"{kind.value} sources do not take {sorted(extra)}")
        if isinstance(version, tuple):
            raise _Bad("a host source takes one `version`")
        if version is not None and info(kind).pin is Pin.ROLLING:
            raise _Bad(f"{kind.value} keeps only the newest build: a `version` pin can never be honoured")
    return Source(kind, pkg, version, lock, opts)


def _as_table(raw: Any) -> Mapping[str, Any]:
    if not isinstance(raw, dict):
        raise _Bad("expected a string or an inline table")
    return raw


def parse_where(raw: Any, plugins: Mapping[str, PluginDecl]) -> tuple[Source, ...]:
    if raw is False:
        return ()
    if isinstance(raw, list):
        return tuple(parse_source(r, plugins) for r in raw)
    return (parse_source(raw, plugins),)


def parse_catalog(
    group_files: Mapping[GroupId, Mapping[str, Any]],
    presets_raw: Mapping[str, Any],
    plugins: Mapping[str, PluginDecl],
) -> Catalog:
    """Pure: takes tomllib output. The only validator; downstream trusts the types (boundary-discipline).

    Checks: tags are known; kinds are known; per-kind option keys; item ids unique across files; presets
    reference known groups and are acyclic; a tool key is not requested with two different decls (checked in
    compile, which owns the tool decl); a group file's non-table keys are only `description`.
    """
    problems: list[str] = []
    items: dict[ItemId, Item] = {}
    groups: dict[GroupId, str] = {}
    for gid, doc in group_files.items():
        groups[gid] = str(doc.get("description", ""))
        for name, body in doc.items():
            if name == "description":
                continue
            where_path = f"catalog/{gid}.toml [{name}]"
            if not isinstance(body, dict):
                problems.append(f"{where_path}: expected a table")
                continue
            iid = ItemId(name)
            if iid in items:
                problems.append(f"{where_path}: item also defined in group {items[iid].group}")
                continue
            where: dict[Tag, tuple[Source, ...]] = {}
            for key, val in body.items():
                if key == "note":
                    continue
                if Tag(key) not in KNOWN_TAGS:
                    problems.append(f"{where_path}: unknown host tag `{key}`")
                    continue
                try:
                    where[Tag(key)] = parse_where(val, plugins)
                except _Bad as e:
                    problems.append(f"{where_path}.{key}: {e}")
            items[iid] = Item(iid, gid, where, str(body.get("note", "")))
    presets = _parse_presets(presets_raw, groups, problems)
    if problems:
        raise CatalogError(problems)
    return Catalog(items, groups, presets)


def _parse_presets(raw: Mapping[str, Any], groups: Mapping[GroupId, str], problems: list[str]) -> dict[PresetId, Preset]:
    out: dict[PresetId, Preset] = {}
    for name, body in raw.get("preset", {}).items():
        pid = PresetId(name)
        out[pid] = Preset(
            pid,
            str(body.get("description", "")),
            tuple(PresetId(e) for e in body.get("extends", [])),
            tuple(GroupId(g) for g in body.get("groups", [])),
        )
    for p in out.values():
        problems.extend(f"preset {p.id}: unknown group {g}" for g in p.groups if g not in groups)
        problems.extend(f"preset {p.id}: unknown preset {e}" for e in p.extends if e not in out)

    def cyclic(pid: PresetId, path: tuple[PresetId, ...]) -> bool:
        return pid in path or any(cyclic(e, (*path, pid)) for e in out[pid].extends if e in out)

    problems.extend(f"preset {p.id}: extends itself through a cycle" for p in out.values() if cyclic(p.id, ()))
    return out


def parse_selection(raw: Mapping[str, Any], default_machine: str) -> Selection:
    mode = raw.get("lock_mode")
    return Selection(
        machine=str(raw.get("machine", default_machine)),
        presets=tuple(PresetId(p) for p in raw.get("presets", [])),
        add=tuple(parse_ref(a) for a in raw.get("add", [])),
        skip=tuple(parse_ref(a) for a in raw.get("skip", [])),
        lock_mode=LockMode(mode) if mode else None,
    )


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
    for r in sel.add:
        for iid in _expand(cat, [r]):
            wanted.setdefault(iid, "add")
    for iid in _expand(cat, sel.skip):
        wanted.pop(iid, None)
    return {i: w for i, w in wanted.items() if i in cat.items}


def resolve(cat: Catalog, sel: Selection, host: Host) -> Desired:
    """What this host should have. Items with no source here are dropped quietly."""
    why = selected(cat, sel)
    out: list[Resolved] = []
    for iid, item in cat.items.items():  # catalog order, not set order: deploy overlays rely on it
        if iid in why and (srcs := item.sources_for(host)):
            out.append(Resolved(iid, srcs, why[iid]))
    return tuple(out)


def pending(cat: Catalog, sel: Selection, seen: Seen, host: Host) -> tuple[ItemId, ...]:
    """New-to-this-machine items that apply here and were neither selected nor skipped nor offered.

    An item in a selected group is never pending: it installs on the next apply (that is how "a new tool was
    put in the repo and must be pulled down" works with no ceremony). Pending is only for items outside what
    this machine chose, and each is offered once.
    """
    active = set(selected(cat, sel))
    skipped = _expand(cat, sel.skip)
    return tuple(
        i.id
        for i in cat.items.values()
        if i.id not in active and i.id not in skipped and i.id not in seen.offered and i.sources_for(host)
    )
