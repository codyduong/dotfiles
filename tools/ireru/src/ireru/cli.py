"""The verb table: argument parsing and one dispatch per verb into apply.py or select.py."""

from __future__ import annotations

import argparse
import sys
from collections.abc import Callable, Sequence

from .apply import Context, Exit, apply, compile_text, load_context, lock, open_mise, status, upgrade
from .host import Family, universe_hosts
from .mise import MiseError
from .model import LockMode
from .native import MANAGERS
from .select import init, offer, skip, use


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="ireru", description="Compile a catalog into mise config and apply it.")
    p.add_argument("--mode", choices=[m.value for m in LockMode], help="host-lock mode for this run only")
    sub = p.add_subparsers(dest="verb", required=True)
    sub.add_parser("init", help="print this machine's code, then pick presets and add-ons for it")
    a = sub.add_parser("apply", help="compile, then converge this machine")
    a.add_argument("--dry-run", action="store_true")
    sub.add_parser("status", help="read-only; exit 2 when something is actionable")
    for verb in ("use", "skip"):
        sub.add_parser(verb, help=f"{verb} items or group:<name> on this machine").add_argument("refs", nargs="+")
    sub.add_parser("offer", help="decide on repo entries this machine has not been asked about")
    k = sub.add_parser("lock", help="refresh the one mise.lock (all OS families); --accept records host versions")
    k.add_argument("--check", action="store_true")
    k.add_argument("--accept", nargs="*", metavar="ITEM")
    u = sub.add_parser("upgrade", help="no args: show candidates. With items or --all: upgrade and rewrite locks")
    u.add_argument("targets", nargs="*")
    u.add_argument("--all", action="store_true", dest="everything")
    c = sub.add_parser("compile", help="print the mise config this (or --host) would get")
    c.add_argument("--host", choices=[f.value for f in Family])
    return p


def _compile(ctx: Context, family: str | None) -> Exit:
    hosts = {h.family.value: h for h in universe_hosts()}
    text = compile_text(ctx, hosts[family] if family else None)
    sys.stdout.flush()
    sys.stdout.buffer.write(text.encode("utf-8"))  # bytes: the fragment ends lines with \n on Windows too
    sys.stdout.buffer.flush()
    return Exit.OK


def main(argv: Sequence[str]) -> int:
    ns = build_parser().parse_args(argv)
    ctx = load_context(mode_override=LockMode(ns.mode) if ns.mode else None, read_code=ns.verb != "init")
    for warning in ctx.warnings:
        print(f"warning: {warning}", file=sys.stderr)
    verbs: dict[str, Callable[[], Exit]] = {
        "init": lambda: init(ctx),
        "apply": lambda: apply(ctx, open_mise(ctx), MANAGERS, dry_run=ns.dry_run, offer=offer),
        "status": lambda: status(ctx, open_mise(ctx), MANAGERS),
        "use": lambda: use(ctx, ns.refs),
        "skip": lambda: skip(ctx, ns.refs),
        "offer": lambda: offer(ctx),
        "lock": lambda: lock(ctx, open_mise(ctx), MANAGERS, check=ns.check, accept=ns.accept),
        "upgrade": lambda: upgrade(ctx, open_mise(ctx), MANAGERS, ns.targets, everything=ns.everything),
        "compile": lambda: _compile(ctx, ns.host),
    }
    try:
        return verbs[ns.verb]()
    except MiseError as e:
        print(f"error: {e}", file=sys.stderr)
        return Exit.ERROR
