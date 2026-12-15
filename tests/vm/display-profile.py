#!/usr/bin/env python3
"""Collect paired startup samples from an isolated compositor and its IPC log."""

import json
import os
import queue
import re
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

MARKER = re.compile(r"RD_PROFILE (\d+) ([\w.]+) (\d+)")
COUNTS = int(os.environ.get("DISPLAY_PROFILE_COUNT", "100"))
COLD = int(os.environ.get("DISPLAY_PROFILE_COLD", "3"))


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
    return {
        "ticks": int(stat[11]) + int(stat[12]),
        "rss_kib": int(re.search(r"^Rss:\s+(\d+)", memory, re.M)[1]),
        "pss_kib": int(re.search(r"^Pss:\s+(\d+)", memory, re.M)[1]),
    }


def idle(pid):
    before = usage(pid)
    start = time.monotonic()
    time.sleep(12)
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
        if any(point[0] == "qml.frame" for point in marks):
            break
        time.sleep(0.01)
    else:
        raise RuntimeError(f"No first frame for {frontend}; markers: {marks}")
    marks.extend(parse_markers(dispatch, offsets[0]) if dispatch.exists() else [])
    # After the frame, Escape closes the same surface in both versions.
    command("wtype", "-k", "Escape")
    events.take("closelayer")
    if not any(point[0] == "qml.state" for point in marks):
        # The optimized UI can render its disabled controls before state arrives.
        marks = parse_markers(log, offsets[1]) + [point for point in marks if point[2] != 0 and not point[0].startswith("qml.")]
        # Preserve only one instance of each timing marker.
        marks = list(dict.fromkeys(marks))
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


if __name__ == "__main__":
    bench(*map(Path, sys.argv[1:]))
