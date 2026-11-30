"""The user's files in and out: ireru.toml validation, host.lock, selection, seen, and the atomic writer."""

from __future__ import annotations

import contextlib
import os
import subprocess
import sys
import tomllib
import types
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

from ireru.loader import (
    load_catalog,
    load_host_lock,
    load_seen,
    load_selection,
    load_ireru_config,
    os_machine_id,
    parse_ireru_config,
    repo_root,
    selection_path,
    state_dir,
    write_atomic,
    write_host_lock,
    write_seen,
    write_selection,
)
from ireru.identity import MachineCode
from ireru.locks import HostLock, LockKey
from ireru.model import (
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
from ireru.tomlw import Doc, dumps

ENV = Path(__file__).resolve().parent / "fixtures" / "env"
CATALOG = load_catalog(ENV, load_ireru_config(ENV))


def test_tool_config_errors_are_collected() -> None:
    raw = {
        "bootstrap": {"mise": "2026.11.12"},
        "host_lock": {"mode": "loose", "unoffered": "sometimes"},
        "kinds": {"apt": {"plugin": "x"}, "foo": {"pin": "none"}},
    }
    with pytest.raises(CatalogError) as e:
        parse_ireru_config(raw)
    assert e.value.problems == (
        "ireru.toml: [bootstrap] uv must be a string",
        "ireru.toml: [lock] platforms must be a non-empty list of mise platforms",
        "ireru.toml: [host_lock] mode is one of ['new-installs', 'exact']",
        "ireru.toml: [host_lock] unoffered is one of ['skip', 'latest']",
        "ireru.toml: [kinds.apt] shadows the built-in kind `apt`",
        "ireru.toml: [kinds.foo] pin is one of ['immutable', 'prunable', 'release-bound', 'rolling']",
        'ireru.toml: [kinds.foo] needs `plugin = "<git url>#<sha>"`',
    )


def test_a_section_that_is_not_a_table_is_reported_once() -> None:
    with pytest.raises(CatalogError) as e:
        parse_ireru_config({"bootstrap": "x", "lock": {"platforms": ["linux-x64"]}, "host_lock": "x"})
    assert e.value.problems == (
        "ireru.toml: `bootstrap` must be a table",
        "ireru.toml: [bootstrap] mise must be a string",
        "ireru.toml: [bootstrap] uv must be a string",
        "ireru.toml: `host_lock` must be a table",
    )


def test_a_dropped_locked_version_skips_the_package_unless_tool_toml_says_latest() -> None:
    """The user's default: "Skip the package"."""
    raw = {"bootstrap": {"mise": "1", "uv": "1"}, "lock": {"platforms": ["linux-x64"]}}
    assert parse_ireru_config(raw).unoffered is Unoffered.SKIP
    assert parse_ireru_config({**raw, "host_lock": {"unoffered": "latest"}}).unoffered is Unoffered.LATEST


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
        machine=MachineCode("1ff435"),
        presets=(PresetId("workstation"),),
        add=(ItemRef(ItemId("lazygit")), GroupRef(GroupId("3d-printing"))),
        skip=(ItemRef(ItemId("zig")), ItemRef(ItemId("chrome"))),
        lock_mode=LockMode.EXACT,
        label="desktop",
    )
    path = tmp_path / "state" / "selection.toml"
    write_selection(path, sel)
    assert path.read_text(encoding="utf-8") == (
        "# Machine selection, rewritten whole by `ireru init`, `ireru use` and `ireru skip`: comments are not kept.\n"
        "\n"
        'add = ["group:3d-printing", "lazygit"]\n'
        'label = "desktop"\n'
        'lock_mode = "exact"\n'
        'presets = ["workstation"]\n'
        'skip = ["chrome", "zig"]\n'
    )
    assert load_selection(path, MachineCode("1ff435"), CATALOG) == (  # the code comes from machine.toml, never the file
        Selection(
            MachineCode("1ff435"),
            (PresetId("workstation"),),
            (GroupRef(GroupId("3d-printing")), ItemRef(ItemId("lazygit"))),
            (ItemRef(ItemId("chrome")), ItemRef(ItemId("zig"))),
            LockMode.EXACT,
            label="desktop",
        ),
        (),
    )


