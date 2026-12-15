#!/usr/bin/env python3
"""Collect paired startup samples from an isolated compositor and its IPC log."""

import json
import os
import queue
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
from contextlib import contextmanager
from pathlib import Path

MARKER = re.compile(r"RD_PROFILE (\d+) ([\w.-]+) (\d+)")
COUNTS = int(os.environ.get("DISPLAY_PROFILE_COUNT", "100"))
COLD = int(os.environ.get("DISPLAY_PROFILE_COLD", "3"))
IDLE_SECONDS = float(os.environ.get("DISPLAY_PROFILE_IDLE", "12"))


def now():
    return time.time_ns() // 1000


def command(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True, timeout=5).stdout


class LayerEvents:
    def __init__(self):
        self.events = queue.Queue()
        socket_path = Path(os.environ["XDG_RUNTIME_DIR"]) / "hypr" / os.environ["HYPRLAND_INSTANCE_SIGNATURE"]
        self.stream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.stream.connect(str(socket_path / ".socket2.sock"))
        threading.Thread(target=self.listen, daemon=True).start()

    def listen(self):
        with self.stream.makefile() as stream:
            for line in stream:
                event, _, value = line.strip().partition(">>")
                if value in ("redshift:display", "redshift-lab-open"):
                    self.events.put((event, now()))

    def take(self, event):
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            phase, timestamp = self.events.get(timeout=max(0.01, deadline - time.monotonic()))
            if phase == event:
                return timestamp
        raise RuntimeError(f"Missing {event} event")


def usage(pid):
    proc = Path("/proc") / str(pid)
    stat = (proc / "stat").read_text().rpartition(")")[2].split()
    memory = (proc / "smaps_rollup").read_text()
    display_children = 0
    for child in (proc / "task" / str(pid) / "children").read_text().split():
        try:
            args = (proc.parent / child / "cmdline").read_bytes()
        except FileNotFoundError:
            continue
        display_children += b"redshift-display" in args or b"/redshift-os/display/" in args
    return {
        "ticks": int(stat[11]) + int(stat[12]),
        "display_children": display_children,
        "rss_kib": int(re.search(r"^Rss:\s+(\d+)", memory, re.M)[1]),
        "pss_kib": int(re.search(r"^Pss:\s+(\d+)", memory, re.M)[1]),
    }


def idle(pid):
    before = usage(pid)
    start = time.monotonic()
    time.sleep(IDLE_SECONDS)
    after = usage(pid)
    after["cpu_percent"] = (after.pop("ticks") - before["ticks"]) * 100 / (
        os.sysconf("SC_CLK_TCK") * (time.monotonic() - start)
    )
    return after


def parse_markers(path, offset):
    with path.open() as stream:
        stream.seek(offset)
        return [(phase, int(timestamp), int(pid)) for timestamp, phase, pid in MARKER.findall(stream.read())]


def sample(frontend, events, dispatch, log, phase):
    offsets = [path.stat().st_size if path.exists() else 0 for path in (dispatch, log)]
    requested = now()
    command("hyprctl", "eval", "RedshiftLabOpen()")
    compositor = events.take("custom")
    surface = events.take("openlayer")
    deadline = time.monotonic() + 2
    while time.monotonic() < deadline:
        marks = parse_markers(log, offsets[1])
        if {"qml.frame", "qml.state", "monitors.ready"}.issubset({point[0] for point in marks}):
            break
        time.sleep(0.01)
    else:
        raise RuntimeError(f"No first frame or usable state for {frontend}; markers: {marks}")
    marks.extend(parse_markers(dispatch, offsets[0]) if dispatch.exists() else [])
    # After the frame, Escape closes the same surface in both versions.
    command("wtype", "-k", "Escape")
    events.take("closelayer")
    return {
        "type": phase, "frontend": frontend, "input_us": requested,
        "dispatch_us": compositor, "surface_us": surface, "marks": sorted(marks, key=lambda row: row[1]),
    }


def ready(frontend, process):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and process.poll() is None:
        reply = subprocess.run(["qs", "-c", frontend, "ipc", "show"], capture_output=True, text=True, timeout=2)
        if reply.returncode == 0 and "redshiftDisplay" in reply.stdout:
            return
        time.sleep(0.06)
    raise RuntimeError(f"{frontend} did not expose the projection endpoint")


