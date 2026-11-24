"""The user's files in and out: tool.toml validation, host.lock, selection, seen, and the atomic writer."""

from __future__ import annotations

import os
import sys
import tomllib
from pathlib import Path

import pytest

from tool.loader import (
    load_catalog,
    load_host_lock,
    load_seen,
    load_selection,
    load_tool_config,
    parse_tool_config,
    repo_root,
    selection_path,
    state_dir,
    write_atomic,
    write_host_lock,
    write_seen,
    write_selection,
)
from tool.identity import MachineName
from tool.locks import HostLock, LockKey
from tool.model import (
    CatalogError,
    GroupId,
    GroupRef,
    ItemId,
    ItemRef,
    LockMode,
    PresetId,
    Seen,
    Selection,
    Unoffered,
)
from tool.tomlw import Doc, dumps

ENV = Path(__file__).resolve().parent / "fixtures" / "env"
CATALOG = load_catalog(ENV, load_tool_config(ENV))


def test_tool_config_errors_are_collected() -> None:
    raw = {
        "bootstrap": {"mise": "2026.11.12"},
        "host_lock": {"mode": "loose", "unoffered": "sometimes"},
        "kinds": {"apt": {"plugin": "x"}, "foo": {"pin": "none"}},
    }
    with pytest.raises(CatalogError) as e:
        parse_tool_config(raw)
    assert e.value.problems == (
        "tool.toml: [bootstrap] uv must be a string",
        "tool.toml: [lock] platforms must be a non-empty list of mise platforms",
        "tool.toml: [host_lock] mode is one of ['new-installs', 'exact']",
        "tool.toml: [host_lock] unoffered is one of ['skip', 'latest']",
        "tool.toml: [kinds.apt] shadows the built-in kind `apt`",
        "tool.toml: [kinds.foo] pin is one of ['immutable', 'prunable', 'release-bound', 'rolling']",
        'tool.toml: [kinds.foo] needs `plugin = "<git url>#<sha>"`',
    )


def test_a_dropped_locked_version_skips_the_package_unless_tool_toml_says_latest() -> None:
    """The user's default: "Skip the package"."""
    raw = {"bootstrap": {"mise": "1", "uv": "1"}, "lock": {"platforms": ["linux-x64"]}}
    assert parse_tool_config(raw).unoffered is Unoffered.SKIP
    assert parse_tool_config({**raw, "host_lock": {"unoffered": "latest"}}).unoffered is Unoffered.LATEST


def test_missing_host_lock_is_empty() -> None:
    assert load_host_lock(ENV / "no-such.lock") == HostLock({})


def test_unknown_host_lock_format_is_refused(tmp_path: Path) -> None:
    (tmp_path / "host.lock").write_text('version = 2\n[accepted]\n"winget:X" = "1"\n', encoding="utf-8")
    with pytest.raises(ValueError, match="version 2 is not 1"):
        load_host_lock(tmp_path / "host.lock")


def test_host_lock_write_reproduces_the_fixture_byte_for_byte(tmp_path: Path) -> None:
    lock = load_host_lock(ENV / "host.lock")
    assert lock.accepted[LockKey("apt:git@ubuntu-24.04")] == "1:2.43.0-1ubuntu7.1"
    write_host_lock(tmp_path / "host.lock", lock, CATALOG)
    assert (tmp_path / "host.lock").read_bytes() == (ENV / "host.lock").read_bytes()
    assert [p.name for p in tmp_path.iterdir()] == ["host.lock"]  # no temp file left behind


def test_every_host_lock_write_prunes(tmp_path: Path) -> None:
    lock = HostLock({LockKey("winget:Git.Git"): "2.53.0", LockKey("winget:Old.Gone"): "1.0"})
    write_host_lock(tmp_path / "host.lock", lock, CATALOG)
    assert (tmp_path / "host.lock").read_text(encoding="utf-8").splitlines()[-2:] == [
        "[accepted]",
        '"winget:Git.Git" = "2.53.0"',
    ]


