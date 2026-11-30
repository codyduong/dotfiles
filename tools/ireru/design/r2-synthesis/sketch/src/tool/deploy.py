"""Dotfile deploy: the checkout's trees into $HOME. Replaces the three copy loops (bootstrap.ps1, linux/bootstrap.sh,
termux/bootstrap.sh). ~70 lines when written.

Why own code instead of mise dotfile groups: groups landed 2026.10.3 and the mixed Windows/Linux layout is still being
designed upstream (Disc#15921, PR#15953/15954 open on 2026-11-20 [mise-capability section 6]). The compiler's other
mise surfaces are older. `Compiled.deploy` is the seam: an emitter for `[dotfile_groups]` can replace this module later
without touching the catalog (an item says "this tree, this target", not how).

Modes (host default, overridable per root with `mode =`):
  symlink-each  unix/Termux: each FILE is a symlink into the checkout, directories are real. Edits land in the repo.
  copy          Windows (symlinks need Developer Mode): files are copied; see `copy_policy`.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from .compile import DeployRoot
from .host import Host


@dataclass(frozen=True, slots=True)
class DeployReport:
    linked: int
    copied: int
    unchanged: int
    edited_here: tuple[Path, ...]  # copies whose target differs from both the repo file and the last deployed hash


def default_mode(host: Host) -> str:
    return "copy" if host.mise_os == "windows" else "symlink-each"


def deploy(roots: Sequence[DeployRoot], repo: Path, home: Path, host: Host, manifest: Path, *, dry_run: bool) -> DeployReport:
    """Roots apply in the given order; a later root overwrites an earlier one's file (platform over shared).

    copy_policy (Windows): overwrite when the target equals the last deployed hash (manifest) or the repo file;
    otherwise the file was edited on this machine: keep it, list it in `edited_here`, and let `status` say so.
    Nothing is captured back automatically: with symlinks the edit already IS the repo file; with copies the user
    copies it into the checkout (a deliberate act, like the commit that follows).
    Idempotent: a rerun changes nothing that already matches. A crash leaves a prefix of files deployed; rerun.
    """
    raise NotImplementedError
