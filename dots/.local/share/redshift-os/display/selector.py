"""Dispatch to the active Quickshell instance, or to a single Fuzzel window."""

import locale
import shutil
import subprocess
import time
from contextlib import ExitStack

from controller import DEBOUNCE
from hyprland import MonitorEvents, command
from instrumentation import mark
from storage import Signal, locked
from topology import MODES, DisplayError

LABELS = {
    "en": ("PC screen only", "Duplicate", "Extend", "Second screen only"),
    "pt": ("Tela do computador somente", "Duplicar", "Estender", "Segunda tela somente"),
}


def installed_frontends(display):
    state = display.paths.state_home

    def value(path):
        try:
            with path.open() as source:
                return source.read(64).strip()
        except OSError:
            return ""

    if value(state / "redshift-os/frontend-policy") == "end4":
        return ("ii",)
    if value(state / "quickshell/ui-switch/current") == "caelestia":
        return ("caelestia-hybrid", "ii")
    return ("ii", "caelestia-hybrid")


def dispatch(display, action):
    mark("dispatch.lock.start")
    with ExitStack() as panel:
        with locked(display.paths.dispatch_lock, 2):
            mark("dispatch.lock.ready")
            if Signal.send(display.paths.fallback, action):
                return
            qs = shutil.which("qs") or shutil.which("quickshell")
            if qs:
                mark("frontend.start")
                frontends = installed_frontends(display)
                mark("frontend.ready")
                for frontend in frontends:
                    try:
                        mark(f"ipc.start.{frontend}")
                        reply = command([qs, "-c", frontend, "ipc", "--newest", "call", "redshiftDisplay", action],
                                        timeout=0.45)
                        mark(f"ipc.reply.{frontend}")
                        if reply.returncode == 0 and reply.stdout.strip() == "ok":
                            return
                    except DisplayError as error:
                        phase = "timeout" if "TimeoutExpired" in str(error) else "error"
                        mark(f"ipc.{phase}.{frontend}")
                        continue
            binary = shutil.which("fuzzel")
            if not binary:
                raise DisplayError("dependency", "The projection IPC is unavailable and Fuzzel is not installed.")
            # A timed-out IPC request may still have reached a shell. Both
            # selectors must acquire the same lease before displaying a window.
            panel.enter_context(locked(display.paths.panel_lock))
            signals = panel.enter_context(Signal(display.paths.fallback))
        run_fallback(display, binary, signals)


def watch(display, output):
    mark("watch.lock.start")
    with locked(display.paths.panel_lock), Signal(display.paths.watch) as signals, MonitorEvents(display.hypr) as events:
        events.register(signals.fd, "state")
        mark("watch.ready")
        previous = None
        while True:
            with locked(display.paths.lock, 8, shared=True):
                try:
                    mark("watch.operation.lock")
                    state = display.status()
                except DisplayError as error:
                    state = {"error": {"code": error.code, "message": str(error)}}
            # Do not republish simply because time elapsed. The panel runs its
            # own countdown for the duration of a preview.
            comparable = {**state}
            if comparable.get("pending"):
                comparable["pending"] = {key: value for key, value in state["pending"].items() if key != "remainingMs"}
            if comparable != previous:
                mark("watch.send")
                output(state)
                previous = comparable
            while True:
                notices = events.wait(None)
                if "state" in notices:
                    signals.read()
                if notices:
                    time.sleep(DEBOUNCE)
                    break


def fuzzel_rows(state, portuguese):
    if state["pending"]:
        remain = max(1, (state["pending"]["remainingMs"] + 999) // 1000)
        rows = ("Reverter", "Manter alterações") if portuguese else ("Revert", "Keep changes")
        heading = ("Manter estas configurações de tela?" if portuguese else "Keep these display settings?")
        return rows, f"{heading} ({remain} s)", ("restore", "confirm"), [0, 1]
    labels = LABELS["pt" if portuguese else "en"]
    disabled = "indisponível" if portuguese else "unavailable"
    rows = [
        f"✓ {label}" if mode == state["mode"] else label if state["available"][mode] else f"{label} — {disabled}"
        for label, mode in zip(labels, MODES)
    ]
    available = [index for index, mode in enumerate(MODES) if state["available"][mode]]
    heading = "Redshift Display"
    if state["mirrorAspectWarning"]:
        heading += " · Proporções diferentes" if portuguese else " · Different aspect ratios"
    return rows, heading, MODES, available


def run_fallback(display, binary, signals):
    portuguese = (locale.getlocale()[0] or "").startswith("pt")
    preselect = None
    had_preview = False
    with MonitorEvents(display.hypr) as events:
        events.register(signals.fd, "selector")
        while True:
            state = display.status()
            if had_preview and not state["pending"]:
                return
            had_preview = bool(state["pending"])
            rows, heading, actions, available = fuzzel_rows(state, portuguese)
            if not state["pending"] and not available:
                preselect = 0
            elif preselect not in available:
                preselect = actions.index(state["mode"]) if state["mode"] in actions else available[0]
                if preselect not in available:
                    preselect = available[0]
            argv = [binary, "--dmenu", "--index", "--lines", str(len(rows)), "--width", "42",
                    "--prompt", f"{heading} › ", "--select-index", str(preselect)]
            if state["focused"]:
                argv.extend(("--output", state["focused"]))
            selected, change = fuzzel_choice(argv, rows, events, signals, state["pending"])
            if change:
                if "cycle" in change and available:
                    preselect = available[(available.index(preselect) + change.count("cycle")) % len(available)]
                if "toggle" in change:
                    return
                continue
            if selected is None:
                return
            if selected not in available:
                continue
            action = actions[selected]
            if state["pending"]:
                if action == "confirm":
                    display.confirm(state["pending"]["token"])
                else:
                    display.recover("restore", state["pending"]["token"])
                return
            display.begin(action)
            signals.read()
            preselect = None


def fuzzel_choice(argv, rows, events, signals, pending):
    deadline = time.monotonic() + pending["remainingMs"] / 1000 if pending else None
    with subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as child:
        assert child.stdin is not None and child.stdout is not None
        child.stdin.write("\n".join(rows) + "\n")
        child.stdin.close()
        events.register(child.stdout, "fuzzel")
        try:
            while True:
                delay = max(0, deadline - time.monotonic()) if deadline else None
                notices = events.wait(delay)
                if deadline and time.monotonic() >= deadline:
                    return None, []
                if "fuzzel" in notices:
                    result = child.stdout.read(32).strip()
                    return (int(result) if result.isascii() and result.isdecimal() else None), []
                messages = signals.read() if "selector" in notices else []
                if "topology" in notices or any(word in ("toggle", "cycle", "status") for word in messages):
                    if "topology" in notices:
                        time.sleep(DEBOUNCE)
                    return None, messages or ["status"]
        finally:
            events.selector.unregister(child.stdout)
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    child.kill()
