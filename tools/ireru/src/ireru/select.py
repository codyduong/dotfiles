"""The selection verbs: `init`, `use`, `skip` and `offer`. They write this machine's selection and seen.toml, and
`use` answered `y` runs `apply`. With apply.py, the only modules that sequence effects."""

from __future__ import annotations

import secrets
import sys
from collections.abc import Sequence
from dataclasses import replace
from pathlib import Path
from typing import assert_never

from . import session
from .apply import Context, Exit, apply, open_mise
from .host import Family
from .identity import MachineCode, derive
from .loader import (
    load_machine_code,
    load_selection,
    os_machine_id,
    selection_path,
    write_machine_code,
    write_seen,
    write_selection,
)
from .model import Catalog, GroupId, GroupRef, ItemId, ItemRef, PresetId, Ref, Seen, Selection, pending, selected
from .native import MANAGERS
from .parse import parse_ref, ref_text


def _shown(ctx: Context, path: Path) -> str:
    for base, prefix in ((ctx.repo, ""), (Path.home(), "~/")):
        if path.is_relative_to(base):
            return prefix + path.relative_to(base).as_posix()
    return str(path)


def _save(ctx: Context, sel: Selection | None, seen: Seen) -> Path:
    """`sel=None` leaves the selection file alone; seen.toml is written only when it changed."""
    path = selection_path(ctx.env_dir, ctx.state_dir, ctx.code)
    if sel is not None:
        write_selection(path, sel)
    if seen != ctx.seen:
        write_seen(ctx.state_dir / "seen.toml", seen)
    return path


def _known(cat: Catalog, ref: Ref) -> bool:
    match ref:
        case ItemRef(item):
            return item in cat.items
        case GroupRef(group):
            return group in cat.groups
        case _ as unreachable:
            assert_never(unreachable)


def _refs(ctx: Context, texts: Sequence[str]) -> tuple[Ref, ...] | None:
    """`lazygit` or `group:cli`, each checked against the catalog. None after printing every unknown one."""
    refs = tuple(dict.fromkeys(parse_ref(t) for t in texts))
    unknown = [r for r in refs if not _known(ctx.catalog, r)]
    for ref in unknown:
        if isinstance(ref, GroupRef):
            print(f"error: no group `{ref.group}`: groups are the files in env/catalog/", file=sys.stderr)
        else:
            print(f"error: `{ref.item}` is not in the catalog: add it to a file in env/catalog/, then run `ireru lock`", file=sys.stderr)
    return None if unknown else refs


def _items(cat: Catalog, refs: Sequence[Ref]) -> frozenset[ItemId]:
    return frozenset(selected(cat, Selection(machine=None, presets=(), add=tuple(refs), skip=(), lock_mode=None)))


def use(ctx: Context, refs: Sequence[str]) -> Exit:
    """Select items or groups on this machine (an explicit `use` also lifts a `skip`), then offer to apply."""
    parsed = _refs(ctx, refs)
    if parsed is None:
        return Exit.ERROR
    sel = ctx.selection
    new = replace(sel, add=(*sel.add, *(r for r in parsed if r not in sel.add)), skip=tuple(r for r in sel.skip if r not in parsed))
    seen = Seen(ctx.seen.offered | _items(ctx.catalog, parsed))
    path = _save(ctx, new, seen)
    print(f"use {' '.join(refs)}: wrote {_shown(ctx, path)}")
    active = selected(ctx.catalog, new)
    for ref in new.skip:  # skip beats add: an item under a skipped group stays skipped
        if still := sorted(_items(ctx.catalog, [ref]) & _items(ctx.catalog, parsed) - active.keys()):
            print(f"warning: {' '.join(still)} stays skipped by `{ref_text(ref)}` in skip; remove that entry to install it")
    if session.interactive() and session.ask("Apply now? [y/N] ").strip().lower() in ("y", "yes"):
        applied = replace(ctx, selection=new, seen=seen)
        return apply(applied, open_mise(applied), MANAGERS, ask=False)
    print("`ireru apply` installs it")
    return Exit.OK


def skip(ctx: Context, refs: Sequence[str]) -> Exit:
    """Never install these here, and never offer them again. Nothing installed is removed."""
    parsed = _refs(ctx, refs)
    if parsed is None:
        return Exit.ERROR
    sel = ctx.selection
    new = replace(sel, add=tuple(r for r in sel.add if r not in parsed), skip=(*sel.skip, *(r for r in parsed if r not in sel.skip)))
    path = _save(ctx, new, Seen(ctx.seen.offered | _items(ctx.catalog, parsed)))
    print(f"skip {' '.join(refs)}: wrote {_shown(ctx, path)}. Nothing installed is removed.")
    return Exit.OK


