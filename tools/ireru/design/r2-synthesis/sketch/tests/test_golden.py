"""Golden tests over the sample data: the pure core (model -> locks -> compile) with no process spawned.

`python tests/test_golden.py --write` regenerates sample/generated/*; plain pytest compares. These files ARE the
documentation of what the compiler emits, so they are checked in next to the sample catalog.
"""

from __future__ import annotations

import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "sketch" / "src"))

from tool.compile import compile_machine, compile_universe, render_machine, render_universe  # noqa: E402
from tool.host import Host, Tag, tags_for, universe_hosts  # noqa: E402
from tool.loader import load_catalog, load_seen, load_selection, load_tool_config  # noqa: E402
from tool.locks import HostLock, LockKey, requests_for  # noqa: E402
from tool.model import LockMode, pending, resolve  # noqa: E402
from tool.tomlw import dumps  # noqa: E402

SAMPLE = ROOT / "sample"
ENV = SAMPLE / "env"
OUT = SAMPLE / "generated"


def _host(name: str, system: str, os_release: dict[str, str], *, termux: bool = False) -> Host:
    tags = tags_for(system, os_release, termux=termux)
    mise_os = {"Windows": "windows", "Darwin": "macos"}.get(system, "android" if termux else "linux")
    rel = f"{os_release['ID']}-{os_release['VERSION_ID']}" if os_release and Tag("debian") in tags else None
    return Host(name, tags, mise_os, rel)


WINDOWS = _host("laptop", "Windows", {})
UBUNTU = _host("server", "Linux", {"ID": "ubuntu", "ID_LIKE": "debian", "VERSION_ID": "24.04"})
TERMUX = _host("phone", "Linux", {}, termux=True)

# What the probe said was installed, per host, for the golden run. Git is NEWER than the lock; PowerShell is absent.
INSTALLED: dict[str, dict[LockKey, str]] = {
    "windows": {LockKey("winget:Git.Git"): "2.55.0", LockKey("winget:Microsoft.PowerToys"): "0.98.1"},
    "ubuntu": {},
    "termux": {},
}


def build() -> dict[str, str]:
    cfg = load_tool_config(ENV)
    cat = load_catalog(ENV, cfg)
    sel = load_selection(SAMPLE / "state" / "selection.toml", "laptop")
    lock = HostLock(
        {LockKey(k): v for k, v in tomllib.loads((ENV / "host.lock").read_text(encoding="utf-8"))["accepted"].items()}
    )
    out: dict[str, str] = {}
    for name, host in (("windows", WINDOWS), ("ubuntu", UBUNTU), ("termux", TERMUX)):
        desired = resolve(cat, sel, host)
        reqs = requests_for(desired, host, {}, lock, INSTALLED[name], cfg.lock_mode)
        c = compile_machine(desired, host, reqs, cfg.plugins)
        out[f"machine.{name}.toml"] = render_machine(c, min_mise=cfg.mise, selection_label=f"workstation +3d-printing, {host.name}")
    exact = {}
    desired_w = resolve(cat, sel, WINDOWS)
    exact_reqs = requests_for(desired_w, WINDOWS, {}, lock, INSTALLED["windows"], LockMode.EXACT)
    exact["windows"] = "\n".join(f"{k} -> {v}" for k, v in sorted(exact_reqs.items())) + "\n"
    out["requests.windows.exact.txt"] = exact["windows"]
    out["requests.windows.new-installs.txt"] = "\n".join(
        f"{k} -> {v}" for k, v in sorted(requests_for(desired_w, WINDOWS, {}, lock, INSTALLED["windows"], LockMode.NEW_INSTALLS).items())
    ) + "\n"
    u = compile_universe(cat, universe_hosts(), cfg.lock_platforms)
    out["universe.mise.toml"] = render_universe(u, min_mise=cfg.mise)
    seen = load_seen(SAMPLE / "state" / "seen.toml")
    out["pending.windows.txt"] = "\n".join(pending(cat, sel, seen, WINDOWS)) + "\n"
    return out


def test_golden() -> None:
    for name, text in build().items():
        assert (OUT / name).read_text(encoding="utf-8") == text, name


def test_load_errors_are_collected() -> None:
    from tool.model import CatalogError, GroupId, parse_catalog

    bad = {
        GroupId("cli"): {
            "a": {"windws": "winget:X", "arch": {"use": "pacman:x", "version": "1"}},
            "b": {"any": "nope:thing"},
        }
    }
    try:
        parse_catalog(bad, {}, {})
    except CatalogError as e:
        assert len(e.problems) == 3, e.problems
    else:
        raise AssertionError("expected CatalogError")


def test_toml_roundtrip() -> None:
    doc = {(): {"min_version": {"hard": "1"}}, ("tools",): {"a b": {"version": ["8", "9"], "os": ["windows"]}, "x": "latest"}}
    assert tomllib.loads(dumps(doc)) == {"min_version": {"hard": "1"}, "tools": {"a b": {"version": ["8", "9"], "os": ["windows"]}, "x": "latest"}}


if __name__ == "__main__":
    if "--write" in sys.argv:
        OUT.mkdir(exist_ok=True)
        for fname, body in build().items():
            (OUT / fname).write_text(body, encoding="utf-8", newline="\n")
            print("wrote", fname)
    else:
        test_golden()
        test_load_errors_are_collected()
        test_toml_roundtrip()
        print("ok")
