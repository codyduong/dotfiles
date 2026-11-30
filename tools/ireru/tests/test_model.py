"""Catalog and selection validation, and the hand-install comparison."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from ireru.host import host_from
from ireru.identity import MachineCode
from ireru.kinds import Kind, Pin, PluginKind
from ireru.loader import load_catalog, load_selection, load_ireru_config
from ireru.model import (
    CatalogError,
    Found,
    GroupId,
    ItemId,
    ItemRef,
    PkgId,
    PluginDecl,
    PresetId,
    Selection,
    resolve,
    unmanaged,
)
from ireru.parse import parse_catalog, parse_selection

FIXTURES = Path(__file__).resolve().parent / "fixtures"
PLUGINS = {"foo": PluginDecl(PluginKind("foo"), "https://example.invalid/mise-foo#" + "0" * 40, Pin.ROLLING)}


def problems(group: dict[str, Any]) -> tuple[str, ...]:
    with pytest.raises(CatalogError) as e:
        parse_catalog({GroupId("cli"): group}, {}, PLUGINS)
    return e.value.problems


def test_catalog_errors_are_collected() -> None:
    assert problems(
        {
            "a": {"windws": "winget:X", "arch": {"use": "pacman:x", "version": "1"}},
            "b": {"any": "nope:thing"},
            "c": {"windows": {"use": "winget:Y", "lock": "sometimes"}},
            "d": {"windows": {"use": "winget:Z", "version": ["1", "2"]}},
            "e": {"any": {"use": "mise:ripgrep", "os": ["linux"]}},
            "f": {"windows": {"use": "script:x", "version": "1"}, "linux": {"use": "dotfiles:home", "version": "1"}},
            "g": {"any": {"use": "mise:jq", "lock": "ignore"}},
            "h": {"linux": {"use": "foo:bar", "version": "1"}, "macos": {"use": "foo:bar", "flavour": "x"}},
            "i": {"any": {"use": "dotfiles:home", "mode": "hardlink"}},
            "j": {"any": {"use": "mise:jq", "unoffered": "skip"}, "linux": {"use": "script:x", "unoffered": "latest"}},
            "k": {"windows": {"use": "winget:Z", "unoffered": "never"}},
        }
    ) == (
        "catalog/cli.toml [a]: unknown host tag `windws`",
        "catalog/cli.toml [a].arch: pacman keeps only the newest build: a `version` pin can never be honoured",
        'catalog/cli.toml [b].any: unknown kind "nope" (built in, or declared in ireru.toml [kinds])',
        "catalog/cli.toml [c].windows: `lock` is one of ['default', 'strict', 'ignore']",
        "catalog/cli.toml [d].windows: only a mise tool takes a list of versions",
        "catalog/cli.toml [e].any: mise sources do not take ['os']",
        "catalog/cli.toml [f].windows: script sources take no `version`",
        "catalog/cli.toml [f].linux: dotfiles sources take no `version`",
        "catalog/cli.toml [g].any: `lock` applies to host packages only",
        "catalog/cli.toml [h].linux: foo keeps only the newest build: a `version` pin can never be honoured",
        "catalog/cli.toml [h].macos: foo sources do not take ['flavour']",
        "catalog/cli.toml [i].any: `mode` is one of ['symlink-each', 'copy']",
        "catalog/cli.toml [j].any: `unoffered` applies to host packages only",
        "catalog/cli.toml [j].linux: `unoffered` applies to host packages only",
        "catalog/cli.toml [k].windows: `unoffered` is one of ['skip', 'latest']",
    )


def test_a_github_or_http_tool_needs_one_key_per_os() -> None:
    """Spike S1: `mise lock` gives such a tool one OS's asset on every platform. `linux` is one mise OS; `unix` is three."""
    assert problems(
        {
            "a": {"any": "mise:github:o/a", "windows": "mise:github:o/a-win"},
            "b": {"unix": {"use": "mise:http:b", "url": "https://example.invalid/b"}, "macos": False},
            "c": {"windows": "mise:github:o/c", "linux": "mise:github:o/c", "macos": "mise:github:o/c"},
            "d": {"any": "mise:ripgrep"},
        }
    ) == (
        "catalog/cli.toml [a].any: `github:o/a` would lock one asset for android, linux, macos; give it one key per OS",
        "catalog/cli.toml [b].unix: `http:b` would lock one asset for android, linux; give it one key per OS",
    )


def test_stale_selection_refs_are_warnings_ignored_and_kept() -> None:
    """The user: "Keep the entry in the file and ignore it until the package comes back.\""""
    cat = load_catalog(FIXTURES / "env", load_ireru_config(FIXTURES / "env"))
    raw = {"presets": ["workstation", "gamer"], "add": ["lazygit", "lazyvim", "group:nope"], "skip": ["zig", "zag"]}
    assert parse_selection(raw, MachineCode("1ff435"), cat) == (
        Selection(
            MachineCode("1ff435"),
            (PresetId("workstation"),),
            (ItemRef(ItemId("lazygit")),),
            (ItemRef(ItemId("zig")),),
            None,
            stale=(("presets", "gamer"), ("add", "lazyvim"), ("add", "group:nope"), ("skip", "zag")),
        ),
        (
            "selection presets: `gamer` is not in the catalog; ignored, kept",
            "selection add: `lazyvim` is not in the catalog; ignored, kept",
            "selection add: `group:nope` is not in the catalog; ignored, kept",
            "selection skip: `zag` is not in the catalog; ignored, kept",
        ),
    )


def test_a_malformed_selection_is_still_an_error() -> None:
    cat = load_catalog(FIXTURES / "env", load_ireru_config(FIXTURES / "env"))
    with pytest.raises(CatalogError) as e:
        parse_selection({"add": "lazygit", "skip": ["zag"], "lock_mode": "sometimes", "label": 1}, MachineCode("1ff435"), cat)
    assert e.value.problems == (
        "selection: `add` must be a list of strings",
        "selection lock_mode: one of ['new-installs', 'exact']",
        "selection: `label` must be a string",
    )


def test_unmanaged_is_what_this_selection_does_not_emit() -> None:
    env = FIXTURES / "env"
    cat = load_catalog(env, load_ireru_config(env))
    sel, _ = load_selection(FIXTURES / "state" / "selection.toml", MachineCode("1ff435"), cat)
    desired = resolve(cat, sel, host_from("Windows", {}, termux=False))
    found = (
        Found(Kind.MISE, PkgId("ripgrep")),  # emitted: managed
        Found(Kind.MISE, PkgId("terraform")),  # not in the catalog
        Found(Kind.WINGET, PkgId("git.git")),  # emitted as Git.Git; winget ids ignore case
        Found(Kind.WINGET, PkgId("Google.Chrome")),  # in the catalog, but this machine skips chrome
        Found(Kind.MISE, PkgId("zig")),  # in the catalog, skipped here
        Found(Kind.WINGET, PkgId("Valve.Steam")),  # in the catalog, group not selected here
    )
    assert unmanaged(desired, found) == (
        Found(Kind.MISE, PkgId("terraform")),
        Found(Kind.WINGET, PkgId("Google.Chrome")),
        Found(Kind.MISE, PkgId("zig")),
        Found(Kind.WINGET, PkgId("Valve.Steam")),
    )
