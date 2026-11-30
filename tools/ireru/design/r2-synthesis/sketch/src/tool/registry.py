"""Catalog registries: someone else's catalog, pinned by commit, namespaced, data-only unless you allow more.

A registry is a git repo with the same layout as env/ (catalog/*.toml, presets.toml, scripts/). It is fetched with the
`git` CLI at a full SHA into ~/.cache/tool/registries/<name>/<sha> (no network code here). Its items appear as
`<registry>/<item>`, so a registry can never shadow your own item, and `skip = ["community/foo"]` is unambiguous.
They go through the same selection, `seen` and offer as your own.

What a registry may bring is gated by `allow` in YOUR tracked env/tool.toml:
  (nothing)   catalog data: sources of mise and host kinds
  "scripts"   `script:` sources (they run as you)
  "plugins"   `[kinds.*]` declarations (mise plugins run as you; Lua is not a sandbox [D:plugins.md:247-302])
`registry update` shows `git diff --stat` between the pinned and the new SHA and refuses to move the pin when allowed
code changed without `--accept-code`. The rev is the trust boundary, and it is a line in your tracked file.
"""

from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path

from .loader import RegistryDecl
from .model import Catalog


class RegistryError(Exception):
    pass


def sync(registries: Mapping[str, RegistryDecl], cache: Path) -> Mapping[str, Path]:
    """Ensure each registry's pinned SHA is checked out under cache; return name -> checkout dir. Idempotent."""
    raise NotImplementedError("git clone --filter=blob:none, git checkout <rev>; verify `git rev-parse HEAD == rev`")


def merge(base: Catalog, name: str, theirs: Catalog, allow: frozenset[str]) -> Catalog:
    """Namespace their items and groups as `name/...`, reject disallowed kinds (script without "scripts", plugin kinds
    without "plugins"), then union. The only function that may see two catalogs."""
    raise NotImplementedError
