"""Catalog registries: someone else's catalog, pinned by commit, namespaced, data-only unless you allow more.

A registry has the layout of env/ and is checked out at a full SHA under ~/.cache/ireru/registries/<name>/<sha>. Its
items appear as `<registry>/<item>`, so one can never shadow your own. `allow` in your env/ireru.toml gates what it may
bring beyond data: "scripts" (`script:` sources) and "plugins" (`[kinds.*]`), both of which run as you. The pinned
rev is the trust boundary.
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
