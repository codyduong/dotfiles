"""The compiler: Desired state -> mise config text. The ONLY module that knows mise's config schema.

Two outputs, both build artifacts that nobody edits:

  machine fragment   what THIS host asks mise for. No `os =` filters: the host was resolved before this point.
                     Written to <mise config dir>/conf.d/50-tool-generated.toml on the machine. Untracked.
  universe config    every `mise:` source of every catalog item for every OS family, with `os = [...]`
                     filters. Written to ~/.cache/tool/universe/mise.toml (scratch). Only `mise lock` reads it, to produce
                     the one tracked env/mise.lock that serves all machines. Untracked.

Both come from `tool_decl`, one function, so a tool's request (`version`, options) is identical in the two
files. mise matches a locked version against the tool's request, so the two files must agree; they cannot drift because
both are derived, not synced (derive, don't sync).

mise surface this file writes (full list and stability case in design.md):
  [tools]                  key = "<request>" | { version = ..., <mise tool options>, os = [...] }
  [bootstrap.packages]     "manager:id" = "latest" | "<exact version string>"     (string values only)
  [bootstrap.plugins]      name = "<git url>#<sha>"                               (community kinds only)
  [settings] lockfile_platforms      (universe only)
  min_version                         (both)
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from typing import assert_never

from .host import Host
from .kinds import Kind, Route, route_of
from .locks import Latest, LockKey, Pinned, Request, lock_key, pin_of
from .model import Catalog, Desired, PluginDecl, Source
from .tomlw import Doc, TomlValue, dumps


@dataclass(frozen=True, slots=True)
class ToolDecl:
    key: str  # mise tool spec: "ripgrep", "github:wezterm/wezterm", "aqua:LGUG2Z/komorebi"
    version: str | tuple[str, ...]
    opts: Mapping[str, TomlValue]


@dataclass(frozen=True, slots=True)
class NativeReq:
    kind: Kind
    id: str
    request: Request
    opts: Mapping[str, TomlValue]


@dataclass(frozen=True, slots=True)
class DeployRoot:
    path: str  # relative to the checkout
    target: str | None
    exclude: tuple[str, ...]
    mode: str | None  # None = host default (symlink-each on unix, copy on Windows)


@dataclass(frozen=True, slots=True)
class Compiled:
    tools: Mapping[str, ToolDecl] = field(default_factory=dict)
    packages: Mapping[str, str] = field(default_factory=dict)  # mise-driven host packages
    plugins: Mapping[str, str] = field(default_factory=dict)  # community plugin name -> ref
    native: tuple[NativeReq, ...] = ()  # pkg, psgallery: executed by native.py
    scripts: tuple[str, ...] = ()  # env/scripts/<id>
    deploy: tuple[DeployRoot, ...] = ()  # in overlay order


class CompileError(Exception):
    pass


def tool_decl(src: Source) -> ToolDecl:
    """THE place an item becomes a mise tool request. Pinning is mise.lock's job: the request stays `latest`."""
    return ToolDecl(str(src.id), src.version if src.version is not None else "latest", dict(src.opts))


def _request_text(r: Request) -> str:
    match r:
        case Pinned(version, _):
            return version
        case Latest():
            return "latest"
        case _ as unreachable:
            assert_never(unreachable)


def compile_machine(
    desired: Desired,
    host: Host,
    requests: Mapping[LockKey, Request],
    plugins: Mapping[str, PluginDecl],
) -> Compiled:
    """Pure. `requests` is what `locks.decide` said for each host package; this function only routes."""
    pins = {n: p.pin for n, p in plugins.items()}
    tools: dict[str, ToolDecl] = {}
    packages: dict[str, str] = {}
    used_plugins: dict[str, str] = {}
    native: list[NativeReq] = []
    scripts: list[str] = []
    deploy: list[DeployRoot] = []
    for res in desired:
        for src in res.sources:
            route = route_of(src.kind)
            match route:
                case Route.TOOL:
                    decl = tool_decl(src)
                    if tools.setdefault(decl.key, decl) != decl:
                        raise CompileError(f"{decl.key} is requested with two different decls (item {res.item})")
                case Route.MISE_PKG | Route.PLUGIN:
                    req = requests[lock_key(src, host, pin_of(src.kind, pins))]
                    packages[f"{src.kind}:{src.id}"] = _request_text(req)
                    if route is Route.PLUGIN:
                        used_plugins[str(src.kind)] = plugins[str(src.kind)].ref
                case Route.NATIVE:
                    assert isinstance(src.kind, Kind)
                    req = requests[lock_key(src, host, pin_of(src.kind, pins))]
                    native.append(NativeReq(src.kind, str(src.id), req, dict(src.opts)))
                case Route.LOCAL:
                    if src.kind is Kind.SCRIPT:
                        scripts.append(str(src.id))
                    else:
                        o = src.opts
                        deploy.append(
                            DeployRoot(
                                str(src.id),
                                str(o["target"]) if "target" in o else None,
                                tuple(str(e) for e in _as_list(o.get("exclude", []))),
                                str(o["mode"]) if "mode" in o else None,
                            )
                        )
                case _ as unreachable:
                    assert_never(unreachable)
    return Compiled(tools, packages, used_plugins, tuple(native), tuple(scripts), tuple(deploy))