def offer(ctx: Context) -> Exit:
    """Ask once about each item that applies here and was never selected, skipped or offered. Off a terminal, list
    them and record nothing."""
    undecided = pending(ctx.catalog, ctx.selection, ctx.seen, ctx.host)
    if not undecided:
        print("nothing new to offer")
        return Exit.OK
    if not session.interactive():
        print("not decided on this machine (`ireru use <id>` or `ireru skip <id>`):")
        for iid in undecided:
            print(f"  {iid} ({ctx.catalog.items[iid].group})")
        return Exit.OK
    add: list[Ref] = []
    skipped: list[Ref] = []
    for iid in undecided:
        item = ctx.catalog.items[iid]
        print(f"{iid} ({item.group})" + (f": {item.note}" if item.note else ""))
        answer = None
        while answer not in ("", "a", "n", "s"):
            answer = session.ask("  (a)dd / (n)ot now / (s)kip forever [n]: ").strip().lower()
        if answer == "a":
            add.append(ItemRef(iid))
        elif answer == "s":
            skipped.append(ItemRef(iid))
    sel = ctx.selection
    new = replace(sel, add=(*sel.add, *add), skip=(*sel.skip, *skipped)) if add or skipped else None
    path = _save(ctx, new, Seen(ctx.seen.offered | frozenset(undecided)))
    if new is not None:
        print(f"wrote {_shown(ctx, path)}")
    if add:
        print("`ireru apply` installs " + " ".join(ref_text(r) for r in add))
    return Exit.OK


def _pick(prompt: str, default: Sequence[str], choices: Sequence[str]) -> tuple[str, ...]:
    """Names separated by spaces or commas; enter takes the default, `none` picks nothing."""
    while True:
        answer = session.ask(f"{prompt} [{' '.join(default) or 'none'}]: ").replace(",", " ").split()
        if not answer:
            return tuple(default)
        if answer == ["none"]:
            return ()
        if not (unknown := [a for a in answer if a not in choices]):
            return tuple(dict.fromkeys(answer))
        print(f"  not one of these: {' '.join(unknown)}")


def _listing(label: str, rows: Sequence[str]) -> None:
    for i, row in enumerate(rows):
        print(f"{label if i == 0 else '':<10}{row}")


def init(ctx: Context) -> Exit:
    """Give this machine its code, then pick presets and add-ons and write the selection. Every item that applies here
    is recorded as offered, so `offer` asks only about what arrives later.

    A stored code always wins, so only the first run, or one that replaces a broken machine.toml, derives one. Off a
    terminal: an existing selection is kept, and a new one gets the first preset in env/presets.toml."""
    path = ctx.state_dir / "machine.toml"
    try:
        code = load_machine_code(path)
    except ValueError as e:  # a TOML syntax error is a ValueError too
        print(f"warning: replacing {path}, which does not parse: {e}", file=sys.stderr)
        code = None
    if code is None:
        os_id = os_machine_id(termux=ctx.host.family is Family.TERMUX)
        code = derive(os_id) if os_id is not None else MachineCode(secrets.token_hex(3))
        write_machine_code(path, code)
    print(f"this machine is {code}")
    ctx = replace(ctx, code=code)  # load_context did not read the code, so it read the local selection
    sel_path = selection_path(ctx.env_dir, ctx.state_dir, code)
    sel, warnings = load_selection(sel_path, code, ctx.catalog)
    if sel_path != ctx.state_dir / "selection.toml":
        for warning in warnings:
            print(f"warning: {warning}", file=sys.stderr)
    cat = ctx.catalog
    print(f"Host: {ctx.host.family} (tags: {' '.join(ctx.host.tags)})")
    in_presets = {g for p in cat.presets.values() for g in p.groups}
    here = {i.group for i in cat.items.values() if i.sources_for(ctx.host)}
    addons = [g for g in cat.groups if g not in in_presets and g in here]
    chosen: list[str] = [r.group for r in sel.add if isinstance(r, GroupRef) and r.group in addons]
    presets: tuple[str, ...] = sel.presets or (next(iter(cat.presets)),)
    seen = Seen(ctx.seen.offered | {i.id for i in cat.items.values() if i.sources_for(ctx.host)})
    if session.interactive():
        _listing("Presets:", [f"{p.id} ({'+' if p.extends else ''}{' '.join(p.groups)})" for p in cat.presets.values()])
        presets = _pick("Presets", presets, list(cat.presets))
        if addons:
            _listing("Add-ons:", [f"{g} ({cat.groups[g]})" for g in addons])
            chosen = list(_pick("Add", chosen, addons))
    elif sel_path.exists():
        print(f"not a terminal: kept {_shown(ctx, sel_path)}")
        _save(ctx, None, seen)
        return Exit.OK
    else:
        print(f"not a terminal: picked preset `{presets[0]}`, the first in env/presets.toml (rerun `ireru init` in a terminal to choose)")
    others = tuple(r for r in sel.add if not (isinstance(r, GroupRef) and r.group in addons))
    new = replace(sel, presets=tuple(PresetId(p) for p in presets), add=(*others, *(GroupRef(GroupId(g)) for g in chosen)))
    changed = not sel_path.exists() or (set(new.presets), set(new.add)) != (set(sel.presets), set(sel.add))
    _save(ctx, new if changed else None, seen)
    if changed:
        where = "this machine only" if sel_path.is_relative_to(ctx.state_dir) else "tracked: review, then commit"
        print(f"wrote {_shown(ctx, sel_path)}   ({where}; offered items are recorded in seen.toml)")
    else:
        print(f"unchanged: {_shown(ctx, sel_path)}")
    return Exit.OK
