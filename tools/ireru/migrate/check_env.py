"""M1 check: the real env/ loads and compiles with zero errors for windows, ubuntu and termux, through the production
path tests/test_golden.py drives. The selection adds every group and every preset, so every item is compiled.

Run from tools/ireru: `uv run --no-project python migrate/check_env.py`. Delete with the converter at M7.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

from ireru.compile import compile_universe, fragment, render_universe  # noqa: E402
from ireru.host import host_from, universe_hosts  # noqa: E402
from ireru.loader import load_catalog, load_host_lock, load_ireru_config  # noqa: E402
from ireru.model import GroupRef, PresetId, Selection, resolve  # noqa: E402

ENV = Path(__file__).resolve().parents[3] / "env"
HOSTS = {
    "windows": host_from("Windows", {}, termux=False),
    "ubuntu": host_from("Linux", {"ID": "ubuntu", "ID_LIKE": "debian", "VERSION_ID": "24.04"}, termux=False),
    "termux": host_from("Linux", {}, termux=True),
}


def main() -> None:
    cfg = load_ireru_config(ENV)
    cat = load_catalog(ENV, cfg)
    sel = Selection(None, tuple(cat.presets), tuple(GroupRef(g) for g in cat.groups), (), None)
    lock = load_host_lock(ENV / "host.lock")
    print(f"catalog: {len(cat.items)} items, {len(cat.groups)} groups, presets {sorted(cat.presets)}")
    for name, host in HOSTS.items():
        text = fragment(cat, sel, host, lock, {}, cfg.lock_mode, cfg.unoffered, min_mise=cfg.mise, plugins=cfg.plugins)
        print(f"{name}: {len(resolve(cat, sel, host))} items apply, fragment {len(text.splitlines())} lines")
    universe = compile_universe(cat, universe_hosts(), cfg.lock_platforms)
    render_universe(universe, min_mise=cfg.mise)
    print(f"universe: {len(universe.tools)} mise tools over {len(universe.platforms)} platforms")
    in_presets = {g for p in cat.presets.values() for g in p.groups}
    assert {"debloat", "3d-printing"}.isdisjoint(in_presets), "opt-in groups must stay out of every preset"
    assert "dotfiles" in cat.presets[PresetId("base")].groups, "every machine deploys the dotfiles (E2)"
    print("ok")


if __name__ == "__main__":
    main()
