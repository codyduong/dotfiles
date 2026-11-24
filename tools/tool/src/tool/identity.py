"""Machine identity: `<name>-<6 hex>`. Pure: the OS machine ID is an argument, read by loader.os_machine_id.

The name is the user's choice at `tool init`. The hex is a keyed hash of the OS machine ID, so two machines given one
name still differ, and the raw ID, which machine-id(5) calls confidential, never reaches a file.
"""

from __future__ import annotations

import hashlib
import hmac
import re
from dataclasses import dataclass
from typing import Final, NewType

MachineName = NewType("MachineName", str)  # names env/machines/<name>.toml

# Never change it: every recorded identity derives from it.
_KEY: Final = b"tool/machine-identity/v1"
_NAME: Final = re.compile(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?")  # a lowercase hostname label: a safe file name everywhere
_TAG: Final = re.compile(r"[0-9a-f]{6}")


@dataclass(frozen=True, slots=True)
class Identity:
    name: MachineName
    tag: str  # the first 6 hex characters of HMAC-SHA256(_KEY, machine ID)

    @property
    def text(self) -> str:
        return f"{self.name}-{self.tag}"


def parse_name(text: str) -> MachineName:
    if not _NAME.fullmatch(text):
        raise ValueError(f"`{text}` is not a machine name: use lowercase letters, digits and inner hyphens")
    return MachineName(text)


def parse_identity(text: str) -> Identity:
    name, _, tag = text.rpartition("-")
    if not _TAG.fullmatch(tag):
        raise ValueError(f"`{text}` is not `<name>-<6 hex>`")
    return Identity(parse_name(name), tag)


def derive(name: MachineName, machine_id: str) -> Identity:
    return Identity(name, hmac.new(_KEY, machine_id.encode("utf-8"), hashlib.sha256).hexdigest()[:6])


def name_conflict(here: Identity, recorded: str | None, *, reclaim: bool) -> str | None:
    """Why this machine may not take the name, or None. `recorded` is the `machine` that env/machines/<name>.toml
    records, if the file exists and says one."""
    if recorded is None or recorded == here.text or reclaim:
        return None
    return (
        f"env/machines/{here.name}.toml belongs to {recorded}, and this machine is {here.text}.\n"
        "Pick another name: `tool init <name>`.\n"
        f"If this is the same machine after a reinstall, reclaim the name: `tool init {here.name} --reclaim`."
    )