def test_a_rewrite_keeps_names_the_catalog_lacks(tmp_path: Path) -> None:
    path = tmp_path / "selection.toml"
    path.write_text(
        'presets = ["gone", "workstation"]\nadd = ["lazygit", "removed-tool"]\nskip = ["group:nope", "zig"]\n', encoding="utf-8"
    )
    sel, warnings = load_selection(path, None, CATALOG)
    assert len(warnings) == 3
    write_selection(path, sel)
    assert path.read_text(encoding="utf-8").splitlines()[2:] == [
        'add = ["lazygit", "removed-tool"]',
        'presets = ["gone", "workstation"]',
        'skip = ["group:nope", "zig"]',
    ]


def test_no_selection_file_selects_nothing(tmp_path: Path) -> None:
    assert load_selection(tmp_path / "selection.toml", MachineCode("1ff435"), CATALOG) == (Selection(MachineCode("1ff435"), (), (), (), None), ())
    assert load_selection(tmp_path / "selection.toml", None, CATALOG) == (Selection(None, (), (), (), None), ())  # before `init`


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
    assert selection_path(ENV, tmp_path, MachineCode("2f2ce4")) == ENV / "machines" / "2f2ce4.toml"
    assert selection_path(ENV, tmp_path, MachineCode("1ff435")) == tmp_path / "selection.toml"  # no file of its own
    assert selection_path(ENV, tmp_path, None) == tmp_path / "selection.toml"  # before `init`: no code yet