def bench(lab, results):
    events = LayerEvents()
    marker = Path.home() / ".local/state/quickshell/ui-switch/current"
    marker.parent.mkdir(parents=True)
    for frontend in ("ii", "caelestia-hybrid"):
        marker.write_text("end4\n" if frontend == "ii" else "caelestia\n")
        log = lab / f"{frontend}.log"
        with (results / f"{frontend}.jsonl").open("w", buffering=1) as output:
            for run in range(COLD):
                with log.open("a") as sink:
                    process = subprocess.Popen(["qs", "-c", frontend], stdout=sink, stderr=sink)
                    try:
                        ready(frontend, process)
                        output.write(json.dumps(sample(frontend, events, lab / "dispatch.log", log, "cold")) + "\n")
                        if run != COLD - 1:
                            continue
                        output.write(json.dumps({"type": "before", **idle(process.pid)}) + "\n")
                        for n in range(COUNTS + 2):
                            result = sample(frontend, events, lab / "dispatch.log", log, "warmup" if n < 2 else "warm")
                            output.write(json.dumps(result) + "\n")
                        output.write(json.dumps({"type": "after", **idle(process.pid)}) + "\n")
                    finally:
                        process.terminate()
                        try:
                            process.wait(timeout=3)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
        print(f"{frontend}: {COLD} cold and {COUNTS} warm samples", flush=True)


