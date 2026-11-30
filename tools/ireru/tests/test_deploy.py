"""Dotfile deploy against temporary checkouts and homes. Nothing here touches the real home."""

from __future__ import annotations

import json
import os
from pathlib import Path

import pytest

from ireru import deploy as deploy_module
from ireru.compile import DeployRoot, compile_machine
from ireru.deploy import DeployReport, deploy, plan, summary
from ireru.host import Family, Host
from ireru.loader import load_catalog, load_ireru_config
from ireru.model import DeployMode, ItemId, ItemRef, Selection, resolve

REPO = Path(__file__).resolve().parents[3]

COPY = DeployMode.COPY
LINK = DeployMode.SYMLINK_EACH


def files(root: Path) -> dict[str, str]:
    return {p.relative_to(root).as_posix(): p.read_text(encoding="utf-8") for p in sorted(root.rglob("*")) if p.is_file()}


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    repo = tmp_path / "repo"
    for rel, text in {
        "shared/home/.gitconfig": "shared\n",
        "shared/home/.config/a.toml": "a\n",
        "win/home/.gitconfig": "windows\n",  # the later root wins
        "win/home/README.md": "excluded\n",
        "win/home/.config/notes/README.md": "excluded at depth too\n",
        "win/local/app/settings.json": "{}\n",
    }.items():
        (repo / rel).parent.mkdir(parents=True, exist_ok=True)
        (repo / rel).write_text(text, encoding="utf-8")
    return repo


def roots(mode: DeployMode) -> tuple[DeployRoot, ...]:
    return (
        DeployRoot("shared/home", None, (), mode),
        DeployRoot("win/home", None, ("*.md",), mode),
        DeployRoot("win/local", "~/AppData/Local", ("*.md",), mode),
    )


def run(repo: Path, home: Path, mode: DeployMode = COPY, *, dry_run: bool = False) -> DeployReport:
    return deploy(roots(mode), repo, home, home / ".config" / "ireru" / "deployed.json", dry_run=dry_run)


DEPLOYED = {
    ".config/a.toml": "a\n",
    ".gitconfig": "windows\n",
    "AppData/Local/app/settings.json": "{}\n",
}