def test_the_linux_machine_id_falls_back_to_dbus_and_skips_uninitialized(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    etc, dbus = tmp_path / "etc-machine-id", tmp_path / "dbus-machine-id"
    monkeypatch.setattr(sys, "platform", "linux")
    monkeypatch.setattr("ireru.loader._LINUX_MACHINE_IDS", (etc, dbus))
    assert os_machine_id(termux=False) is None  # neither file
    dbus.write_text("fake-dbus-id\n", encoding="ascii")
    assert os_machine_id(termux=False) == "fake-dbus-id"
    etc.write_text("uninitialized\n", encoding="ascii")  # machine-id(5): early boot, not yet committed
    assert os_machine_id(termux=False) == "fake-dbus-id"
    etc.write_text("fake-etc-id\n", encoding="ascii")
    assert os_machine_id(termux=False) == "fake-etc-id"
    assert os_machine_id(termux=True) is None


def test_an_unreadable_linux_machine_id_is_skipped_like_a_missing_one(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    etc, dbus = tmp_path / "etc-machine-id", tmp_path / "dbus-machine-id"
    monkeypatch.setattr(sys, "platform", "linux")
    monkeypatch.setattr("ireru.loader._LINUX_MACHINE_IDS", (etc, dbus))
    etc.write_bytes(b"\xff\xfe\n")  # not ASCII
    assert os_machine_id(termux=False) is None
    etc.unlink()
    etc.mkdir()  # reading a directory fails with an OSError, as a permission error does
    dbus.write_text("fake-dbus-id\n", encoding="ascii")
    assert os_machine_id(termux=False) == "fake-dbus-id"


def test_the_macos_machine_id_is_the_ioreg_platform_uuid(monkeypatch: pytest.MonkeyPatch) -> None:
    calls: list[list[str]] = []
    ioreg = (
        '+-o J316sAP  <class IOPlatformExpertDevice, id 0x100000202, registered, matched, active, busy 0, retain 41>\n'
        '    {\n'
        '      "IOPlatformSerialNumber" = "FAKESERIAL1"\n'
        '      "IOPlatformUUID" = "00000000-FAKE-4000-8000-000000000001"\n'
        '    }\n'
    )

    def run(args: list[str], **kwargs: object) -> subprocess.CompletedProcess[str]:
        calls.append(args)
        return subprocess.CompletedProcess(args, 0, stdout=ioreg, stderr="")

    monkeypatch.setattr(sys, "platform", "darwin")
    monkeypatch.setattr(subprocess, "run", run)
    assert os_machine_id(termux=False) == "00000000-FAKE-4000-8000-000000000001"
    assert calls == [["ioreg", "-rd1", "-c", "IOPlatformExpertDevice"]]


def on_fake_windows(monkeypatch: pytest.MonkeyPatch, open_key: Callable[..., object]) -> None:
    """A fake winreg, so the read runs on every OS and never touches the real registry."""
    winreg = types.ModuleType("winreg")
    for name, value in {"HKEY_LOCAL_MACHINE": 0x80000002, "KEY_READ": 0x20019, "KEY_WOW64_64KEY": 0x0100}.items():
        setattr(winreg, name, value)
    setattr(winreg, "OpenKey", open_key)
    setattr(winreg, "QueryValueEx", lambda key, name: ("fake-machine-guid", 1) if (key, name) == ("key", "MachineGuid") else None)
    monkeypatch.setitem(sys.modules, "winreg", winreg)
    monkeypatch.setattr(sys, "platform", "win32")


def test_the_windows_machine_id_is_the_64_bit_machine_guid(monkeypatch: pytest.MonkeyPatch) -> None:
    opened: list[tuple[object, ...]] = []

    @contextlib.contextmanager
    def open_key(*args: object) -> Iterator[str]:
        opened.append(args)
        yield "key"

    on_fake_windows(monkeypatch, open_key)
    assert os_machine_id(termux=False) == "fake-machine-guid"
    assert opened == [(0x80000002, r"SOFTWARE\Microsoft\Cryptography", 0, 0x20019 | 0x0100)]


def test_a_machine_id_the_os_cannot_give_is_none(monkeypatch: pytest.MonkeyPatch) -> None:
    def fail(*args: object, **kwargs: object) -> None:
        raise FileNotFoundError("no such thing")

    on_fake_windows(monkeypatch, fail)  # no Cryptography key or MachineGuid value
    assert os_machine_id(termux=False) is None

    def exits_1(*args: object, **kwargs: object) -> None:
        raise subprocess.CalledProcessError(1, "ioreg")

    monkeypatch.setattr(sys, "platform", "darwin")
    for run in (fail, exits_1):  # no ioreg; ioreg fails
        monkeypatch.setattr(subprocess, "run", run)
        assert os_machine_id(termux=False) is None


def test_repo_root_order(tmp_path: Path) -> None:
    assert repo_root({"IRERU_HOME": "/srv/checkout"}, tmp_path) == Path("/srv/checkout")
    assert repo_root({}, tmp_path) == tmp_path / "dotfiles"
    state_dir(tmp_path).mkdir(parents=True)
    (state_dir(tmp_path) / "home").write_text("/home/me/src/dotfiles\n", encoding="utf-8")
    assert repo_root({}, tmp_path) == Path("/home/me/src/dotfiles")
    assert state_dir(tmp_path) == tmp_path / ".config" / "ireru"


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


@pytest.mark.parametrize("char", [chr(c) for c in (*range(0x20), 0x7F)], ids=lambda c: f"U+{ord(c):04X}")
def test_toml_roundtrip_of_control_characters(char: str) -> None:
    doc: Doc = {(): {f"k{char}": f"a{char}b"}}
    assert tomllib.loads(dumps(doc)) == {f"k{char}": f"a{char}b"}


def test_a_label_with_a_control_character_loads_again(tmp_path: Path) -> None:
    path = tmp_path / "selection.toml"
    write_selection(path, Selection(None, (), (), (), None, label="\u007f"))
    assert load_selection(path, None, CATALOG)[0].label == "\u007f"


def test_an_old_machine_key_in_a_selection_file_is_ignored(tmp_path: Path) -> None:
    path = tmp_path / "selection.toml"
    path.write_text('machine = "laptop"\npresets = ["workstation"]\n', encoding="utf-8")
    assert load_selection(path, None, CATALOG) == (Selection(None, (PresetId("workstation"),), (), (), None), ())
    assert load_selection(path, MachineCode("1ff435"), CATALOG)[0].machine == "1ff435"
