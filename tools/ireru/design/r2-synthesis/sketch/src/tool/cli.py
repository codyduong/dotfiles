"""The verb table. Nothing else lives here: argument parsing and a dispatch to apply.py."""

from __future__ import annotations

import argparse
from collections.abc import Sequence

from .apply import Exit, apply, compile_text, init, load_context, lock, offer, skip, status, upgrade, use
from .model import LockMode


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="tool", description="Compile a catalog into mise config and apply it.")
    p.add_argument("--mode", choices=[m.value for m in LockMode], help="host-lock mode for this run only")
    sub = p.add_subparsers(dest="verb", required=True)
    sub.add_parser("init", help="pick presets and add-ons for this machine")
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
    c.add_argument("--host", choices=["windows", "macos", "ubuntu", "fedora", "arch", "termux"])
    return p


def main(argv: Sequence[str]) -> int:
    ns = build_parser().parse_args(argv)
    ctx = load_context(mode_override=LockMode(ns.mode) if ns.mode else None)
    match ns.verb:
        case "init":
            return init(ctx).exit(verb="init")
        case "apply":
            return apply(ctx, dry_run=ns.dry_run).exit(verb="apply")
        case "status":
            return status(ctx).exit(verb="status")
        case "use":
            return use(ctx, ns.refs).exit(verb="use")
        case "skip":
            return skip(ctx, ns.refs).exit(verb="skip")
        case "offer":
            return offer(ctx).exit(verb="offer")
        case "lock":
            return lock(ctx, check=ns.check, accept=ns.accept).exit(verb="lock")
        case "upgrade":
            return upgrade(ctx, ns.targets, everything=ns.everything).exit(verb="upgrade")
        case "compile":
            print(compile_text(ctx, None))  # --host: a Host from host.universe_hosts() by name
            return Exit.OK
    return Exit.ERROR