def test_selection_round_trips_with_sorted_lists(tmp_path: Path) -> None:
    sel = Selection(
        machine="laptop",
        presets=(PresetId("workstation"),),
        add=(ItemRef(ItemId("lazygit")), GroupRef(GroupId("3d-printing"))),
        skip=(ItemRef(ItemId("zig")), ItemRef(ItemId("chrome"))),
        lock_mode=LockMode.EXACT,
    )
    path = tmp_path / "state" / "selection.toml"
    write_selection(path, sel)
    assert path.read_text(encoding="utf-8") == (
        "# Machine selection, rewritten whole by `tool init`, `tool use` and `tool skip`: comments are not kept.\n"
        "\n"
        'add = ["group:3d-printing", "lazygit"]\n'
        'lock_mode = "exact"\n'
        'machine = "laptop"\n'
        'presets = ["workstation"]\n'
        'skip = ["chrome", "zig"]\n'
    )
    assert load_selection(path, "unused", CATALOG) == (
        Selection(
            "laptop",
            (PresetId("workstation"),),
            (GroupRef(GroupId("3d-printing")), ItemRef(ItemId("lazygit"))),
            (ItemRef(ItemId("chrome")), ItemRef(ItemId("zig"))),
            LockMode.EXACT,
        ),
        (),
    )


def test_no_selection_file_selects_nothing(tmp_path: Path) -> None:
    assert load_selection(tmp_path / "selection.toml", "laptop", CATALOG) == (Selection("laptop", (), (), (), None), ())


def test_seen_rewrite_replaces_and_leaves_no_temp_file(tmp_path: Path) -> None:
    path = tmp_path / "seen.toml"
    write_seen(path, Seen(frozenset({ItemId("steam")})))
    write_seen(path, Seen(frozenset({ItemId("steam"), ItemId("cura")})))
    assert load_seen(path) == Seen(frozenset({ItemId("steam"), ItemId("cura")}))
    assert 'offered = ["cura", "steam"]' in path.read_text(encoding="utf-8")
    assert [p.name for p in tmp_path.iterdir()] == ["seen.toml"]


@pytest.mark.skipif(sys.platform == "win32", reason="POSIX permission bits")
def test_write_atomic_keeps_the_file_mode(tmp_path: Path) -> None:
    kept, new = tmp_path / "kept.toml", tmp_path / "new.toml"
    kept.write_text("x = 1\n", encoding="utf-8")
    os.chmod(kept, 0o600)
    write_atomic(kept, "x = 2\n")
    write_atomic(new, "x = 2\n")
    assert (kept.stat().st_mode & 0o777, new.stat().st_mode & 0o777) == (0o600, 0o644)


def test_tracked_machine_file_wins_over_local_selection(tmp_path: Path) -> None:
    assert selection_path(ENV, tmp_path, MachineName("desktop")) == ENV / "machines" / "desktop.toml"
    assert selection_path(ENV, tmp_path, MachineName("laptop")) == tmp_path / "selection.toml"
    assert selection_path(ENV, tmp_path, None) == tmp_path / "selection.toml"  # before `init`: no name yet


def test_repo_root_order(tmp_path: Path) -> None:
    assert repo_root({"TOOL_HOME": "/srv/checkout"}, tmp_path) == Path("/srv/checkout")
    assert repo_root({}, tmp_path) == tmp_path / "dotfiles"
    state_dir(tmp_path).mkdir(parents=True)
    (state_dir(tmp_path) / "home").write_text("/home/me/src/dotfiles\n", encoding="utf-8")
    assert repo_root({}, tmp_path) == Path("/home/me/src/dotfiles")
    assert state_dir(tmp_path) == tmp_path / ".config" / "tool"


def test_toml_roundtrip() -> None:
    doc: Doc = {
        (): {"min_version": {"hard": "1"}, "n": 3, "on": True},
        ("tools",): {"a b": {"version": ("8", "9"), "os": ["windows"]}, "x": "latest", 'q"uote': "line\nbreak"},
    }
    assert tomllib.loads(dumps(doc)) == {
        "min_version": {"hard": "1"},
        "n": 3,
        "on": True,
        "tools": {"a b": {"version": ["8", "9"], "os": ["windows"]}, "x": "latest", 'q"uote': "line\nbreak"},
    }
