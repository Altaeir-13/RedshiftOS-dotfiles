"""Shared projection transactions, hotplug and session recovery."""

import math
import os
import select
import subprocess
import sys
import time
import uuid
from contextlib import ExitStack
from dataclasses import asdict, replace
from functools import partial
from pathlib import Path

from hyprland import MonitorEvents
from instrumentation import mark
from runtime import preview_remaining, preview_time
from storage import (DEFAULTS, Paths, Signal, locked, read_confirmed, read_json, read_pending,
                     read_preferences, validate_connections, write_bytes, write_json)
from topology import (MODES, SCHEMA, DisplayError, Rule, arrange, connections, independent,
                      inferred_mode, json_rules, overlap_free, primary_output, snapshot, targets)

PREVIEW_SECONDS = 15
APPLY_DEADLINE = 30
SETTLE_SECONDS = 1.9
DEBOUNCE = 0.18
STATE_ERRORS = (OSError, ValueError, TypeError, KeyError, RecursionError, DisplayError)


def read_state(parser, path, default=None, issues=None, code=None):
    try:
        return parser(path)
    except STATE_ERRORS as error:
        if issues is not None:
            issues.append({"severity": "ERROR", "code": code, "message": f"{path.name}: {error}"})
        return default


def saved_geometry(monitors, confirmed):
    return {name: Rule.parse(item["rule"]) for name, item in (confirmed or {}).get("geometry", {}).items()
            if name in monitors and monitors[name].identity == item["identity"]}


