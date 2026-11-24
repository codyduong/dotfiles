"""Dotfile deploy: the checkout's trees into $HOME, in overlay order. `Compiled.deploy` is the seam: an emitter for
mise dotfile groups could replace this module without touching the catalog.

  symlink-each  each FILE is a symlink into the checkout, directories are real. Edits land in the repo.
  copy          files are copied; a copy edited on this machine is kept and reported, never overwritten.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from .compile import DeployRoot


@dataclass(frozen=True, slots=True)
class DeployReport:
    linked: int
    copied: int
    unchanged: int
    edited_here: tuple[Path, ...]  # copies whose target differs from both the repo file and the last deployed hash


def deploy(roots: Sequence[DeployRoot], repo: Path, home: Path, manifest: Path, *, dry_run: bool) -> DeployReport:
    """Roots apply in order; a later root overwrites an earlier one's file (platform over shared).

    copy: overwrite when the target equals the last deployed hash (manifest) or the repo file; otherwise keep it and
    list it in `edited_here`. Nothing is captured back automatically. Idempotent: a rerun changes nothing that
    already matches, and a crash leaves a prefix of files deployed.
    """
    raise NotImplementedError
