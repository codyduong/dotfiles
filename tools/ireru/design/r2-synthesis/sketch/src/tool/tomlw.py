"""The only TOML writer. Python's stdlib reads TOML (tomllib) but cannot write it.

Every file this tool writes has a fixed, shallow shape (a few tables of scalars, lists and inline
tables), so ~30 lines replace a dependency. A dependency would have to build on Termux and
Windows with no wheel, which is the reason this tool has none. The test that guards it:
`tomllib.loads(dumps(x))` equals `x` for every document the tool can build.
"""

from __future__ import annotations

import json
import re
from collections.abc import Mapping
from typing import TypeAlias, Union

TomlValue: TypeAlias = Union[str, int, float, bool, list["TomlValue"], dict[str, "TomlValue"]]

# header path -> members. `()` is the root table. Members that are dicts become inline tables.
Doc: TypeAlias = Mapping[tuple[str, ...], Mapping[str, TomlValue]]

_BARE = re.compile(r"[A-Za-z0-9_-]+")


def _key(k: str) -> str:
    return k if _BARE.fullmatch(k) else json.dumps(k, ensure_ascii=False)


def _val(v: TomlValue) -> str:
    if isinstance(v, bool):  # before int: bool is an int subclass
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v, ensure_ascii=False)
    if isinstance(v, list):
        return "[" + ", ".join(_val(x) for x in v) + "]"
    return "{ " + ", ".join(f"{_key(k)} = {_val(x)}" for k, x in v.items()) + " }"


def dumps(doc: Doc, *, header: str = "") -> str:
    out: list[str] = [f"# {line}" for line in header.splitlines()] if header else []
    for path in sorted(doc, key=lambda p: (len(p) > 0, p)):  # root table first, then by header
        members = doc[path]
        if out:
            out.append("")
        if path:
            out.append("[" + ".".join(_key(p) for p in path) + "]")
        out.extend(f"{_key(k)} = {_val(members[k])}" for k in sorted(members))
    return "\n".join(out) + "\n"
