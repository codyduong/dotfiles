"""The compiler: desired state -> mise config text. The only module that knows mise's config schema and OS names.

Two derived outputs that nobody edits: the machine fragment (this host only, so no `os` filters) and the universe
config (every mise tool of every family, with `os` filters; only `mise lock` reads it). Both take a tool's request
from `tool_decl`, so the two files cannot disagree about it.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import assert_never

from .host import Family, Host
from .kinds import Kind, KindInfo, Route
from .locks import Downgrade, HostLock, Install, Installed, Latest, LockKey, Pinned, Request, Withheld, lock_key, requests_for
from .model import (
    Catalog,
    DeployMode,
    Desired,
    Dotfiles,
    GroupRef,
    LockMode,
    Package,
    PluginDecl,
    Script,
    Selection,
    Tool,
    Unoffered,
    resolve,
)
from .tomlw import Doc, TomlValue, dumps


def mise_os(family: Family) -> str:
    """What mise calls a family's OS in `os = [...]`."""
    match family:
        case Family.WINDOWS:
            return "windows"
        case Family.MACOS:
            return "macos"
        case Family.UBUNTU | Family.DEBIAN | Family.FEDORA | Family.ARCH | Family.LINUX:
            return "linux"
        case Family.TERMUX:
            return "android"
        case _ as unreachable:
            assert_never(unreachable)


_ALL_OS = tuple(sorted({mise_os(f) for f in Family}))


@dataclass(frozen=True, slots=True)
class ToolDecl:
    key: str  # mise tool spec: "ripgrep", "github:wezterm/wezterm", "aqua:LGUG2Z/komorebi"
    version: str | tuple[str, ...]
    opts: Mapping[str, TomlValue]


@dataclass(frozen=True, slots=True)
class NativeReq:
    kind: Kind
    id: str
    request: Install
    opts: Mapping[str, TomlValue]


@dataclass(frozen=True, slots=True)
class DeployRoot:
    path: str  # relative to the checkout
    target: str | None
    exclude: tuple[str, ...]
    mode: DeployMode


@dataclass(frozen=True, slots=True)
class Compiled:
    tools: Mapping[str, ToolDecl]
    packages: Mapping[str, str]  # mise-driven host packages: "manager:id" -> "latest" | exact version
    plugins: Mapping[str, str]  # community plugin name -> ref
    native: tuple[NativeReq, ...]  # pkg, psgallery: run by native.py
    scripts: tuple[str, ...]  # env/scripts/<id>, in catalog order: apply runs them in this order
    deploy: tuple[DeployRoot, ...]  # in overlay order


class CompileError(Exception):
    pass


def tool_decl(tool: Tool) -> ToolDecl:
    """THE place an item becomes a mise tool request."""
    return ToolDecl(tool.id, tool.version, tool.opts)


def _request_text(r: Install) -> str:
    match r:
        case Pinned(version, _) | Downgrade(version):
            return version
        case Latest():
            return "latest"
        case _ as unreachable:
            assert_never(unreachable)


def compile_machine(
    desired: Desired, host: Host, requests: Mapping[LockKey, Request], plugins: Mapping[str, PluginDecl]
) -> Compiled:
    """Pure routing: `requests` already holds what `locks.decide` said for each host package."""
    tools: dict[str, ToolDecl] = {}
    packages: dict[str, str] = {}
    used_plugins: dict[str, str] = {}
    native: list[NativeReq] = []
    scripts: list[str] = []
    deploy: list[DeployRoot] = []
    default_mode = DeployMode.COPY if host.family is Family.WINDOWS else DeployMode.SYMLINK_EACH
    for res in desired:
        for src in res.sources:
            match src:
                case Tool():
                    decl = tool_decl(src)
                    if tools.setdefault(decl.key, decl) != decl:
                        raise CompileError(f"{decl.key} is requested with two different decls (item {res.item})")
                case Package(kind=kind, info=KindInfo(route=route)):
                    req = requests[lock_key(src, host)]
                    if isinstance(req, Withheld):
                        continue
                    if route is Route.NATIVE and isinstance(kind, Kind):
                        native.append(NativeReq(kind, src.id, req, src.opts))
                    else:
                        packages[f"{kind}:{src.id}"] = _request_text(req)
                        if route is Route.PLUGIN:
                            used_plugins[kind] = plugins[kind].ref
                case Script(id=script):
                    scripts.append(script)
                case Dotfiles(path, target, exclude, mode):
                    deploy.append(DeployRoot(path, target, exclude, mode or default_mode))
                case _ as unreachable:
                    assert_never(unreachable)
    return Compiled(tools, packages, used_plugins, tuple(native), tuple(scripts), tuple(deploy))


@dataclass(frozen=True, slots=True)
class Universe:
    tools: Mapping[str, ToolDecl]
    os: Mapping[str, tuple[str, ...]]  # tool key -> mise OS names where some host uses it
    platforms: tuple[str, ...]  # mise lock platforms of the OS families