class Display:
    def __init__(self, compositor):
        self.hypr = compositor
        self.paths = Paths(compositor)

    def settings(self, issues=None, *, pin=False, diagnose=False):
        prefs = read_state(read_preferences, self.paths.preferences, DEFAULTS, issues, "preferences")
        parser = partial(read_confirmed, allow_empty=True)
        saved = read_state(parser, self.paths.confirmed_view, None, issues, "persistence")
        first_read = saved is None and not self.paths.confirmed_view.exists()
        if first_read or diagnose:
            latest = read_state(read_confirmed, self.paths.confirmed, None, issues, "persistence")
            if first_read:
                saved = latest
                if pin:
                    self.save_view(saved)
        return prefs, saved or None

    def save_view(self, record):
        if record:
            local = {key: value for key, value in record.items() if key != "commits"}
            local["confirmed"] = json_rules(local["confirmed"])
        else:
            local = {"empty": True}
        write_json(self.paths.confirmed_view, local)

    def committed(self, pending):
        if not pending or pending["phase"] != "confirming":
            return None
        latest = read_state(read_confirmed, self.paths.confirmed)
        if latest and (latest["token"] == pending["token"]
                       or latest.get("commits", {}).get(self.hypr.instance) == pending["token"]):
            return latest
        return None

    def finish_confirmation(self, pending, record, *, keep_hold=False):
        if record["token"] != pending["token"]:
            # Another session confirmed after ours reached disk. Its durable
            # receipt proves our commit, while our own pending has the layout.
            previous = read_state(partial(read_confirmed, allow_empty=True), self.paths.confirmed_view)
            record = self.confirmation_record(pending, previous, record["history"])
        self.save_view(record)
        if not keep_hold:
            self.paths.hold.unlink(missing_ok=True)
        self.close_pending(pending)

    def recover_committed(self, prefs, pending, record, monitors):
        missing_output = bool(monitors and not any(mon.enabled and not mon.mirror for mon in monitors.values()))
        if missing_output:
            safe = self.safe_layout(prefs)
            write_bytes(self.paths.hold, b"1\n")
            self.overlay(safe)
            self.remember(safe)
        changed = connections(monitors) != pending["connections"]
        self.finish_confirmation(pending, record, keep_hold=changed)

    def pending(self):
        return read_state(read_pending, self.paths.pending)

    @staticmethod
    def eligible(inventory, prefs):
        return {name: mon for name, mon in inventory.items() if mon.physical or name in prefs["allow_virtual"]}

    def monitors(self, prefs):
        return self.eligible(self.hypr.monitors(), prefs)

    def status(self, *, diagnose=False):
        issues = []
        prefs, confirmed = self.settings(issues, diagnose=diagnose)
        pending = read_state(read_pending, self.paths.pending, None, issues, "transaction")
        mark("monitors.start")
        inventory = self.hypr.monitors()
        mark("monitors.ready")
        monitors = self.eligible(inventory, prefs)
        primary = primary_output(monitors, prefs, (pending or confirmed or {}).get("primary"))
        focused = next((mon.name for mon in independent(monitors) if mon.focused), None)
        available = {mode: bool(targets(mode, monitors, primary, prefs)) for mode in MODES}
        mirror_targets = targets("mirror", monitors, primary, prefs)
        ratios = [monitors[name].aspect() for name in mirror_targets]
        warning = bool(ratios and ratios[0] and any(ratio and abs(ratio - ratios[0]) > 0.025 for ratio in ratios[1:]))
        preview = None
        if pending and not self.committed(pending):
            remaining = max(0, math.ceil(preview_remaining(pending) * 1000))
            preview = {"mode": pending["mode"], "token": pending["token"], "phase": pending["phase"],
                       "remainingMs": remaining}
            if not remaining or pending["connections"] != connections(monitors):
                issues.append({"severity": "ERROR", "code": "transaction", "message": "Interrupted display preview."})
            elif diagnose:
                if self.worker_alive(preview["token"]):
                    issues.append({"severity": "WARN", "code": "preview", "message": "A display preview is pending."})
                else:
                    issues.append({"severity": "ERROR", "code": "transaction", "message": "The rollback worker is not running."})
        if diagnose:
            if not independent(monitors):
                issues.append({"severity": "ERROR", "code": "topology", "message": "No usable independent output."})
            if not overlap_free([mon.rule() for mon in independent(monitors)]):
                issues.append({"severity": "WARN", "code": "topology", "message": "Independent outputs overlap."})
            if any(mon.mirror and mon.mirror not in monitors for mon in monitors.values()):
                issues.append({"severity": "ERROR", "code": "topology", "message": "An eligible mirror source is missing."})
            if (confirmed and not pending and not self.paths.hold.exists()
                    and confirmed["connections"] == connections(monitors)
                    and not self.matches(monitors, confirmed["confirmed"])):
                issues.append({"severity": "WARN", "code": "topology",
                               "message": "Live topology differs from the last confirmed layout."})
        return {
            "schema": SCHEMA, "mode": inferred_mode(monitors, primary, prefs), "primary": primary, "focused": focused,
            "available": available, "mirrorAspectWarning": warning, "pending": preview,
            "confirmedMode": confirmed["mode"] if confirmed else None, "issues": issues,
            "monitors": [{**asdict(mon), "disabled": not mon.enabled, "operational": mon.operational,
                          "eligible": name in monitors} for name, mon in inventory.items()],
        }

    def diagnostics(self):
        issues = []
        version = None
        try:
            version = self.hypr.version()
            if not self.hypr.check_hook():
                issues.append({"severity": "WARN", "code": "hook",
                               "message": "Hyprland is missing the Redshift Display Lua integration."})
            issues.extend(self.status(diagnose=True)["issues"])
        except DisplayError as error:
            issues.append({"severity": "ERROR", "code": error.code, "message": str(error)})
            self.settings(issues)
            read_state(read_pending, self.paths.pending, None, issues, "transaction")
        parent = self.paths.confirmed.parent
        while not parent.exists() and parent != parent.parent:
            parent = parent.parent
        if not parent.is_dir() or not os.access(parent, os.W_OK | os.X_OK):
            issues.append({"severity": "ERROR", "code": "persistence", "message": f"State directory is not writable: {parent}."})
        return {"schema": SCHEMA, "version": version, "issues": issues}

    @staticmethod
    def matches(monitors, rules):
        return all(rule.name in monitors and rule.matches(monitors[rule.name]) for rule in rules)

    def wait_for(self, prefs, expected, predicate):
        deadline = time.monotonic() + SETTLE_SECONDS
        while True:
            current = self.monitors(prefs)
            if expected is not None and expected != connections(current):
                raise DisplayError("hotplug", "The connected outputs changed during the operation.")
            if predicate(current):
                return current
            if time.monotonic() >= deadline:
                raise DisplayError("verification", "Hyprland did not reach the requested monitor state.")
            time.sleep(0.075)

    def activate(self, prefs, monitors, rules):
        expected = connections(monitors)
        enabled = [rule for rule in rules if rule.enabled]
        activate = []
        for rule in enabled:
            old = monitors[rule.name]
            if not old.enabled or (old.mirror and (old.mirror != rule.mirror or not old.dpms)):
                activate.append(replace(rule, mirror="", x=None, y=None))
        self.hypr.apply(activate, auto=True)
        if activate:
            monitors = self.wait_for(prefs, expected, lambda current: all(
                current[rule.name].enabled and not current[rule.name].mirror and current[rule.name].width
                for rule in activate
            ))
        wake = [rule.name for rule in enabled if not monitors[rule.name].dpms]
        self.hypr.wake(wake)
        if wake or any(not monitors[rule.name].operational for rule in enabled):
            monitors = self.wait_for(prefs, expected, lambda current: all(
                current[rule.name].operational for rule in enabled
            ))
        return monitors

    def finish(self, prefs, monitors, rules, *, layout=False):
        expected = connections(monitors)
        enabled = [rule for rule in rules if rule.enabled]
        removing = any(not rule.enabled and monitors[rule.name].enabled for rule in rules)
        # Pin target coordinates before removing another head. An auto-positioned
        # output can move when its neighbor disappears even if it already matched.
        for mirror in (False, True):
            stage = [rule for rule in enabled if bool(rule.mirror) == mirror
                     and (not rule.matches(monitors[rule.name]) or (removing and not mirror and rule.x is not None))]
            if stage:
                self.hypr.apply(stage)
                monitors = self.wait_for(prefs, expected, lambda current: self.matches(current, stage))
        # Re-read the compositor immediately before disabling previously active outputs.
        monitors = self.wait_for(prefs, expected, lambda current: self.matches(current, enabled))
        if not independent({rule.name: monitors[rule.name] for rule in enabled}):
            raise DisplayError("verification", "No independently usable target. Previous outputs were kept enabled.")
        if layout and not overlap_free([monitors[rule.name].rule() for rule in enabled]):
            raise DisplayError("verification", "The independent output areas overlap.")
        disable = [rule for rule in rules if not rule.enabled and not rule.matches(monitors[rule.name])]
        if disable:
            self.hypr.apply(disable, safeguards=[rule.name for rule in enabled if not rule.mirror])
            monitors = self.wait_for(prefs, expected, lambda current: self.matches(current, rules))
        return monitors

    def apply_exact(self, prefs, monitors, rules):
        if self.matches(monitors, rules):
            return monitors
        return self.finish(prefs, self.activate(prefs, monitors, rules), rules)

    def project(self, mode, prefs, monitors, confirmed, primary):
        chosen = targets(mode, monitors, primary, prefs)
        if not chosen:
            raise DisplayError("unavailable", f"Projection mode {mode} is unavailable with these outputs.")
        saved = saved_geometry(monitors, confirmed)
        positions = {name: (rule.x, rule.y) for name, rule in saved.items()}
        hints = self.hypr.positions()
        source = primary if mode == "mirror" else None
        stage = []
        for name in chosen:
            base = saved.get(name, Rule(name)) if not monitors[name].operational else Rule(name)
            stage.append(replace(base, mirror=(source or "") if name != source else "", x=None, y=None))
        ready = self.activate(prefs, monitors, stage)
        rules = arrange(chosen, ready, monitors, hints, positions, source)
        return self.finish(prefs, ready, rules, layout=True)

    def seen(self):
        return read_state(lambda path: read_json(path, lambda value: validate_connections(value["outputs"])),
                          self.paths.seen)

    def remember(self, monitors):
        outputs = connections(monitors)
        if outputs != self.seen():
            write_json(self.paths.seen, {"outputs": outputs})

    def overlay(self, monitors):
        if not independent(monitors):
            self.paths.overlay.unlink(missing_ok=True)
            return
        lines = [str(SCHEMA)]
        for rule in snapshot(monitors):
            if rule.enabled:
                lines.append(f"{rule.name} 1 {rule.mirror or '-'} {rule.width} {rule.height} "
                             f"{rule.refresh:.5f} {rule.scale:.5f} {rule.transform} {rule.x} {rule.y}")
            else:
                lines.append(f"{rule.name} 0 - 0 0 0 0 0 0 0")
        write_bytes(self.paths.overlay, ("\n".join(lines) + "\n").encode("ascii"))

    def signal_change(self):
        for path in (self.paths.watch, self.paths.fallback):
            try:
                Signal.send(path, "status")
            except OSError:
                pass  # An optional selector may be closing.

    def start_worker(self, token):
        pipe_read, pipe_write = os.pipe()
        try:
            child = subprocess.Popen(
                [sys.executable, "-EsB", str(Path(__file__).with_name("cli.py")),
                 "--worker", token, str(pipe_write)],
                pass_fds=(pipe_write,), start_new_session=True,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            os.close(pipe_write)
            pipe_write = -1
            ready, _, _ = select.select([pipe_read], [], [], 1.5)
            if not ready or os.read(pipe_read, 1) != b"1":
                child.terminate()
                child.wait(timeout=1.0)
                raise DisplayError("rollback", "Could not arm the independent rollback process.")
        finally:
            os.close(pipe_read)
            if pipe_write != -1:
                os.close(pipe_write)

    def worker_alive(self, token):
        try:
            return Signal.send(self.paths.worker(token), None)
        except OSError:
            return False

    def arm(self, pending):
        # The compositor backup is deliberately later than the independent
        # worker. Rearm against the same deadline when Lua is reloaded.
        milliseconds = max(100, math.ceil(preview_remaining(pending) * 1000) + 800)
        self.hypr.evaluate(f"if RedshiftDisplay then RedshiftDisplay.arm({milliseconds}) end")

    def close_pending(self, pending):
        self.paths.pending.unlink(missing_ok=True)
        if pending:
            path = self.paths.worker(pending["token"])
            try:
                if not Signal.send(path):
                    path.unlink(missing_ok=True)
                self.paths.worker_lock(pending["token"]).unlink(missing_ok=True)
            except OSError:
                pass
        self.signal_change()

    def begin(self, mode):
        with locked(self.paths.lock):
            self.hypr.version()
            self.hypr.check_hook()
            try:
                prefs = read_preferences(self.paths.preferences)
            except STATE_ERRORS as error:
                raise DisplayError("preferences", f"Invalid preferences.json: {error}") from error
            pending = self.pending()
            _, confirmed = self.settings(pin=True)
            committed = self.committed(pending)
            if committed:
                self.finish_confirmation(pending, committed)
                _, confirmed = self.settings()
            elif self.paths.pending.exists():
                if (pending and pending["phase"] == "confirming" and preview_remaining(pending) > 0
                        and self.worker_alive(pending["token"])):
                    raise DisplayError("busy", "Confirm or revert the pending projection first.")
                self.revert(prefs, pending)
            before = self.monitors(prefs)
            primary = primary_output(before, prefs, (confirmed or {}).get("primary"))
            if not targets(mode, before, primary, prefs):
                raise DisplayError("unavailable", f"Projection mode {mode} is unavailable with these outputs.")
            if not independent(before):
                raise DisplayError("verification", "Run redshift-display --safe before starting a preview.")
            token = uuid.uuid4().hex
            before_rules = snapshot(before)
            transaction = {"token": token, "phase": "applying", "clock": "boottime",
                           "deadline": preview_time() + APPLY_DEADLINE, "mode": mode, "primary": primary,
                           "connections": connections(before), "before": json_rules(before_rules)}
            write_json(self.paths.pending, transaction)
            try:
                self.start_worker(token)
            except (OSError, DisplayError, subprocess.TimeoutExpired, KeyboardInterrupt):
                self.close_pending(transaction)
                raise
            try:
                self.arm(transaction)
                after = self.project(mode, prefs, before, confirmed, primary)
                self.remember(after)
                self.overlay(after)
                transaction.update(phase="confirming", deadline=preview_time() + PREVIEW_SECONDS,
                                   after=json_rules(snapshot(after)))
                write_json(self.paths.pending, transaction)
                self.arm(transaction)
                if not Signal.send(self.paths.worker(token)):
                    raise DisplayError("rollback", "The independent rollback process exited.")
            except (OSError, DisplayError, ValueError, KeyboardInterrupt):
                self.revert(prefs, {**transaction, "before": before_rules})
                raise
            self.signal_change()
            return token

    def confirm(self, token):
        with locked(self.paths.lock, 3):
            pending = self.pending()
            self.check_token(pending, token)
            if not pending or pending["phase"] != "confirming":
                raise DisplayError("no_preview", "There is no preview ready to confirm.")
            prefs, previous = self.settings()
            committed = self.committed(pending)
            if committed:
                self.finish_confirmation(pending, committed)
                return
            monitors = self.monitors(prefs)
            if (connections(monitors) != pending["connections"]
                    or not self.matches(monitors, pending["after"])
                    or preview_remaining(pending) <= 0):
                self.revert(prefs, pending)
                raise DisplayError("verification", "The preview expired or the monitors changed. Projection reverted.")
            # The session lock always precedes the shared state lock. A durable
            # receipt is written in the same replacement as the confirmed layout.
            with locked(self.paths.commit_lock, 3):
                latest = read_state(read_confirmed, self.paths.confirmed) or {}
                history = latest.get("history", []) + [{
                    "mode": pending["mode"], "time": time.time(),
                    "outputs": [rule.name for rule in pending["after"] if rule.enabled],
                }]
                record = self.confirmation_record(pending, previous, history[-10:])
                commits = latest.get("commits", {}).copy()
                commits.pop(self.hypr.instance, None)
                commits[self.hypr.instance] = pending["token"]
                record["commits"] = dict(list(commits.items())[-128:])
                write_json(self.paths.confirmed, {**record, "confirmed": json_rules(record["confirmed"])}, durable=True)
            self.finish_confirmation(pending, record)

    @staticmethod
    def confirmation_record(pending, previous, history):
        geometry = (previous or {}).get("geometry", {}).copy()
        for rules, update in ((pending["before"], True), (pending["after"], pending["mode"] == "extend")):
            usable = [rule for rule in rules if rule.enabled and not rule.mirror and rule.x is not None]
            for rule in usable:
                if (update and len(usable) > 1) or rule.name not in geometry:
                    geometry.pop(rule.name, None)
                    geometry[rule.name] = {"identity": pending["connections"][rule.name], "rule": asdict(rule)}
        return {"token": pending["token"], "mode": pending["mode"], "primary": pending["primary"],
                "connections": pending["connections"], "confirmed": pending["after"],
                "geometry": dict(list(geometry.items())[-128:]), "history": history}

    @staticmethod
    def check_token(pending, token):
        if token and (not pending or pending["token"] != token):
            raise DisplayError("no_preview", "This display preview has already ended.")

    def revert(self, prefs, pending):
        monitors = self.monitors(prefs)
        live = connections(monitors)
        if pending:
            # Restore the previous rules that still address the same displays.
            # A reused connector or a newly attached monitor keeps its live rule.
            previous = {rule.name: rule for rule in pending["before"]
                        if live.get(rule.name) == pending["connections"][rule.name]}
            rules = [replace(rule, mirror="", x=None, y=None)
                     if rule.mirror and rule.mirror not in previous else rule for rule in previous.values()]
        else:
            rules = []
        if any(rule.enabled and not rule.mirror for rule in rules):
            try:
                monitors = self.apply_exact(prefs, monitors, rules)
            except DisplayError:
                monitors = self.safe_layout(prefs)
        elif monitors:
            monitors = self.safe_layout(prefs)
        try:
            self.overlay(monitors)
            self.remember(monitors)
        finally:
            # Bookkeeping failures after video was restored must end the preview.
            self.close_pending(pending)

    def safe_layout(self, prefs, *, manual=False):
        try:
            self.paths.overlay.unlink(missing_ok=True)
        except OSError:
            pass  # Recovery must proceed even if runtime bookkeeping is unavailable.
        monitors = self.monitors(prefs)
        primary = primary_output(monitors, prefs)
        if independent(monitors) and not manual:
            return monitors
        names = sorted(monitors, key=lambda name: (name != primary, not monitors[name].operational, name))
        for name in names[:4]:
            try:
                if monitors[name].operational and not monitors[name].mirror:
                    return self.monitors(prefs)
                self.hypr.apply([Rule(name, scale=1, transform=0)], auto=True, preferred=True)
                ready = self.wait_for(prefs, None, lambda current: name in current and current[name].enabled
                                      and not current[name].mirror and current[name].width > 0)
                if not ready[name].dpms:
                    self.hypr.wake([name])
                return self.wait_for(prefs, None, lambda current: name in current and current[name].operational
                                     and not current[name].mirror)
            except DisplayError:
                continue
        raise DisplayError("verification", "No output could be recovered. Check the display cable or session.")

    def recover(self, action, token=None):
        with locked(self.paths.lock, 8):
            self.hypr.version()
            prefs, confirmed = self.settings()
            pending = self.pending()
            if action == "safe":
                safe = self.safe_layout(prefs, manual=True)
                try:
                    write_bytes(self.paths.hold, b"1\n")
                    self.overlay(safe)
                    self.remember(safe)
                finally:
                    self.close_pending(pending)
                return
            committed = self.committed(pending)
            if committed:
                self.recover_committed(prefs, pending, committed, self.monitors(prefs))
                pending = None
                _, confirmed = self.settings()
            self.check_token(pending, token)
            if pending or self.paths.pending.exists():
                self.revert(prefs, pending)
            elif confirmed:
                monitors = self.monitors(prefs)
                if not monitors:
                    raise DisplayError("unavailable", "There are no available outputs to restore.")
                self.replay(prefs, confirmed, monitors)
                self.paths.hold.unlink(missing_ok=True)
                self.signal_change()
            else:
                raise DisplayError("no_saved", "There is no confirmed configuration. Use redshift-display --safe.")

    def replay(self, prefs, confirmed, monitors):
        mode = confirmed["mode"]
        primary = primary_output(monitors, prefs, confirmed["primary"])
        chosen = targets(mode, monitors, primary, prefs)
        saved_outputs = {rule.name for rule in confirmed["confirmed"] if rule.enabled}
        if not chosen or (mode in ("external", "mirror") and confirmed["primary"] != primary):
            safe = self.safe_layout(prefs)
            self.overlay(safe)
            self.remember(safe)
            return
        try:
            if confirmed["connections"] == connections(monitors) and set(chosen) == saved_outputs and primary == confirmed["primary"]:
                after = self.apply_exact(prefs, monitors, confirmed["confirmed"])
            elif mode == inferred_mode(monitors, primary, prefs) and mode != "extend":
                after = monitors
            else:
                after = self.project(mode, prefs, monitors, confirmed, primary)
            self.overlay(after)
            self.remember(after)
        except DisplayError:
            if not independent(self.monitors(prefs)):
                self.overlay(self.safe_layout(prefs))
            raise

    def reconcile(self, source):
        with locked(self.paths.lock, 8):
            if source == "deadline" and not self.paths.pending.exists():
                return
            prefs, confirmed = self.settings()
            monitors = self.monitors(prefs)
            pending = self.pending()
            committed = self.committed(pending)
            if committed:
                self.recover_committed(prefs, pending, committed, monitors)
                return
            elif self.paths.pending.exists():
                if (not pending or pending["phase"] == "applying" or preview_remaining(pending) <= 0
                        or pending["connections"] != connections(monitors)
                        or not self.worker_alive(pending["token"])):
                    self.revert(prefs, pending)
                elif pending["phase"] == "confirming" and not self.matches(monitors, pending["after"]):
                    if source == "reload":
                        try:
                            self.overlay(self.apply_exact(prefs, monitors, pending["after"]))
                        except DisplayError:
                            self.revert(prefs, pending)
                    else:
                        self.revert(prefs, pending)
                if self.paths.pending.is_file() and source in ("reload", "deadline"):
                    self.arm(pending)
                self.signal_change()
                return
            changed = self.seen() != connections(monitors)
            if not monitors:
                self.paths.overlay.unlink(missing_ok=True)
                self.remember(monitors)
            elif (changed or source == "reload") and not any(mon.enabled and not mon.mirror for mon in monitors.values()):
                safe = self.safe_layout(prefs)
                if confirmed and confirmed["mode"] == "external":
                    write_bytes(self.paths.hold, b"1\n")
                self.overlay(safe)
                self.remember(safe)
            elif changed or source == "reload":
                _, confirmed = self.settings(pin=True)
                if confirmed and not self.paths.hold.exists():
                    self.replay(prefs, confirmed, monitors)
                elif changed:
                    self.remember(monitors)
            self.signal_change()

    def worker(self, token, ready_fd):
        with ExitStack() as stack:
            # Only the owner of this token may bind and clean up its FIFO.
            stack.enter_context(locked(self.paths.worker_lock(token)))
            pending = self.pending()
            if not pending or pending["token"] != token:
                return
            wake = stack.enter_context(Signal(self.paths.worker(token)))
            events = stack.enter_context(MonitorEvents(self.hypr))
            events.register(wake.fd, "wake")
            timer = None
            if hasattr(os, "timerfd_create"):
                try:
                    timer = os.timerfd_create(time.CLOCK_BOOTTIME, flags=os.TFD_CLOEXEC)
                except OSError:
                    pass
                if timer is not None:
                    stack.callback(os.close, timer)
                    events.register(timer, "deadline")
            os.write(ready_fd, b"1")
            os.close(ready_fd)
            retry = False
            while True:
                try:
                    with locked(self.paths.lock, APPLY_DEADLINE + 2):
                        pending = self.pending()
                        if not pending or pending["token"] != token:
                            return
                        prefs, _ = self.settings()
                        committed = self.committed(pending)
                        if committed:
                            self.recover_committed(prefs, pending, committed, self.monitors(prefs))
                            return
                        delay = preview_remaining(pending)
                        if (pending["phase"] == "applying" or delay <= 0 or retry
                                or pending["connections"] != connections(self.monitors(prefs))):
                            self.revert(prefs, pending)
                            return
                    if pending.get("clock") == "boottime":
                        if timer is None:
                            # Older Python on Linux has CLOCK_BOOTTIME but no timerfd.
                            # This bounded wait is only used during the temporary preview.
                            delay = min(delay, 1)
                        else:
                            os.timerfd_settime(timer, flags=os.TFD_TIMER_ABSTIME, initial=pending["deadline"])
                            delay = None
                    notified = events.wait(delay)
                    if "deadline" in notified:
                        os.read(timer, 8)
                    if "wake" in notified:
                        wake.read()
                    if "topology" in notified:
                        time.sleep(DEBOUNCE)
                except (DisplayError, OSError):
                    if retry:
                        raise
                    retry = True
                    time.sleep(0.4)