def _as_list(v: TomlValue) -> list[TomlValue]:
    return v if isinstance(v, list) else [v]


@dataclass(frozen=True, slots=True)
class Universe:
    tools: Mapping[str, ToolDecl]
    os: Mapping[str, tuple[str, ...]]  # tool key -> mise OS names where some host uses it
    platforms: tuple[str, ...]  # mise lock platforms of the OS families


def compile_universe(cat: Catalog, hosts: Sequence[Host], platforms: Sequence[str]) -> Universe:
    """Every mise source of every item for every OS family. Not limited to any machine's selection: the lock must
    serve a machine that selects the item later."""
    tools: dict[str, ToolDecl] = {}
    oses: dict[str, set[str]] = {}
    for host in hosts:
        for item in cat.items.values():
            for src in item.sources_for(host):
                if src.kind is Kind.MISE:
                    decl = tool_decl(src)
                    if tools.setdefault(decl.key, decl) != decl:
                        raise CompileError(f"{decl.key}: item {item.id} requests it differently on {host.name}")
                    oses.setdefault(decl.key, set()).add(host.mise_os)
    return Universe(
        dict(sorted(tools.items())),
        {k: tuple(sorted(v)) for k, v in oses.items()},
        tuple(platforms),
    )


# --------------------------------------------------------------------------------------- rendering

_ALL_OS = ("android", "linux", "macos", "windows")


def _tool_value(d: ToolDecl, os: tuple[str, ...] | None = None) -> TomlValue:
    version: TomlValue = d.version if isinstance(d.version, str) else list(d.version)
    opts: dict[str, TomlValue] = dict(d.opts)
    if os is not None and os != _ALL_OS:
        opts["os"] = list(os)
    return version if not opts else {"version": version, **opts}


GENERATED ="GENERATED by tool from env/ (selection: {sel}). Do not edit: the next `tool apply` overwrites this file."


def render_machine(c: Compiled, *, min_mise: str, selection_label: str) -> str:
    doc: dict[tuple[str, ...], Mapping[str, TomlValue]] = {(): {"min_version": {"hard": min_mise}}}
    if c.tools:
        doc[("tools",)] = {k: _tool_value(d) for k, d in c.tools.items()}
    if c.packages:
        doc[("bootstrap", "packages")] = dict(c.packages)
    if c.plugins:
        doc[("bootstrap", "plugins")] = dict(c.plugins)
    extra = [
        f"{label}: " + ", ".join(items)
        for label, items in (
            ("native (tool runs these, not mise)", [f"{n.kind}:{n.id}={_request_text(n.request)}" for n in c.native]),
            ("scripts", list(c.scripts)),
            ("dotfiles roots, in overlay order", [d.path for d in c.deploy]),
        )
        if items
    ]
    return dumps(doc, header="\n".join([GENERATED.format(sel=selection_label), *extra]))


def render_universe(u: Universe, *, min_mise: str) -> str:
    doc: Doc = {
        (): {"min_version": {"hard": min_mise}},
        ("settings",): {"lockfile_platforms": list(u.platforms)},
        ("tools",): {k: _tool_value(d, u.os[k]) for k, d in u.tools.items()},
    }
    return dumps(doc, header="GENERATED by `tool lock`: every mise tool of every catalog item, for every OS family.\nOnly `mise lock` reads this; the result is env/mise.lock.")

