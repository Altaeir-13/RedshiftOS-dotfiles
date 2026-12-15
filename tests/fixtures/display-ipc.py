#!/usr/bin/env python3
"""Executable IPC doubles for the Display integration tests."""
import fcntl
import json
import os
import re
import sys
import time
from pathlib import Path

root = Path(os.environ["DISPLAY_MOCK_ROOT"])
tool = Path(sys.argv[0]).name
args = sys.argv[1:]
with (root / "calls").open("a") as log:
    print(json.dumps([tool, *args]), file=log)

if tool == "qs":
    config = args[1]
    (root / "qs-socket").write_text(os.environ.get("WAYLAND_DISPLAY", ""))
    names = (root / "frontends").read_text().split()
    if config in names:
        print("ok")
        sys.exit(0)
    sys.exit(1)

if tool == "fuzzel":
    with (root / "rows").open("a") as output:
        output.write(sys.stdin.read())
    while not (root / "choice").exists():
        time.sleep(0.03)
    choice = (root / "choice").read_text()
    (root / "choice").unlink()
    print(choice)
    sys.exit(0)

if args == ["-j", "instances"]:
    print(json.dumps([{"instance": sig, "wl_socket": f"wayland-{i}"}
                      for i, sig in enumerate((root / "instances").read_text().split(), 1)]))
    sys.exit(0)

assert args[:2] == ["-i", os.environ["HYPRLAND_INSTANCE_SIGNATURE"]]
args = args[2:]
if (root / "ipc_fail").exists():
    sys.exit("compositor unavailable")
if args == ["-j", "version"]:
    print(json.dumps({"version": (root / "version").read_text().strip()}))
elif args[0] == "repl":
    print((root / "positions").read_text() if "positions()" in args[1] else "1")
else:
    state = root / "outputs"
    with (root / "output-lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        rows = json.loads(state.read_text())
        if args == ["-j", "monitors", "all"]:
            print(json.dumps(rows))
            sys.exit(0)
        assert args[0] == "eval"
        command = args[1]
        outputs = {row["name"]: row for row in rows}
        removed = root / "disconnect_on_enable"
        for name, pairs in re.findall(r'\{output="([^"]+)",([^}]+)\}', command):
            if name not in outputs:
                continue
            attributes = {}
            for key, quoted, plain in re.findall(r'(\w+)=(?:"([^"]*)"|([^,]+))', pairs):
                attributes[key] = plain or quoted
            row = outputs[name]
            disabled = attributes.get("disabled") == "true"
            if not disabled and removed.exists() and removed.read_text() == name:
                rows.remove(row)
                removed.unlink()
                continue
            if not disabled and row["disabled"] and (root / "refuse_enable").exists():
                continue
            row["disabled"] = disabled
            source = attributes.get("mirror")
            row["mirrorOf"] = str(outputs[source]["id"]) if source else "none"
            if not disabled and not row["width"]:
                preferred = row["availableModes"][0].rstrip("Hz")
                dims, refresh = preferred.split("@")
                row["width"], row["height"] = map(int, dims.split("x"))
                row["refreshRate"] = float(refresh)
            if "transform" in attributes:
                row["transform"] = int(attributes["transform"])
            if "scale" in attributes:
                row["scale"] = float(attributes["scale"])
            position = attributes.get("position")
            if position and position != "auto-right":
                row["x"], row["y"] = map(int, position.split("x"))
        for name in re.findall(r'action="enable", monitor="([^"]+)"', command):
            outputs[name]["dpmsStatus"] = True
        assert not rows or any(not row["disabled"] for row in rows), "all remaining outputs were disabled"
        temp = root / "outputs.tmp"
        temp.write_text(json.dumps(rows))
        temp.replace(state)
        barrier = root / "pause_after_disable"
        pause = barrier.exists() and f'output="{barrier.read_text()}",disabled=true' in command
    if pause:
        (root / "modeset_applied").touch()
        deadline = time.monotonic() + 5
        while not (root / "resume_ipc").exists() and time.monotonic() < deadline:
            time.sleep(0.01)
    print("ok")
