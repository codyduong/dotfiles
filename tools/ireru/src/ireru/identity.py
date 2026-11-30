"""Machine identity: a 6-hex code. Pure: the OS machine ID is an argument, read by loader.os_machine_id.

The code is a keyed hash of the OS machine ID, so the raw ID, which machine-id(5) calls confidential, never reaches a
file. Where the OS has no ID, `ireru init` stores a random code instead. The stored code always wins.
"""

from __future__ import annotations

import hashlib
import hmac
import re
from typing import Final, NewType

MachineCode = NewType("MachineCode", str)  # 6 lowercase hex characters; env/machines/<code>.toml is its tracked file

# Never change it: every stored code derives from it.
_KEY: Final = b"ireru/machine-identity/v1"
_CODE: Final = re.compile(r"[0-9a-f]{6}")


def parse_code(text: str) -> MachineCode:
    if not _CODE.fullmatch(text):
        raise ValueError(f"`{text}` is not a machine code: 6 lowercase hex characters")
    return MachineCode(text)


def derive(machine_id: str) -> MachineCode:
    """The first 6 hex characters of HMAC-SHA256 over the OS machine ID."""
    return MachineCode(hmac.new(_KEY, machine_id.encode("utf-8"), hashlib.sha256).hexdigest()[:6])
