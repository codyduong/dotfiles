"""The interactive verbs, `init`, `use`, `skip` and `offer`, on a terminal and off one. The checkout is the fixtures;
everything written lands in a temporary home. The host is pinned to Windows so the add-ons do not depend on the OS
running the tests."""

from __future__ import annotations

import io
import os
import shutil
import tomllib
from dataclasses import replace
from pathlib import Path

import pytest

from ireru import select as verbs
from ireru.apply import Context, Exit, load_context
from ireru.host import Family, Host
from ireru.parse import ref_text

FIXTURES = Path(__file__).resolve().parent / "fixtures"
SELECTION_HEADER = (
    "# Machine selection, rewritten whole by `ireru init`, `ireru use` and `ireru skip`: comments are not kept.\n\n"
)


@pytest.fixture
def home(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("IRERU_HOME", str(FIXTURES))
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    monkeypatch.setattr("ireru.select.os_machine_id", lambda *, termux: "fake-machine-id-laptop")
    monkeypatch.setattr("sys.stdin", io.StringIO())  # not a terminal unless a test types
    return home


@pytest.fixture
def laptop(home: Path) -> Path:
    state = home / ".config" / "ireru"
    state.mkdir(parents=True)
    (state / "machine.toml").write_text('code = "1ff435"\n', encoding="utf-8")
    shutil.copy(FIXTURES / "state" / "selection.toml", state / "selection.toml")
    shutil.copy(FIXTURES / "state" / "seen.toml", state / "seen.toml")
    return home


def context(*, read_code: bool = True) -> Context:
    return replace(load_context(read_code=read_code), host=Host(Family.WINDOWS, None))


def typing(monkeypatch: pytest.MonkeyPatch, *lines: str) -> None:
    """A person at a terminal: `input()` reads these lines from stdin."""
    monkeypatch.setattr("ireru.session.interactive", lambda: True)
    monkeypatch.setattr("sys.stdin", io.StringIO("".join(f"{line}\n" for line in lines)))


def state(home: Path, name: str) -> str:
    return (home / ".config" / "ireru" / name).read_text(encoding="utf-8")


def offered(home: Path) -> set[str]:
    return set(tomllib.loads(state(home, "seen.toml"))["offered"])


def test_init_on_a_terminal_picks_presets_and_add_ons(
    home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    typing(monkeypatch, "laptop", "workstation", "3d-printing")
    assert verbs.init(context(read_code=False)) is Exit.OK
    assert capsys.readouterr().out == (
        "this machine is 1ff435\n"
        "Host: windows (tags: windows any)\n"
        "Presets:  base (dotfiles core shell cli)\n"
        "          dev (+dev cloud editors containers)\n"
        "          workstation (+desktop)\n"
        "          personal (+gaming creative)\n"
        "Presets [base]:   not one of these: laptop\n"
        "Presets [base]: Add-ons:  3d-printing (Slicers)\n"
        "          debloat (Strip inbox and consumer AppX apps (not undoable). Opt-in per machine; in no preset.)\n"
        "Add [none]: wrote ~/.config/ireru/selection.toml   (this machine only; offered items are recorded in seen.toml)\n"
    )
    assert state(home, "selection.toml") == SELECTION_HEADER + (
        'add = ["group:3d-printing"]\npresets = ["workstation"]\nskip = []\n'
    )
    seen = offered(home)
    assert {"lazygit", "orcaslicer", "debloat-appx", "dotfiles"} <= seen
    assert "tmux" not in seen  # nothing for Windows: never offered here, so not recorded either


def test_rerunning_init_offers_the_current_choice_and_keeps_other_adds(
    laptop: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    typing(monkeypatch, "", "none")
    assert verbs.init(context(read_code=False)) is Exit.OK
    out = capsys.readouterr().out
    assert "Presets [workstation]: " in out and "Add [3d-printing]: " in out
    assert state(laptop, "selection.toml") == SELECTION_HEADER + (
        'add = ["lazygit"]\npresets = ["workstation"]\nskip = ["chrome", "zig"]\n'
    )


def test_init_off_a_terminal_takes_the_first_preset_then_keeps_the_file(
    home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    with open(os.devnull, encoding="utf-8") as null:  # Windows calls NUL a tty: the console check must see through it
        monkeypatch.setattr("sys.stdin", null)
        assert verbs.init(context(read_code=False)) is Exit.OK
    monkeypatch.setattr("sys.stdin", io.StringIO())
    assert capsys.readouterr().out.splitlines()[2:] == [
        "not a terminal: picked preset `base`, the first in env/presets.toml (rerun `ireru init` in a terminal to choose)",
        "wrote ~/.config/ireru/selection.toml   (this machine only; offered items are recorded in seen.toml)",
    ]
    written = state(home, "selection.toml")
    assert written == SELECTION_HEADER + 'add = []\npresets = ["base"]\nskip = []\n'
    assert verbs.init(context(read_code=False)) is Exit.OK
    assert capsys.readouterr().out.splitlines()[2] == "not a terminal: kept ~/.config/ireru/selection.toml"
    assert state(home, "selection.toml") == written


def test_use_selects_lifts_a_skip_and_records_the_offer(laptop: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert verbs.use(context(), ["zig", "group:creative", "zig"]) is Exit.OK
    assert capsys.readouterr().out == "use zig group:creative zig: wrote ~/.config/ireru/selection.toml\n`ireru apply` installs it\n"
    assert state(laptop, "selection.toml") == SELECTION_HEADER + (
        'add = ["group:3d-printing", "group:creative", "lazygit", "zig"]\npresets = ["workstation"]\nskip = ["chrome"]\n'
    )
    assert offered(laptop) == {"steam", "orcaslicer", "cura", "debloat-appx", "zig", "obs", "krita", "darktable"}
    assert verbs.offer(context()) is Exit.OK
    assert capsys.readouterr().out == "nothing new to offer\n"


def test_use_on_a_terminal_applies_when_asked(
    laptop: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    applied: list[Context] = []

    def fake_apply(ctx: Context, mise: object, managers: object, *, dry_run: bool = False, ask: bool = True) -> Exit:
        assert not ask, "use has asked already"
        applied.append(ctx)
        return Exit.OK

    monkeypatch.setattr("ireru.select.open_mise", lambda ctx: None)
    monkeypatch.setattr("ireru.select.apply", fake_apply)
    typing(monkeypatch, "y")
    assert verbs.use(context(), ["krita"]) is Exit.OK
    assert capsys.readouterr().out == "use krita: wrote ~/.config/ireru/selection.toml\nApply now? [y/N] "
    assert [sorted(map(ref_text, c.selection.add)) for c in applied] == [["group:3d-printing", "krita", "lazygit"]]


def test_an_unknown_name_writes_nothing_and_says_where_items_live(
    laptop: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    before = state(laptop, "selection.toml")
    assert verbs.use(context(), ["nope", "group:nada", "lazygit"]) is Exit.ERROR
    assert capsys.readouterr().err == (
        "error: `nope` is not in the catalog: add it to a file in env/catalog/, then run `ireru lock`\n"
        "error: no group `nada`: groups are the files in env/catalog/\n"
    )
    assert state(laptop, "selection.toml") == before


def test_use_says_when_a_skipped_group_still_wins(laptop: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert verbs.skip(context(), ["group:cli"]) is Exit.OK
    capsys.readouterr()
    assert verbs.use(context(), ["fd"]) is Exit.OK
    assert capsys.readouterr().out == (
        "use fd: wrote ~/.config/ireru/selection.toml\n"
        "warning: fd stays skipped by `group:cli` in skip; remove that entry to install it\n"
        "`ireru apply` installs it\n"
    )


def test_skip_removes_the_add_and_never_uninstalls(laptop: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert verbs.skip(context(), ["lazygit", "obs"]) is Exit.OK
    assert capsys.readouterr().out == (
        "skip lazygit obs: wrote ~/.config/ireru/selection.toml. Nothing installed is removed.\n"
    )
    assert state(laptop, "selection.toml") == SELECTION_HEADER + (
        'add = ["group:3d-printing"]\npresets = ["workstation"]\nskip = ["chrome", "lazygit", "obs", "zig"]\n'
    )
    assert "obs" in offered(laptop)


def test_offer_off_a_terminal_lists_and_records_nothing(laptop: Path, capsys: pytest.CaptureFixture[str]) -> None:
    assert verbs.offer(context()) is Exit.OK
    assert capsys.readouterr().out == (
        "not decided on this machine (`ireru use <id>` or `ireru skip <id>`):\n"
        "  obs (creative)\n  krita (creative)\n  darktable (creative)\n"
    )
    assert offered(laptop) == {"steam", "orcaslicer", "cura", "debloat-appx"}


def test_ending_input_answers_no_to_every_prompt(
    laptop: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    typing(monkeypatch)
    assert verbs.use(context(), ["krita"]) is Exit.OK
    assert capsys.readouterr().out.endswith("Apply now? [y/N] \n`ireru apply` installs it\n")
    chosen = state(laptop, "selection.toml")
    typing(monkeypatch)
    assert verbs.offer(context()) is Exit.OK
    prompt = "  (a)dd / (n)ot now / (s)kip forever [n]: \n"
    assert capsys.readouterr().out == f"obs (creative)\n{prompt}darktable (creative)\n{prompt}"
    assert state(laptop, "selection.toml") == chosen


def test_ending_input_at_init_keeps_the_defaults(home: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    typing(monkeypatch)
    assert verbs.init(context(read_code=False)) is Exit.OK
    assert "Presets [base]: \n" in capsys.readouterr().out
    assert state(home, "selection.toml") == SELECTION_HEADER + 'add = []\npresets = ["base"]\nskip = []\n'


def test_offer_on_a_terminal_asks_once_per_item(
    laptop: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    typing(monkeypatch, "a", "maybe", "", "s")
    assert verbs.offer(context()) is Exit.OK
    prompt = "  (a)dd / (n)ot now / (s)kip forever [n]: "
    assert capsys.readouterr().out == (
        f"obs (creative)\n{prompt}krita (creative)\n{prompt}{prompt}darktable (creative)\n{prompt}"
        "wrote ~/.config/ireru/selection.toml\n`ireru apply` installs obs\n"
    )
    assert state(laptop, "selection.toml") == SELECTION_HEADER + (
        'add = ["group:3d-printing", "lazygit", "obs"]\npresets = ["workstation"]\nskip = ["chrome", "darktable", "zig"]\n'
    )
    assert offered(laptop) == {"steam", "orcaslicer", "cura", "debloat-appx", "obs", "krita", "darktable"}
    assert verbs.offer(context()) is Exit.OK
    assert capsys.readouterr().out == "nothing new to offer\n"
