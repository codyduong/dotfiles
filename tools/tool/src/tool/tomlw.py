"""The only TOML writer: stdlib reads TOML but cannot write it, and a dependency would have to build on Termux.

Every file this tool writes is a few tables of scalars, lists and inline tables. The round-trip test guards it:
`tomllib.loads(dumps(x)) == x` for the shapes the tool builds.
"""

from __future__ import annotations

import json
import re
from collections.abc import Mapping, Sequence
from typing import TypeAlias, Union

# Sequence and Mapping, not list and dict: they are covariant, so a list[str] is a TomlValue without a copy.
TomlValue: TypeAlias = Union[str, int, float, bool, Sequence["TomlValue"], Mapping[str, "TomlValue"]]

# header path -> members. `()` is the root table. Members that are dicts become inline tables.
Doc: TypeAlias = Mapping[tuple[str, ...], Mapping[str, TomlValue]]

_BARE = re.compile(r"[A-Za-z0-9_-]+")


def _quoted(s: str) -> str:
    """A TOML basic string. JSON escapes the C0 controls TOML forbids raw; DEL it leaves alone, and TOML forbids it too."""
    return json.dumps(s, ensure_ascii=False).replace("\x7f", "\\u007f")


def _key(k: str) -> str:
    return k if _BARE.fullmatch(k) else _quoted(k)


def _val(v: TomlValue) -> str:
    if isinstance(v, bool):  # before int: bool is an int subclass
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):  # before Sequence: a str is one
        return _quoted(v)
    if isinstance(v, Mapping):
        return "{ " + ", ".join(f"{_key(k)} = {_val(x)}" for k, x in v.items()) + " }"
    return "[" + ", ".join(_val(x) for x in v) + "]"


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
