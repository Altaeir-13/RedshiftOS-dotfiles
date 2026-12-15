"""CLI entry point for Redshift Display."""

from instrumentation import mark

mark("python.start")

import argparse
import json
import os
import signal
import sys
import time

from controller import Display
from hyprland import Hyprland
from runtime import exit_status, preview_remaining
from frontend import run_action, run_watcher
from storage import locked, valid_token
from topology import MODES, SCHEMA, DisplayError

mark("python.imported")

def parse(argv):
    parser = argparse.ArgumentParser(prog="redshift-display", allow_abbrev=False, description="Redshift Display projection and recovery")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--toggle", action="store_true", help="toggle the projection panel")
    mode.add_argument("--cycle", action="store_true", help="open the panel or advance to its next option")
    mode.add_argument("--list", action="store_true", help="list the connected outputs")
    mode.add_argument("--status", action="store_true", help="show the current mode and topology")
    mode.add_argument("--mode", choices=MODES, help="preview a mode for 15 seconds")
    mode.add_argument("--confirm", action="store_true", help="keep the current preview")
    mode.add_argument("--restore", action="store_true", help="revert the preview or restore the last confirmed layout")
    mode.add_argument("--safe", action="store_true", help="recover at least one usable output")
    mode.add_argument("--diagnose", action="store_true", help="report integration and display diagnostics")
    mode.add_argument("--watch", action="store_true", help=argparse.SUPPRESS)
    mode.add_argument("--worker", nargs=2, help=argparse.SUPPRESS)
    mode.add_argument("--event", choices=("reload", "hotplug", "deadline"), help=argparse.SUPPRESS)
    mode.add_argument("--transitioning", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--json", action="store_true", help="return versioned JSON")
    parser.add_argument("--instance", help="target the given Hyprland instance signature")
    parser.add_argument("--transaction", help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    if args.transaction is not None and (not valid_token(args.transaction) or not (args.confirm or args.restore)):
        parser.error("--transaction requires a preview token and --confirm or --restore")
    if args.worker and (not valid_token(args.worker[0]) or not args.worker[1].isascii()
                        or not args.worker[1].isdecimal() or len(args.worker[1]) > 10
                        or not 3 <= int(args.worker[1]) < 2**31):
        parser.error("invalid rollback worker arguments")
    return args


def emit(data):
    print(json.dumps(data, ensure_ascii=True, allow_nan=False), flush=True)


def human_status(data, list_only):
    if not list_only:
        print(f"Mode: {data['mode']} | Primary: {data['primary'] or '—'}")
        if data["pending"]:
            print(f"Preview: {data['pending']['mode']} ({data['pending']['remainingMs'] / 1000:.1f} s)")
    for output in data["monitors"]:
        state = "disabled" if output["disabled"] else "operational" if output["operational"] else "unavailable"
        if not output["eligible"]:
            state += ", excluded"
        mirror = f" → {output['mirror']}" if output["mirror"] else ""
        print(f"{output['name']}{mirror}\t{state}\t{output['width']}x{output['height']} @{output['refresh']:.2f} Hz")


def run(display, args):
    if args.watch:
        run_watcher(display.hypr.runtime, display.hypr.instance, display, emit)
    elif args.worker:
        display.worker(args.worker[0], int(args.worker[1]))
    elif args.event:
        for delay in (0.25, 0.5, None):
            try:
                display.reconcile(args.event)
                break
            except (DisplayError, OSError):
                if delay is None:
                    raise
                time.sleep(delay)
    elif args.transitioning:
        try:
            with locked(display.paths.lock, shared=True):
                pending = display.pending()
                return 0 if pending and preview_remaining(pending) > 0 else 1
        except DisplayError as error:
            if error.code == "busy":
                return 0
            raise
    elif args.diagnose:
        report = display.diagnostics()
        if args.json:
            emit(report)
        else:
            print(f"Hyprland: {report['version'] or 'unavailable'}")
            for issue in report["issues"]:
                print(f"{issue['severity']} {issue['code']}: {issue['message']}")
        return 3 if any(issue["severity"] == "ERROR" for issue in report["issues"]) else 0
    elif args.mode:
        token = display.begin(args.mode)
        if args.json:
            emit({"schema": SCHEMA, "ok": True, "token": token})
        else:
            print("Preview active for 15 seconds. Run redshift-display --confirm to keep it.")
        return 0
    elif args.confirm:
        display.confirm(args.transaction)
    elif args.restore or args.safe:
        display.recover("safe" if args.safe else "restore", args.transaction)
    elif args.list or args.status or args.json and not (args.toggle or args.cycle):
        data = display.status()
        if args.json:
            emit(data)
        else:
            human_status(data, args.list)
        return 0
    else:
        run_action(display.hypr.runtime, display.hypr.instance,
                   "toggle" if args.toggle else "cycle" if args.cycle else "open", display.hypr)
    if args.json:
        emit({"schema": SCHEMA, "ok": True})
    return 0


def interrupted(*_):
    raise KeyboardInterrupt


def main():
    args = parse(sys.argv[1:])
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGHUP, interrupted)
    try:
        mark("session.start")
        compositor = Hyprland(args.instance)
        mark("session.ready")
        return run(Display(compositor), args)
    except BrokenPipeError:
        return 1
    except KeyboardInterrupt:
        return 130
    except (DisplayError, OSError, ValueError) as error:
        code = error.code if isinstance(error, DisplayError) else "persistence"
        if args.diagnose and args.json:
            emit({"schema": SCHEMA, "version": None,
                  "issues": [{"severity": "ERROR", "code": code, "message": str(error)}]})
        elif args.json or args.watch:
            emit({"schema": SCHEMA, "error": {"code": code, "message": str(error)}})
        elif not args.transitioning:
            print(f"redshift-display: {error}", file=sys.stderr)
        return exit_status(code)


if __name__ == "__main__":
    sys.exit(main())