def compile_universe(cat: Catalog, hosts: Sequence[Host], platforms: Sequence[str]) -> Universe:
    """Every mise source of every item for every family, selected or not: the lock must serve a machine that selects
    an item later."""
    tools: dict[str, ToolDecl] = {}
    oses: dict[str, set[str]] = {}
    for host in hosts:
        for item in cat.items.values():
            for src in item.sources_for(host):
                if isinstance(src, Tool):
                    decl = tool_decl(src)
                    if tools.setdefault(decl.key, decl) != decl:
                        raise CompileError(f"{decl.key}: item {item.id} requests it differently on {host.family}")
                    oses.setdefault(decl.key, set()).add(mise_os(host.family))
    return Universe(dict(sorted(tools.items())), {k: tuple(sorted(v)) for k, v in oses.items()}, tuple(platforms))


# --------------------------------------------------------------------------------------- rendering


def _tool_value(d: ToolDecl, os: tuple[str, ...] | None = None) -> TomlValue:
    """mise rejects `{ version = [...], ... }`: a version list with options is one inline table per version (S1)."""
    opts: dict[str, TomlValue] = dict(d.opts)
    if os is not None and os != _ALL_OS:
        opts["os"] = list(os)
    if not opts:
        return d.version
    if isinstance(d.version, tuple):
        return [{"version": v, **opts} for v in d.version]
    return {"version": d.version, **opts}


GENERATED = "GENERATED by ireru from env/ (selection: {sel}). Do not edit: the next `ireru apply` overwrites this file."

# The two paths ireru writes under mise's config dir, and nothing else there. A global conf.d fragment shares the
# directory's lockfile (S3, S4); the name uses hyphens because a dot in it would select a mise environment.
FRAGMENT = Path("conf.d") / "50-ireru-generated.toml"
LOCK = Path("mise.lock")

# In both files, so `mise lock` and `install --locked` agree. mise's default npm installer (embedded aube) keeps each
# tool's dependency graph in a sidecar dir beside the lock (`.mise/locks/`), which a revision 2+ lock then requires:
# a third path. With npm, the lock records the version only.
_NPM: Doc = {("settings", "npm"): {"package_manager": "npm"}}

# ireru pins mise (`[bootstrap] mise`), and apply self-updates to the pin; mise's nag suggests an unpinned upgrade.
_SETTINGS: Mapping[str, TomlValue] = {"disable_update_warning": True}


def render_machine(c: Compiled, *, min_mise: str | None, selection_label: str) -> str:
    """`min_mise` None leaves out the hard version floor: the probe's temp fragment must be readable by a mise older
    than the pin, which apply is about to update."""
    doc: dict[tuple[str, ...], Mapping[str, TomlValue]] = {
        **({(): {"min_version": {"hard": min_mise}}} if min_mise else {}),
        ("settings",): _SETTINGS,
        **_NPM,
    }
    if c.tools:
        doc[("tools",)] = {k: _tool_value(d) for k, d in c.tools.items()}
    if c.packages:
        doc[("bootstrap", "packages")] = dict(c.packages)
    if c.plugins:
        doc[("bootstrap", "plugins")] = dict(c.plugins)
    extra = [
        f"{label}: " + ", ".join(items)
        for label, items in (
            ("native (ireru runs these, not mise)", [f"{n.kind}:{n.id}={_request_text(n.request)}" for n in c.native]),
            ("scripts", list(c.scripts)),
            ("dotfiles roots, in overlay order", [d.path for d in c.deploy]),
        )
        if items
    ]
    return dumps(doc, header="\n".join([GENERATED.format(sel=selection_label), *extra]))


def fragment(
    cat: Catalog,
    sel: Selection,
    host: Host,
    lock: HostLock,
    installed: Mapping[LockKey, Installed],
    mode: LockMode,
    unoffered: Unoffered,
    *,
    min_mise: str,
    plugins: Mapping[str, PluginDecl],
) -> str:
    """The machine fragment, end to end: `compile` prints it, the golden files hold it. `apply` and `status` take the
    same steps with a probe and a retry set (apply.py)."""
    desired = resolve(cat, sel, host)
    compiled = compile_machine(desired, host, requests_for(desired, host, lock, installed, mode, unoffered), plugins)
    return render_machine(compiled, min_mise=min_mise, selection_label=selection_label(sel))


def selection_label(sel: Selection) -> str:
    """`workstation +3d-printing, 1ff435`: the presets, the added groups and the machine code."""
    chosen = " ".join([*sel.presets, *(f"+{r.group}" for r in sel.add if isinstance(r, GroupRef))])
    return ", ".join(p for p in (chosen, sel.machine) if p)


def render_universe(u: Universe, *, min_mise: str) -> str:
    doc: Doc = {
        (): {"min_version": {"hard": min_mise}},
        ("settings",): {"lockfile_platforms": list(u.platforms), **_SETTINGS},
        **_NPM,
        ("tools",): {k: _tool_value(d, u.os[k]) for k, d in u.tools.items()},
    }
    return dumps(
        doc,
        header="GENERATED by `ireru lock`: every mise tool of every catalog item, for every OS family.\n"
        "Only `mise lock` reads this; the result is env/mise.lock.",
    )
