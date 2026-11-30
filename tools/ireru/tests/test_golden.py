"""Golden tests over the fixtures: the production pipeline (`compile.fragment`, `locks.requests_for`,
`compile_universe`) with no process spawned.

`python tests/test_golden.py --write` regenerates tests/fixtures/generated/*; pytest compares. These files ARE the
documentation of what the compiler emits.
"""

from __future__ import annotations

import sys
from pathlib import Path

from ireru.compile import compile_universe, fragment, render_universe
from ireru.host import host_from, universe_hosts
from ireru.identity import MachineCode
from ireru.kinds import Kind, PluginKind
from ireru.loader import load_catalog, load_host_lock, load_seen, load_selection, load_ireru_config
from ireru.locks import Order, installed_on, requests_for
from ireru.model import Found, LockMode, PkgId, pending, resolve

FIXTURES = Path(__file__).resolve().parent / "fixtures"
ENV = FIXTURES / "env"
OUT = FIXTURES / "generated"

WINDOWS = host_from("Windows", {}, termux=False)
UBUNTU = host_from("Linux", {"ID": "ubuntu", "ID_LIKE": "debian", "VERSION_ID": "24.04"}, termux=False)
TERMUX = host_from("Linux", {}, termux=True)


def dotted_order(kind: Kind | PluginKind, a: str, b: str) -> Order:
    """A stand-in manager order for dotted numeric versions: a against b."""
    try:
        left, right = tuple(int(x) for x in a.split(".")), tuple(int(x) for x in b.split("."))
    except ValueError:
        return Order.UNKNOWN
    return Order.OLDER if left < right else Order.NEWER if left > right else Order.SAME


# What the Windows probe saw: Git is NEWER than the lock (2.55.0 over 2.53.0), PowerToys matches it, PowerShell is
# absent. Rows are unscoped and in the manager's own case, as mise and native report them.
WINDOWS_ROWS = [
    (Found(Kind.WINGET, PkgId("git.git")), "2.55.0"),
    (Found(Kind.WINGET, PkgId("Microsoft.PowerToys")), "0.98.1"),
]


def build() -> dict[str, str]:
    cfg = load_ireru_config(ENV)
    cat = load_catalog(ENV, cfg)
    sel, _ = load_selection(FIXTURES / "state" / "selection.toml", MachineCode("1ff435"), cat)
    lock = load_host_lock(ENV / "host.lock")
    windows_installed = installed_on(resolve(cat, sel, WINDOWS), WINDOWS, WINDOWS_ROWS, dotted_order)
    out: dict[str, str] = {}
    for name, host, installed in (("windows", WINDOWS, windows_installed), ("ubuntu", UBUNTU, {}), ("termux", TERMUX, {})):
        out[f"machine.{name}.toml"] = fragment(
            cat, sel, host, lock, installed, cfg.lock_mode, cfg.unoffered, min_mise=cfg.mise, plugins=cfg.plugins
        )
    for mode in LockMode:
        reqs = requests_for(resolve(cat, sel, WINDOWS), WINDOWS, lock, windows_installed, mode, cfg.unoffered)
        out[f"requests.windows.{mode.value}.txt"] = "\n".join(f"{k} -> {v}" for k, v in sorted(reqs.items())) + "\n"
    u = compile_universe(cat, universe_hosts(), cfg.lock_platforms)
    out["universe.mise.toml"] = render_universe(u, min_mise=cfg.mise)
    seen = load_seen(FIXTURES / "state" / "seen.toml")
    out["pending.windows.txt"] = "\n".join(pending(cat, sel, seen, WINDOWS)) + "\n"
    return out


def test_golden() -> None:
    built = build()
    assert sorted(built) == sorted(p.name for p in OUT.iterdir())
    for name, text in built.items():
        assert (OUT / name).read_bytes().decode("utf-8") == text, name


if __name__ == "__main__":
    if "--write" in sys.argv:
        for fname, body in build().items():
            (OUT / fname).write_text(body, encoding="utf-8", newline="\n")
            print("wrote", fname)
