"""Dotfile deploy: the checkout's trees into $HOME, in overlay order. `Compiled.deploy` is the seam: an emitter for
mise dotfile groups could replace this module without touching the catalog.

  symlink-each  each FILE is a symlink into the checkout, directories are real. Edits land in the repo.
  copy          files are copied; a copy edited on this machine is kept and reported, never overwritten.

The manifest (`deployed.json`) holds the hash of every file the last copy deploy left, so a later run can tell
"untouched since we wrote it" (safe to overwrite) from "edited here" (kept). Nothing is ever deleted: a file that
leaves the repo stays on the machine.
"""

from __future__ import annotations

import fnmatch
import hashlib
import json
import os
import shutil
import tempfile
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

from .compile import DeployRoot
from .loader import write_atomic
from .model import DeployMode


@dataclass(frozen=True, slots=True)
class DeployReport:
    linked: int
    copied: int
    unchanged: int
    edited_here: tuple[Path, ...]  # copies whose target differs from both the repo file and the last deployed hash
    # Kept as found: a real file whose bytes differ where symlink-each wants a link, or a directory where a file goes.
    blocked: tuple[Path, ...] = ()


_MANIFEST_VERSION = 1


def target_dir(root: DeployRoot, home: Path) -> Path:
    """`target` is `~`-relative (`~/AppData/Local`) or absolute; None is $HOME."""
    if root.target is None or root.target == "~":
        return home
    if root.target.startswith("~/"):
        return home / root.target[2:]
    if Path(root.target).is_absolute():
        return Path(root.target)
    raise ValueError(f"dotfiles:{root.path}: target `{root.target}` must start with `~/` or be absolute")


def _excluded(rel: PurePosixPath, patterns: Sequence[str]) -> bool:
    """A pattern matches the whole relative path or any one component, so `*.md` and `.git` work at any depth."""
    return any(fnmatch.fnmatchcase(str(rel), p) or any(fnmatch.fnmatchcase(part, p) for part in rel.parts) for p in patterns)


def plan(roots: Sequence[DeployRoot], repo: Path, home: Path) -> dict[Path, tuple[Path, DeployMode]]:
    """Target -> (source, mode). A later root's file replaces an earlier root's at the same target."""
    out: dict[Path, tuple[Path, DeployMode]] = {}
    for root in roots:
        src_root = repo / root.path
        if not src_root.is_dir():
            raise FileNotFoundError(f"dotfiles:{root.path}: {src_root} is not a directory in the checkout")
        dest = target_dir(root, home)
        for src in sorted(p for p in src_root.rglob("*") if p.is_file()):
            rel = PurePosixPath(src.relative_to(src_root).as_posix())
            if not _excluded(rel, root.exclude):
                out[dest.joinpath(*rel.parts)] = (src, root.mode)
    return out


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _load_manifest(path: Path) -> dict[str, str]:
    if not path.exists():
        return {}
    raw = json.loads(path.read_text(encoding="utf-8"))
    if raw.get("version") != _MANIFEST_VERSION:
        raise ValueError(f"{path}: deployed.json version {raw.get('version')!r} is not {_MANIFEST_VERSION}")
    return dict(raw["copied"])


def _copy_atomic(src: Path, dst: Path) -> None:
    """A crash leaves the old file or the new one, never half of one: a half file would read as `edited` forever."""
    fd, tmp = tempfile.mkstemp(dir=dst.parent, prefix=f".{dst.name}.", suffix=".tmp")
    os.close(fd)
    try:
        shutil.copy2(src, tmp)
        os.replace(tmp, dst)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def deploy(roots: Sequence[DeployRoot], repo: Path, home: Path, manifest: Path, *, dry_run: bool) -> DeployReport:
    """Roots apply in order; a later root overwrites an earlier one's file (platform over shared).

    copy: overwrite when the target equals the last deployed hash (manifest) or the repo file; otherwise keep it and
    list it in `edited_here`. Nothing is captured back automatically. Idempotent: a rerun changes nothing that
    already matches, and a run that fails part way still records every copy it made.
    """
    old = _load_manifest(manifest)
    new: dict[str, str] = {}
    linked = copied = unchanged = 0
    edited: list[Path] = []
    blocked: list[Path] = []
    try:
        for target, (src, mode) in plan(roots, repo.absolute(), home).items():
            key = str(target)
            if any(p.exists() and not p.is_dir() for p in target.parents) or (target.is_dir() and not target.is_symlink()):
                blocked.append(target)
                continue
            if target.exists() and os.path.samefile(target, src):
                # Already the repo file: our link, or a parent directory linked into the checkout. Replacing it
                # would delete the repo file. (Not readlink: Windows prefixes it with `\\?\`.)
                unchanged += 1
                continue
            if mode is DeployMode.SYMLINK_EACH:
                if not target.is_symlink() and target.exists() and target.read_bytes() != src.read_bytes():
                    blocked.append(target)
                    continue
                linked += 1  # missing, a link elsewhere, or a real file with the repo's bytes: nothing is lost
                if not dry_run:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.unlink(missing_ok=True)
                    target.symlink_to(src)
                continue
            want = _sha256(src)
            have = _sha256(target) if target.is_file() else None
            if have == want:
                unchanged += 1
                new[key] = want
            elif have is None or have == old.get(key):
                if not dry_run:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    _copy_atomic(src, target)
                copied += 1
                new[key] = want
            else:
                edited.append(target)
                if key in old:
                    new[key] = old[key]  # once the edit is undone, the next run sees our own copy and updates it
    except BaseException:
        if not dry_run:  # keep what this run copied, and every older entry it did not reach
            _write_manifest(manifest, {**old, **new})
        raise
    if not dry_run and new != old:
        _write_manifest(manifest, new)
    return DeployReport(linked, copied, unchanged, tuple(edited), tuple(blocked))


def _write_manifest(path: Path, copied: dict[str, str]) -> None:
    write_atomic(path, json.dumps({"version": _MANIFEST_VERSION, "copied": dict(sorted(copied.items()))}, indent=2) + "\n")


def summary(report: DeployReport, home: Path) -> list[str]:
    """What `apply` prints: the counts, then each kept path, `~`-relative where it can be."""

    def shown(p: Path) -> str:
        return "~/" + p.relative_to(home).as_posix() if p.is_relative_to(home) else str(p)

    lines = [f"dotfiles: {report.copied} copied, {report.linked} linked, {report.unchanged} unchanged"]
    lines += [f"  edited   {shown(p)}  (kept; copying it into the checkout is up to you)" for p in report.edited_here]
    lines += [f"  blocked  {shown(p)}  (kept; not a file this deploy may replace)" for p in report.blocked]
    return lines