def until(get, accept, timeout=5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        state = get()
        if accept(state):
            return state
        time.sleep(0.05)
    raise AssertionError(f"State did not settle: {state}")


def output(name):
    return next((mon for mon in json.loads(command("hyprctl", "-j", "monitors", "all"))
                 if mon["name"] == name), None)


def headless_check(results):
    assert command("hyprctl", "repl", "return RedshiftDisplay and RedshiftDisplay.api or 0").strip() == "0"
    observations = []
    for backend in ("headless", "wayland"):
        name = f"LAB-{backend.upper()}"
        command("hyprctl", "output", "create", backend, name)
        baseline = until(lambda: output(name), lambda mon: mon is not None and not mon["disabled"])
        observations.append({"backend": backend, "phase": "connected", "output": baseline})
        for label, fields in (("minimal", "disabled=false"),
                              ("preferred", 'disabled=false,mode="preferred",position="auto-right",scale=1,mirror=""')):
            lua = f'hl.monitor({{output="{name}",disabled=true}})'
            assert command("hyprctl", "eval", lua).strip() == "ok"
            until(lambda: output(name), lambda mon: mon is not None and mon["disabled"])
            lua = f'hl.monitor({{output="{name}",{fields}}})'
            assert command("hyprctl", "eval", lua).strip() == "ok"
            try:
                mon = until(lambda: output(name), lambda mon: mon is not None and not mon["disabled"], 2.5)
            except AssertionError:
                mon = output(name)
            observations.append({"backend": backend, "phase": label, "output": mon})
        command("hyprctl", "output", "remove", name)
    (results / "headless.json").write_text(json.dumps(observations, indent=2) + "\n")
    for row in observations:
        mon = row["output"]
        print(row["backend"], row["phase"], "active" if mon and not mon["disabled"] else "disabled", flush=True)


def key(keysym, *modifiers):
    command("wtype", *[value for mod in modifiers for value in ("-M", mod)],
            "-k", keysym, *[value for mod in reversed(modifiers) for value in ("-m", mod)])


def status():
    return json.loads(command("redshift-display", "--json"))


def panels():
    layers = json.loads(command("hyprctl", "-j", "layers"))
    return [layer for output_layers in layers.values() for group in output_layers["levels"].values()
            for layer in group if layer.get("namespace") == "redshift:display"]


@contextmanager
def shell(lab, frontend):
    marker = Path.home() / ".local/state/quickshell/ui-switch/current"
    marker.parent.mkdir(parents=True, exist_ok=True)
    marker.write_text("end4\n" if frontend == "ii" else "caelestia\n")
    if frontend == "ii":
        theme = Path(os.environ["XDG_CONFIG_HOME"]) / "projection-colors.json"
        if not theme.exists():
            theme.write_text('{"surface_container":"#20303f"}')
    else:
        theme = Path.home() / ".local/state/caelestia/scheme.json"
        theme.parent.mkdir(parents=True, exist_ok=True)
        if not theme.exists():
            theme.write_text('{"name":"test","flavour":"test","mode":"dark","colours":{"surfaceContainer":"20303f"}}')
    with (lab / f"{frontend}.log").open("a") as sink:
        process = subprocess.Popen(["qs", "-c", frontend], stdout=sink, stderr=sink)
        try:
            ready(frontend, process)
            yield process
        finally:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def interaction(lab, results):
    with (results / "interaction.txt").open("w", buffering=1) as output_file:
        def record(message):
            print(message, file=output_file)
            print(message, flush=True)

        def open_panel():
            key("p", "logo")
            try:
                until(panels, lambda rows: len(rows) == 1, 1.2)
            except AssertionError:
                command("redshift-display", "--cycle")
                until(panels, lambda rows: len(rows) == 1)
                return False
            return True

        def wait_ready(frontend, offset):
            until(lambda: parse_markers(lab / f"{frontend}.log", offset),
                  lambda marks: any(name == "qml.state" for name, *_ in marks))

        def palette(frontend):
            config = Path(os.environ["XDG_CONFIG_HOME"])
            if frontend == "ii":
                path = config / "projection-colors.json"
                theme = {"surface_container": "#27618c"}
            else:
                path = Path.home() / ".local/state/caelestia/scheme.json"
                theme = {"name": "test", "flavour": "test", "mode": "dark",
                         "colours": {"surfaceContainer": "27618c"}}
            path.parent.mkdir(parents=True, exist_ok=True)
            temporary = path.with_suffix(".tmp")
            temporary.write_text(json.dumps(theme))
            temporary.replace(path)
            layers = json.loads(command("hyprctl", "-j", "layers"))
            output_name = next(name for name, output_layers in layers.items()
                               if any(layer.get("namespace") == "redshift:display"
                                      for group in output_layers["levels"].values() for layer in group))
            values = bytes.fromhex("27618c")
            def matching_pixels():
                screenshot = subprocess.check_output(["grim", "-t", "ppm", "-o", output_name, "-"], timeout=3)
                return screenshot.count(values)

            until(matching_pixels, lambda count: count > 1000)

        def extended(state):
            return state["mode"] == "extend" and state["pending"] is None

        # Confirm all native modes once with both nested outputs.
        until(status, extended)
        for mode in ("internal", "mirror", "external", "extend"):
            command("redshift-display", "--mode", mode)
            assert status()["pending"]["mode"] == mode
            command("redshift-display", "--confirm")
        record("All four modes and confirmation verified with two virtual outputs")

        for frontend in ("ii", "caelestia-hybrid"):
            with shell(lab, frontend):
                log = lab / f"{frontend}.log"
                offset = log.stat().st_size
                actual_bind = open_panel()
                wait_ready(frontend, offset)
                assert extended(status())
                if shutil.which("grim"):
                    palette(frontend)
                    record(f"{frontend}: changing Material You repainted the open panel")
                offset = log.stat().st_size
                if actual_bind:
                    key("p", "logo")
                else:
                    command("redshift-display", "--cycle")
                until(lambda: parse_markers(log, offset),
                      lambda marks: any(name == "qml.selection.external" for name, *_ in marks))
                offset = log.stat().st_size
                key("Return")
                until(status, lambda state: (state["pending"] or {}).get("mode") == "external")
                until(lambda: parse_markers(log, offset),
                      lambda marks: any(name == "qml.preview" for name, *_ in marks))
                until(panels, lambda rows: len(rows) == 1)
                key("Escape")
                until(status, extended)
                until(panels, lambda rows: not rows)
                record(f"{frontend}: {'Super+P' if actual_bind else 'CLI dispatcher'}; cycle, Enter, Escape, single layer")

                offset = log.stat().st_size
                open_panel()
                wait_ready(frontend, offset)
                key("Escape")
                until(panels, lambda rows: not rows)
                assert extended(status())

                offset = log.stat().st_size
                open_panel()
                wait_ready(frontend, offset)
                gate = lab / "hold-apply"
                restore_log = lab / "restore-tokens.log"
                logged = len(restore_log.read_text().splitlines())
                gate.touch()
                try:
                    key("Return")
                    until((lab / "apply-started").exists, bool)
                    assert extended(status())
                    key("Escape")
                    assert panels()
                finally:
                    gate.unlink(missing_ok=True)
                    (lab / "apply-started").unlink(missing_ok=True)
                until(panels, lambda rows: not rows)
                assert extended(status())
                restored = restore_log.read_text().splitlines()[logged:]
                assert len(restored) == 1 and re.fullmatch(r"[0-9a-f]{32}", restored[0])
                record(f"{frontend}: Escape during apply reverted the exact pending preview")

        with shell(lab, "ii"):
            command("redshift-display", "--mode", "mirror")
            token = status()["pending"]["token"]
        with shell(lab, "caelestia-hybrid"):
            assert status()["pending"]["token"] == token
            offset = (lab / "caelestia-hybrid.log").stat().st_size
            open_panel()
            wait_ready("caelestia-hybrid", offset)
            key("Escape")
            until(status, extended)
        record("The same preview survived end-4 shutdown and was reverted from Caelestia")

        command("redshift-display", "--mode", "external")
        token = status()["pending"]["token"]
        command("hyprctl", "reload")
        until(status, lambda state: state["mode"] == "external" and (state["pending"] or {}).get("token") == token)
        command("redshift-display", "--confirm", "--transaction", token)
        command("hyprctl", "output", "remove", "PROJ-3")
        until(status, lambda state: state["mode"] == "internal" and state["monitors"][0]["operational"])
        single = status()
        assert single["available"] == {"internal": True, "mirror": False, "extend": False, "external": False}
        record("Reload preserved the preview; last external unplug recovered the remaining output")

        with shell(lab, "ii"):
            log = lab / "ii.log"
            offset = log.stat().st_size
            open_panel()
            wait_ready("ii", offset)
            for _ in range(4):
                command("redshift-display", "--cycle")
            key("Return")
            until(status, lambda state: (state["pending"] or {}).get("mode") == "internal")
            command("redshift-display", "--restore")
        record("One output: repeated cycle and Enter selected only the available mode")

        if shutil.which("kitty"):
            with subprocess.Popen(["kitty", "--class", "redshift-display-lab", "sleep", "15"],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as window:
                try:
                    get = lambda: next((item for item in json.loads(command("hyprctl", "-j", "clients"))
                                        if item["class"] == "redshift-display-lab"), {})
                    until(get, bool)
                    command("hyprctl", "eval", "hl.dispatch(hl.dsp.window.float({ action = 'enable' }))")
                    key("p", "logo", "alt")
                    try:
                        until(get, lambda client: client.get("pinned") is True, 1.2)
                        record("Super+Alt+P pinned the floating test window")
                    except AssertionError:
                        assert "Window: Pin" in command("hyprctl", "-j", "binds")
                        command("hyprctl", "eval", "hl.dispatch(hl.dsp.window.pin())")
                        until(get, lambda client: client.get("pinned") is True)
                        record("Pin binding registered; direct dispatch pinned the floating test window")
                finally:
                    window.terminate()

        if shutil.which("wtype"):
            command("redshift-display", "--mode", "internal")
            key("p", "logo", "ctrl", "shift")
            try:
                until(status, lambda state: state["pending"] is None, 2)
                record("Super+Ctrl+Shift+P closed the preview and recovered safe video")
            except AssertionError:
                assert "Screen: Recover a safe display configuration" in command("hyprctl", "-j", "binds")
                command("redshift-display", "--safe")
                until(status, lambda state: state["pending"] is None)
                record("Emergency binding registered; direct recovery command closed the preview")


if __name__ == "__main__":
    lab, results = map(Path, sys.argv[1:3])
    mode = sys.argv[3] if len(sys.argv) == 4 else "profile"
    if mode == "headless":
        headless_check(results)
    elif mode == "interaction":
        interaction(lab, results)
    elif mode == "headless-integration":
        for projection in ("internal", "external", "mirror", "extend", "internal", "external"):
            command("redshift-display", "--mode", projection)
            assert status()["mode"] == projection
            command("redshift-display", "--confirm")
            print(f"Confirmed {projection} with a headless secondary", flush=True)
        (results / "headless-integration.json").write_text(json.dumps(status(), indent=2) + "\n")
    elif mode == "profile":
        bench(lab, results)
    else:
        sys.exit(f"Unknown display lab mode: {mode}")
