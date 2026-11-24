"""The verb table: argument parsing and one dispatch per verb into apply.py."""

from __future__ import annotations

import argparse
import sys
from collections.abc import Callable, Sequence

from .apply import Context, Exit, apply, compile_text, init, load_context, lock, offer, skip, status, upgrade, use
from .host import Family, universe_hosts
from .identity import MachineName, parse_name
from .model import LockMode


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="tool", description="Compile a catalog into mise config and apply it.")
    p.add_argument("--mode", choices=[m.value for m in LockMode], help="host-lock mode for this run only")
    sub = p.add_subparsers(dest="verb", required=True)
    i = sub.add_parser("init", help="name this machine, then pick presets and add-ons for it")
    i.add_argument("name", type=_machine_name, help="lowercase letters, digits and inner hyphens")
    i.add_argument("--reclaim", action="store_true", help="take a name env/machines/ records: this machine, reinstalled")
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


def _machine_name(text: str) -> MachineName:
    try:
        return parse_name(text)
    except ValueError as e:
        raise argparse.ArgumentTypeError(str(e)) from None


def _compile(ctx: Context, family: str | None) -> Exit:
    hosts = {h.family.value: h for h in universe_hosts()}
    text = compile_text(ctx, hosts[family] if family else None)
    sys.stdout.flush()
    sys.stdout.buffer.write(text.encode("utf-8"))  # bytes: the fragment ends lines with \n on Windows too
    sys.stdout.buffer.flush()
    return Exit.OK


def main(argv: Sequence[str]) -> int:
    ns = build_parser().parse_args(argv)
    ctx = load_context(mode_override=LockMode(ns.mode) if ns.mode else None)
    for warning in ctx.warnings:
        print(f"warning: {warning}", file=sys.stderr)
    verbs: dict[str, Callable[[], Exit]] = {
        "init": lambda: init(ctx, ns.name, reclaim=ns.reclaim),
        "apply": lambda: apply(ctx, dry_run=ns.dry_run),
        "status": lambda: status(ctx),
        "use": lambda: use(ctx, ns.refs),
        "skip": lambda: skip(ctx, ns.refs),
        "offer": lambda: offer(ctx),
        "lock": lambda: lock(ctx, check=ns.check, accept=ns.accept),
        "upgrade": lambda: upgrade(ctx, ns.targets, everything=ns.everything),
        "compile": lambda: _compile(ctx, ns.host),
    }
    return verbs[ns.verb]()
