"""TOML in, frozen model types out. Pure.

`parse_catalog` and `parse_selection` collect every problem before raising. A `mise:` source's options pass through to
mise untouched, except `os`: the tag keys choose the OS.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any, assert_never

from .compile import mise_os
from .host import KNOWN_TAGS, Tag, universe_hosts
from .identity import MachineCode
from .kinds import Kind, PluginKind, Route, info, plugin_info
from .model import (
    Catalog,
    CatalogError,
    DeployMode,
    Dotfiles,
    GroupId,
    GroupRef,
    Item,
    ItemId,
    ItemRef,
    LockMode,
    LockPolicy,
    Package,
    PkgId,
    PluginDecl,
    Preset,
    PresetId,
    Ref,
    Script,
    Selection,
    SelectionKey,
    Source,
    Tool,
    Unoffered,
)


class _Bad(Exception):  # one problem at one place, collected by the caller
    pass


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
            raise _Bad(f'unknown kind "{kind_text}" (built in, or declared in ireru.toml [kinds])') from None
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
            problems.extend(_platform_bound(items[iid], at))
    presets = _parse_presets(presets_raw, groups, problems)
    if problems:
        raise CatalogError(problems)
    return Catalog(items, groups, presets)


_PLATFORM_BLIND = ("github:", "http:")


def _platform_bound(item: Item, at: str) -> list[str]:
    """`mise lock` gives a `github:` or `http:` tool the one asset it finds on every platform, and `lock --check` passes
    (spike S1). The OS key is the only guard, so such a source may sit only under a key that one mise OS reaches."""
    reached: dict[Tag, set[str]] = {}
    for host in universe_hosts():
        tag = next((t for t in host.tags if t in item.where), None)
        if tag is not None:
            reached.setdefault(tag, set()).add(mise_os(host.family))
    return [
        f"{at}.{tag}: `{src.id}` would lock one asset for {', '.join(sorted(oses))}; give it one key per OS"
        for tag, oses in reached.items()
        if len(oses) > 1
        for src in item.where[tag]
        if isinstance(src, Tool) and src.id.startswith(_PLATFORM_BLIND)
    ]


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


def parse_selection(raw: Mapping[str, Any], machine: MachineCode | None, cat: Catalog) -> tuple[Selection, tuple[str, ...]]:
    """A malformed file is a collected `CatalogError`. A preset, item or group the catalog no longer has is a warning:
    the selection moves it to `stale`, where resolution never sees it and a rewrite keeps it. A stale name must not
    block `skip` or `use`, the verbs that rewrite the file."""
    problems: list[str] = []
    stale: list[tuple[SelectionKey, str]] = []

    def strings(key: SelectionKey) -> list[str]:
        value = raw.get(key, [])
        if isinstance(value, list) and all(isinstance(v, str) for v in value):
            return value
        problems.append(f"selection: `{key}` must be a list of strings")
        return []

    def in_catalog(ref: Ref) -> bool:
        match ref:
            case ItemRef(item):
                return item in cat.items
            case GroupRef(group):
                return group in cat.groups
            case _ as unreachable:
                assert_never(unreachable)

    presets: list[PresetId] = []
    for text in strings("presets"):
        if text in cat.presets:
            presets.append(PresetId(text))
        else:
            stale.append(("presets", text))

    def kept(key: SelectionKey) -> list[Ref]:
        refs: list[Ref] = []
        for text in strings(key):
            ref = parse_ref(text)
            if in_catalog(ref):
                refs.append(ref)
            else:
                stale.append((key, text))
        return refs

    add, skip = kept("add"), kept("skip")
    lock_mode: LockMode | None = None
    if (mode := raw.get("lock_mode")) is not None:
        try:
            lock_mode = LockMode(mode)
        except ValueError:
            problems.append(f"selection lock_mode: one of {[m.value for m in LockMode]}")
    label = raw.get("label")
    if not (label is None or isinstance(label, str)):
        problems.append("selection: `label` must be a string")
    if problems:
        raise CatalogError(problems)
    warnings = tuple(f"selection {key}: `{text}` is not in the catalog; ignored, kept" for key, text in stale)
    return Selection(machine, tuple(presets), tuple(add), tuple(skip), lock_mode, tuple(stale), label), warnings