def test_copy_overlays_roots_in_order_and_records_each_hash(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    assert run(repo, home) == DeployReport(linked=0, copied=3, unchanged=0, edited_here=())
    manifest = home / ".config" / "ireru" / "deployed.json"
    assert {k: v for k, v in files(home).items() if not k.startswith(".config/ireru")} == DEPLOYED
    recorded = json.loads(manifest.read_text(encoding="utf-8"))
    assert recorded["version"] == 1
    assert sorted(recorded["copied"]) == sorted(str(home / k) for k in DEPLOYED)
    before = manifest.read_bytes()
    assert run(repo, home) == DeployReport(linked=0, copied=0, unchanged=3, edited_here=())
    assert manifest.read_bytes() == before


def test_a_dry_run_writes_nothing(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    home.mkdir()
    assert run(repo, home, dry_run=True) == DeployReport(linked=0, copied=3, unchanged=0, edited_here=())
    assert list(home.iterdir()) == []


def test_an_edit_here_is_kept_and_a_repo_change_lands_on_an_untouched_copy(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    run(repo, home)
    (home / ".gitconfig").write_text("edited on this machine\n", encoding="utf-8")
    (repo / "win" / "home" / ".gitconfig").write_text("windows v2\n", encoding="utf-8")
    (repo / "shared" / "home" / ".config" / "a.toml").write_text("a v2\n", encoding="utf-8")
    report = run(repo, home)
    assert report == DeployReport(linked=0, copied=1, unchanged=1, edited_here=(home / ".gitconfig",))
    assert (home / ".gitconfig").read_text(encoding="utf-8") == "edited on this machine\n"
    assert (home / ".config" / "a.toml").read_text(encoding="utf-8") == "a v2\n"
    assert summary(report, home) == [
        "dotfiles: 1 copied, 0 linked, 1 unchanged",
        "  edited   ~/.gitconfig  (kept; copying it into the checkout is up to you)",
    ]
    (home / ".gitconfig").write_text("windows\n", encoding="utf-8")  # the edit undone: our last copy again
    assert run(repo, home) == DeployReport(linked=0, copied=1, unchanged=2, edited_here=())
    assert (home / ".gitconfig").read_text(encoding="utf-8") == "windows v2\n"


def test_a_first_deploy_adopts_equal_files_and_keeps_differing_ones(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    (home / ".config").mkdir(parents=True)
    (home / ".gitconfig").write_text("hand-written before ireru\n", encoding="utf-8")
    (home / ".config" / "a.toml").write_text("a\n", encoding="utf-8")
    assert run(repo, home) == DeployReport(linked=0, copied=1, unchanged=1, edited_here=(home / ".gitconfig",))
    assert (home / ".gitconfig").read_text(encoding="utf-8") == "hand-written before ireru\n"


def test_a_directory_where_a_file_goes_is_blocked(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    (home / ".gitconfig").mkdir(parents=True)
    report = run(repo, home)
    assert (report.copied, report.blocked) == (2, (home / ".gitconfig",))
    assert summary(report, home)[1] == "  blocked  ~/.gitconfig  (kept; not a file this deploy may replace)"


def test_a_target_must_be_home_relative_or_absolute(repo: Path, tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="target `AppData` must start with `~/` or be absolute"):
        plan((DeployRoot("win/local", "AppData", (), COPY),), repo, tmp_path)


def test_a_missing_root_names_the_catalog_path(repo: Path, tmp_path: Path) -> None:
    with pytest.raises(FileNotFoundError, match="dotfiles:linux/home: "):
        plan((DeployRoot("linux/home", None, (), COPY),), repo, tmp_path)


def _can_symlink(tmp_path: Path) -> bool:
    try:
        (tmp_path / "probe-link").symlink_to(tmp_path)
    except OSError:  # Windows without Developer Mode
        return False
    return True


def test_symlink_each_links_every_file_and_keeps_a_differing_real_file(repo: Path, tmp_path: Path) -> None:
    if not _can_symlink(tmp_path):
        pytest.skip("this account cannot create symlinks")
    home = tmp_path / "home"
    (home / ".config").mkdir(parents=True)
    (home / ".config" / "a.toml").write_text("a\n", encoding="utf-8")  # same bytes: replaced by a link
    (home / ".gitconfig").write_text("differs\n", encoding="utf-8")
    report = run(repo, home, LINK)
    assert report == DeployReport(linked=2, copied=0, unchanged=0, edited_here=(), blocked=(home / ".gitconfig",))
    assert (home / ".config" / "a.toml").is_symlink()
    assert os.path.samefile(home / ".config" / "a.toml", repo / "shared" / "home" / ".config" / "a.toml")
    assert (home / "AppData" / "Local" / "app").is_dir() and not (home / "AppData" / "Local" / "app").is_symlink()
    assert not (home / ".config" / "ireru" / "deployed.json").exists()
    (home / ".gitconfig").unlink()
    assert run(repo, home, LINK) == DeployReport(linked=1, copied=0, unchanged=2, edited_here=())
    assert os.path.samefile(home / ".gitconfig", repo / "win" / "home" / ".gitconfig")


def test_the_real_windows_dotfiles_item_deploys_into_an_empty_home(tmp_path: Path) -> None:
    """The real catalog and checkout, through compile: every root exists, nothing is blocked, `*.md` stays behind."""
    env = REPO / "env"
    cat = load_catalog(env, load_ireru_config(env))
    host = Host(Family.WINDOWS, None)
    desired = resolve(cat, Selection(None, (), (ItemRef(ItemId("dotfiles")),), (), None), host)
    compiled = compile_machine(desired, host, {}, {})
    assert {r.mode for r in compiled.deploy} == {COPY}
    home = tmp_path / "home"
    report = deploy(compiled.deploy, REPO, home, home / ".config" / "ireru" / "deployed.json", dry_run=True)
    planned = plan(compiled.deploy, REPO, home)
    assert (report.copied, report.edited_here, report.blocked) == (len(planned), (), ())
    assert home / ".gitconfig" in planned
    assert [src for src, _ in planned.values() if ".files" in src.parts and src.suffix == ".md"] == []
    assert not home.exists()


def test_a_parent_that_is_a_file_blocks_the_files_under_it(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    home.mkdir()
    (home / "AppData").write_text("a file, not a directory\n", encoding="utf-8")
    report = run(repo, home)
    assert (report.copied, report.blocked) == (2, (home / "AppData" / "Local" / "app" / "settings.json",))


def test_a_manifest_of_another_version_is_refused(repo: Path, tmp_path: Path) -> None:
    home = tmp_path / "home"
    manifest = home / ".config" / "ireru" / "deployed.json"
    manifest.parent.mkdir(parents=True)
    manifest.write_text('{"version": 2, "copied": {}}', encoding="utf-8")
    with pytest.raises(ValueError, match="deployed.json version 2 is not 1"):
        run(repo, home)


@pytest.mark.parametrize("mode", [COPY, LINK])
def test_a_home_directory_linked_into_the_checkout_leaves_the_repo_file_alone(
    repo: Path, tmp_path: Path, mode: DeployMode
) -> None:
    """`~/.config` linked by hand to the repo's `.config`: the target IS the source, and must not be replaced."""
    if not _can_symlink(tmp_path):
        pytest.skip("this account cannot create symlinks")
    home = tmp_path / "home"
    home.mkdir()
    (home / ".config").symlink_to(repo / "shared" / "home" / ".config", target_is_directory=True)
    root = (DeployRoot("shared/home", None, (), mode),)
    report = deploy(root, repo, home, tmp_path / "deployed.json", dry_run=False)
    assert (report.unchanged, report.linked + report.copied) == (1, 1)
    source = repo / "shared" / "home" / ".config" / "a.toml"
    assert not source.is_symlink() and source.read_text(encoding="utf-8") == "a\n"


def test_a_run_that_fails_part_way_records_the_copies_it_made(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    home = tmp_path / "home"
    real_copy = deploy_module._copy_atomic

    def copy_then_fail(src: Path, dst: Path) -> None:
        if dst.name == "settings.json":
            raise PermissionError(f"{dst} is locked by a running app")
        real_copy(src, dst)

    monkeypatch.setattr("ireru.deploy._copy_atomic", copy_then_fail)
    with pytest.raises(PermissionError):
        run(repo, home)
    recorded = json.loads((home / ".config" / "ireru" / "deployed.json").read_text(encoding="utf-8"))["copied"]
    assert sorted(recorded) == sorted(str(home / k) for k in (".config/a.toml", ".gitconfig"))
