"""The universe covers every detectable host; the machine fragment resolves what the catalog left to the host."""

from __future__ import annotations

from ireru.compile import DeployRoot, compile_machine, compile_universe, render_universe
from ireru.host import host_from, universe_hosts
from ireru.identity import MachineCode
from ireru.locks import Latest, LockKey, Request, Withheld
from ireru.model import DeployMode, GroupId, ItemId, ItemRef, Selection, Tool, resolve
from ireru.parse import parse_catalog

CATALOG = parse_catalog(
    {
        GroupId("cli"): {
            "rg": {"any": "mise:ripgrep", "termux": "pkg:ripgrep"},
            "debian-only": {"ubuntu": False, "debian": "mise:debtool"},  # only plain Debian reaches it
            "other-linux": {"ubuntu": False, "debian": False, "fedora": False, "arch": False, "linux": "mise:alptool"},
            "termux-only": {"termux": "mise:droidtool"},
            "dots": {"any": ["dotfiles:shared/home", {"use": "dotfiles:extra", "mode": "copy", "exclude": ["*.md"]}]},
        }
    },
    {},
    {},
)

# os-release shapes a real machine reports, one or more per family.
DETECTABLE = [
    ("Windows", {}, False),
    ("Darwin", {}, False),
    ("Linux", {"ID": "ubuntu", "VERSION_ID": "24.04"}, False),
    ("Linux", {"ID": "debian", "VERSION_CODENAME": "trixie"}, False),
    ("Linux", {"ID": "fedora", "VERSION_ID": "41"}, False),
    ("Linux", {"ID": "arch"}, False),
    ("Linux", {"ID": "alpine", "VERSION_ID": "3.21.0"}, False),
    ("Linux", {"ID": "opensuse-tumbleweed", "ID_LIKE": "opensuse suse"}, False),
    ("Linux", {}, True),
]


def test_every_tool_a_detectable_host_reaches_is_in_the_universe() -> None:
    universe = compile_universe(CATALOG, universe_hosts(), ["linux-x64"])
    reached = {
        (src.id, host.family)
        for system, osr, termux in DETECTABLE
        for host in [host_from(system, osr, termux=termux)]
        for item in CATALOG.items.values()
        for src in item.sources_for(host)
        if isinstance(src, Tool)
    }
    assert {tool for tool, _ in reached} == {"ripgrep", "debtool", "alptool", "droidtool"} == set(universe.tools)
    assert universe.os == {
        "ripgrep": ("linux", "macos", "windows"),
        "debtool": ("linux",),
        "alptool": ("linux",),
        "droidtool": ("android",),
    }
    assert render_universe(universe, min_mise="1").splitlines()[-4:] == [
        'alptool = { version = "latest", os = ["linux"] }',
        'debtool = { version = "latest", os = ["linux"] }',
        'droidtool = { version = "latest", os = ["android"] }',
        'ripgrep = { version = "latest", os = ["linux", "macos", "windows"] }',
    ]


def test_deploy_mode_defaults_by_host() -> None:
    sel = Selection(MachineCode("1ff435"), (), (ItemRef(ItemId("dots")),), (), None)
    for system, osr, default in (("Windows", {}, DeployMode.COPY), ("Linux", {"ID": "debian"}, DeployMode.SYMLINK_EACH)):
        host = host_from(system, osr, termux=False)
        assert compile_machine(resolve(CATALOG, sel, host), host, {}, {}).deploy == (
            DeployRoot("shared/home", None, (), default),
            DeployRoot("extra", None, ("*.md",), DeployMode.COPY),
        )


def test_detectable_list_spans_every_family() -> None:
    families = {host_from(s, o, termux=t).family for s, o, t in DETECTABLE}
    assert families == {h.family for h in universe_hosts()}


def test_a_withheld_package_is_not_emitted() -> None:
    cat = parse_catalog(
        {GroupId("a"): {"git": {"windows": "winget:Git.Git"}, "fzf": {"windows": "psgallery:PSFzf"}, "jq": {"windows": "winget:jqlang.jq"}}},
        {},
        {},
    )
    sel = Selection(MachineCode("1ff435"), (), (ItemRef(ItemId("git")), ItemRef(ItemId("fzf")), ItemRef(ItemId("jq"))), (), None)
    windows = host_from("Windows", {}, termux=False)
    requests: dict[LockKey, Request] = {
        LockKey("winget:Git.Git"): Withheld("2.53.0"),
        LockKey("psgallery:PSFzf"): Withheld("2.5.22"),
        LockKey("winget:jqlang.jq"): Latest("no-entry"),
    }
    compiled = compile_machine(resolve(cat, sel, windows), windows, requests, {})
    assert (compiled.packages, compiled.native) == ({"winget:jqlang.jq": "latest"}, ())
