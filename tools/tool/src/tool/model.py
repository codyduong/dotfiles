"""The source model: catalog items with per-host sources, presets, selection, seen. Pure and OS-agnostic.

TOML enters once, at `parse_catalog` and `parse_selection`, and leaves as the frozen types below; both collect
every problem before raising. A `mise:` source's options pass through to mise untouched, except `os`: the tag keys
choose the OS. `Host` is an argument, never read from the environment here, so any OS resolves on any machine.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from enum import StrEnum
from typing import Any, NewType, assert_never

from .host import KNOWN_TAGS, Host, Tag
from .kinds import Kind, KindInfo, Pin, PluginKind, Route, id_key, info, plugin_info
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


class _Bad(Exception):  # one problem at one place, collected by the caller
    pass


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
    """A community provider: a mise package-manager plugin, declared in env/tool.toml [kinds.<name>]."""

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
    unoffered: Unoffered | None  # None: env/tool.toml [host_lock] unoffered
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


@dataclass(frozen=True, slots=True)
class Selection:
    """Intent. Written by `init`, `use`, `skip`. Machine-local by default; may be a tracked machines/<name>.toml."""

    machine: str  # the identity `init` derived, `<name>-<6 hex>`
    presets: tuple[PresetId, ...]
    add: tuple[Ref, ...]
    skip: tuple[Ref, ...]  # skip beats add beats preset
    lock_mode: LockMode | None  # per-machine override of env/tool.toml [host_lock] mode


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


# --------------------------------------------------------------------------------------- parsing


def parse_ref(text: str) -> Ref:
    return GroupRef(GroupId(text.removeprefix("group:"))) if text.startswith("group:") else ItemRef(ItemId(text))


def ref_text(ref: Ref) -> str:
    match ref:
        case ItemRef(item):
            return item
        case GroupRef(group):
            return f"group:{group}"
        case _ as unreachable:
            assert_never(unreachable)


_OWN_KEYS = frozenset({"use", "version", "lock", "unoffered"})
_TOOL_RESERVED = frozenset({"os"})


def parse_source(raw: Any, plugins: Mapping[str, PluginDecl]) -> Source:  # Any: tomllib output, validated here
    if isinstance(raw, str):
        table: Mapping[str, Any] = {"use": raw}
    elif isinstance(raw, dict):
        table = raw
    else:
        raise _Bad("expected a string or an inline table")
    use = table.get("use")
    if not isinstance(use, str):
        raise _Bad('a source needs `use = "kind:id"`')
    kind_text, sep, rest = use.partition(":")
    if not sep or not rest:
        raise _Bad(f'"{use}" is not "kind:id"')
    pkg = PkgId(rest)
    kind: Kind | PluginKind
    if kind_text in plugins:
        kind, ki = plugins[kind_text].name, plugin_info(plugins[kind_text].pin)
    else:
        try:
            kind = Kind(kind_text)
        except ValueError:
            raise _Bad(f'unknown kind "{kind_text}" (built in, or declared in tool.toml [kinds])') from None
        ki = info(kind)
    opts = {k: v for k, v in table.items() if k not in _OWN_KEYS}
    extra = set(opts) & _TOOL_RESERVED if ki.opts is None else set(opts) - ki.opts
    if extra:
        raise _Bad(f"{kind} sources do not take {sorted(extra)}")
    version = table.get("version")
    if isinstance(version, list) and not ki.takes_version_list:
        raise _Bad("only a mise tool takes a list of versions")
    for key in ("lock", "unoffered"):
        if key in table and ki.route not in (Route.MISE_PKG, Route.PLUGIN, Route.NATIVE):
            raise _Bad(f"`{key}` applies to host packages only")
    match ki.route:
        case Route.TOOL:
            if isinstance(version, list) and all(isinstance(v, str) for v in version):
                return Tool(pkg, tuple(version), opts)
            if version is None or isinstance(version, str):
                return Tool(pkg, version or "latest", opts)
            raise _Bad("`version` must be a string or a list of strings")
        case Route.MISE_PKG | Route.PLUGIN | Route.NATIVE:
            if version is not None and not isinstance(version, str):
                raise _Bad("`version` must be a string")
            if version is not None and not ki.takes_hand_pin:
                raise _Bad(f"{kind} keeps only the newest build: a `version` pin can never be honoured")
            try:
                lock = LockPolicy(table.get("lock", "default"))
            except ValueError:
                raise _Bad(f"`lock` is one of {[p.value for p in LockPolicy]}") from None
            try:
                unoffered = None if "unoffered" not in table else Unoffered(table["unoffered"])
            except ValueError:
                raise _Bad(f"`unoffered` is one of {[u.value for u in Unoffered]}") from None
            return Package(kind, pkg, ki, version, lock, unoffered, opts)
        case Route.SCRIPT | Route.DOTFILES if version is not None:
            raise _Bad(f"{kind} sources take no `version`")
        case Route.SCRIPT:
            return Script(pkg)
        case Route.DOTFILES:
            return _dotfiles(pkg, opts)
        case _ as unreachable:
            assert_never(unreachable)


def _dotfiles(path: str, opts: Mapping[str, Any]) -> Dotfiles:
    target, exclude, mode = opts.get("target"), opts.get("exclude", []), opts.get("mode")
    if target is not None and not isinstance(target, str):
        raise _Bad("`target` must be a path string")
    if not (isinstance(exclude, list) and all(isinstance(e, str) for e in exclude)):
        raise _Bad("`exclude` must be a list of glob strings")
    try:
        deploy_mode = None if mode is None else DeployMode(mode)
    except ValueError:
        raise _Bad(f"`mode` is one of {[m.value for m in DeployMode]}") from None
    return Dotfiles(path, target, tuple(exclude), deploy_mode)


def parse_catalog(
    group_files: Mapping[GroupId, Mapping[str, Any]],
    presets_raw: Mapping[str, Any],
    plugins: Mapping[str, PluginDecl],
) -> Catalog:
    """The catalog's only validator; downstream trusts the types. A tool key requested two different ways is
    caught in compile, which owns the tool declaration."""
    problems: list[str] = []
    items: dict[ItemId, Item] = {}
    groups: dict[GroupId, str] = {}
    for gid, doc in group_files.items():
        groups[gid] = str(doc.get("description", ""))
        for name, body in doc.items():
            if name == "description":
                continue
            at = f"catalog/{gid}.toml [{name}]"
            if not isinstance(body, dict):
                problems.append(f"{at}: expected a table")
                continue
            iid = ItemId(name)
            if iid in items:
                problems.append(f"{at}: item also defined in group {items[iid].group}")
                continue
            where: dict[Tag, tuple[Source, ...]] = {}
            for key, val in body.items():
                if key == "note":
                    continue
                if Tag(key) not in KNOWN_TAGS:
                    problems.append(f"{at}: unknown host tag `{key}`")
                    continue
                try:
                    raw_sources = [] if val is False else val if isinstance(val, list) else [val]
                    where[Tag(key)] = tuple(parse_source(r, plugins) for r in raw_sources)
                except _Bad as e:
                    problems.append(f"{at}.{key}: {e}")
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


def parse_selection(raw: Mapping[str, Any], default_machine: str, cat: Catalog) -> tuple[Selection, tuple[str, ...]]:
    """A malformed file is a collected `CatalogError`. A preset, item or group the catalog no longer has is a warning,
    and the selection drops it: a stale name must not block `skip` or `use`, the verbs that rewrite the file."""
    problems: list[str] = []
    warnings: list[str] = []

    def strings(key: str) -> list[str]:
        value = raw.get(key, [])
        if isinstance(value, list) and all(isinstance(v, str) for v in value):
            return value
        problems.append(f"selection: `{key}` must be a list of strings")
        return []

    def known(key: str, text: str, found: bool) -> bool:
        if not found:
            warnings.append(f"selection {key}: `{text}` is not in the catalog; ignored")
        return found

    def in_catalog(ref: Ref) -> bool:
        match ref:
            case ItemRef(item):
                return item in cat.items
            case GroupRef(group):
                return group in cat.groups
            case _ as unreachable:
                assert_never(unreachable)

    presets = tuple(PresetId(p) for p in strings("presets") if known("presets", p, p in cat.presets))

    def refs(key: str) -> tuple[Ref, ...]:
        return tuple(r for r in map(parse_ref, strings(key)) if known(key, ref_text(r), in_catalog(r)))

    add, skip = refs("add"), refs("skip")
    lock_mode: LockMode | None = None
    if (mode := raw.get("lock_mode")) is not None:
        try:
            lock_mode = LockMode(mode)
        except ValueError:
            problems.append(f"selection lock_mode: one of {[m.value for m in LockMode]}")
    machine = raw.get("machine", default_machine)
    if not isinstance(machine, str):
        problems.append("selection: `machine` must be a string")
    if problems:
        raise CatalogError(problems)
    return Selection(machine, presets, add, skip, lock_mode), tuple(warnings)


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
