"""Bounded Hyprland command IPC and on-demand event subscriptions."""

import json
import os
import re
import selectors
import socket
import subprocess
from pathlib import Path

from topology import DisplayError, Rule, inventory, name_ok

from runtime import session_runtime, valid_signature
MIN_VERSION = (0, 57, 2)
IPC_TIMEOUT = 1.5


def command(argv, *, timeout=IPC_TIMEOUT, env=None):
    try:
        return subprocess.run(argv, capture_output=True, text=True, encoding="utf-8", errors="replace",
                              timeout=timeout, check=False, env=env)
    except FileNotFoundError as error:
        raise DisplayError("dependency", f"{argv[0]} is not installed.") from error
    except (OSError, subprocess.TimeoutExpired) as error:
        raise DisplayError("ipc", f"Could not communicate with {argv[0]} ({type(error).__name__}).") from error


def decoded_json(output):
    try:
        return json.loads(output)
    except (ValueError, RecursionError) as error:
        raise DisplayError("ipc", "Hyprland returned malformed JSON.") from error


class Hyprland:
    def __init__(self, instance=None):
        self.runtime = Path(session_runtime())
        self.instance = instance or os.environ.get("HYPRLAND_INSTANCE_SIGNATURE") or self.resolve_instance()
        if not valid_signature(self.instance):
            raise DisplayError("instance", "Invalid Hyprland instance signature.")
        os.environ["HYPRLAND_INSTANCE_SIGNATURE"] = self.instance

    @staticmethod
    def instances():
        result = command(["hyprctl", "-j", "instances"])
        if result.returncode:
            raise DisplayError("ipc", "Could not list sessions with hyprctl.")
        instances = decoded_json(result.stdout)
        if not isinstance(instances, list):
            raise DisplayError("ipc", "Hyprland returned an invalid session list.")
        return [row for row in instances if isinstance(row, dict) and valid_signature(row.get("instance"))]

    @staticmethod
    def resolve_instance():
        instances = Hyprland.instances()
        if len(instances) == 1:
            return instances[0]["instance"]
        raise DisplayError("instance", "Select the Hyprland session with --instance (hyprctl instances).")

    def wayland_environment(self):
        # The legacy Quickshell IPC filters by the caller's Wayland display.
        # Fuzzel must also connect to the explicitly selected compositor.
        for instance in self.instances():
            display = instance.get("wl_socket")
            if instance["instance"] == self.instance and valid_signature(display):
                env = dict(os.environ, WAYLAND_DISPLAY=display)
                env.pop("DISPLAY", None)
                env.pop("WAYLAND_SOCKET", None)
                return env
        raise DisplayError("instance", "Could not identify the Wayland socket of the selected Hyprland session.")

    def ctl(self, *args):
        result = command(["hyprctl", "-i", self.instance, *args])
        if result.returncode:
            raise DisplayError("ipc", (result.stderr or result.stdout).strip()[:240] or "Hyprland IPC failed.")
        return result.stdout.strip()

    def monitors(self):
        try:
            return inventory(decoded_json(self.ctl("-j", "monitors", "all")))
        except ValueError as error:
            raise DisplayError("ipc", str(error)) from error

    def version(self):
        data = decoded_json(self.ctl("-j", "version"))
        version = (data.get("version") or data.get("tag")) if isinstance(data, dict) else None
        match = re.match(r"^v?(\d+)\.(\d+)\.(\d+)", version or "") if isinstance(version, str) else None
        if not match or tuple(map(int, match.groups())) < MIN_VERSION:
            raise DisplayError("version", "Redshift Display requires Hyprland 0.57.2 or newer with Lua.")
        return version

    def evaluate(self, source):
        response = self.ctl("eval", source)
        if response != "ok":
            code = "version" if "only supported with the lua config" in response else "ipc"
            raise DisplayError(code, response[:240] or "Hyprland did not acknowledge the Lua request.")

    def check_hook(self):
        response = self.ctl("repl", 'assert(type(hl.monitor) == "function"); return RedshiftDisplay and RedshiftDisplay.api or 0')
        if response not in ("0", "1"):
            raise DisplayError("version", "The active Hyprland session must use the Lua configuration.")
        return response == "1"

    def positions(self):
        reply = self.ctl("repl", 'RedshiftDisplay and RedshiftDisplay.positions() or ""')
        positions = {}
        for line in reply.splitlines():
            match = re.fullmatch(r"([A-Za-z0-9._-]+) (-?\d{1,6}) (-?\d{1,6})", line)
            if match and name_ok(match[1]) and all(abs(int(match[index])) <= 262144 for index in (2, 3)):
                positions[match[1]] = (int(match[2]), int(match[3]))
        return positions

    def apply(self, rules, *, auto=False, preferred=False, safeguards=()):
        if not rules:
            return
        tables = []
        for rule in rules:
            Rule.parse(vars(rule))
            fields = [f'output="{rule.name}"', f"disabled={str(not rule.enabled).lower()}",
                      f'mirror="{rule.mirror}"']
            if preferred:
                fields.append('mode="preferred"')
            elif rule.width and rule.height and rule.refresh:
                fields.append(f'mode="{rule.width}x{rule.height}@{rule.refresh:.5f}"')
            if rule.scale:
                fields.append(f"scale={rule.scale:.5f}")
            if rule.transform is not None:
                fields.append(f"transform={rule.transform}")
            if rule.x is not None:
                fields.append(f'position="{rule.x}x{rule.y}"')
            elif auto:
                fields.append('position="auto-right"')
            tables.append("{" + ",".join(fields) + "}")
        batch = "{" + ",".join(tables) + "}"
        guard = ""
        if safeguards:
            if not all(name_ok(name) for name in safeguards):
                raise DisplayError("ipc", "Invalid connector for the output safeguard.")
            allowed = ",".join(f'["{name}"]=true' for name in safeguards)
            guard = (
                f"local targets={{{allowed}}}; local usable=false; "
                "for _,m in ipairs(hl.get_monitors({all=true})) do "
                "if targets[m.name] and m.enabled and m.dpms_status and not m.is_mirror "
                "and m.size.width>0 and m.size.height>0 then usable=true; break end end; "
                'assert(usable,"No live projection target"); '
            )
        self.evaluate(
            f"{guard}local rules={batch}; "
            "if RedshiftDisplay then RedshiftDisplay.apply(rules) "
            "else for _, rule in ipairs(rules) do hl.monitor(rule) end end"
        )

    def wake(self, names):
        if not names:
            return
        if not all(name_ok(name) for name in names):
            raise DisplayError("ipc", "Invalid connector for DPMS.")
        self.evaluate("; ".join(f'hl.dispatch(hl.dsp.dpms({{action="enable", monitor="{name}"}}))'
                                for name in names))


class MonitorEvents:
    """Listen to compositor events and DRM hotplug while somebody needs updates."""

    def __init__(self, compositor):
        self.selector = selectors.DefaultSelector()
        self.sources = []
        self.partial = b""
        try:
            stream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            self.sources.append(stream)
            stream.settimeout(0.25)
            stream.connect(str(compositor.runtime / "hypr" / compositor.instance / ".socket2.sock"))
            stream.setblocking(False)
            self.selector.register(stream, selectors.EVENT_READ, "hypr")
        except OSError:
            pass
        # Hyprland 0.57 only emits monitoradded for enabled heads.
        try:
            drm = socket.socket(socket.AF_NETLINK, socket.SOCK_DGRAM, 15)  # NETLINK_KOBJECT_UEVENT
            self.sources.append(drm)
            drm.bind((0, 1))
            drm.setblocking(False)
            self.selector.register(drm, selectors.EVENT_READ, "drm")
        except OSError:
            pass

    def register(self, fd, name):
        self.selector.register(fd, selectors.EVENT_READ, name)

    def wait(self, seconds):
        notices = set()
        for key, _ in self.selector.select(seconds):
            if key.data == "hypr":
                data = key.fileobj.recv(65536)
                if not data:
                    self.selector.unregister(key.fileobj)
                    continue
                *lines, self.partial = (self.partial + data).split(b"\n")
                if any(line.partition(b">>")[0] in (b"monitoradded", b"monitorremoved", b"configreloaded")
                       for line in lines):
                    notices.add("topology")
            elif key.data == "drm":
                event, sender = key.fileobj.recvfrom(16384)
                if sender[0] == 0 and b"SUBSYSTEM=drm" in event.split(b"\0"):
                    notices.add("topology")
            else:
                notices.add(key.data)
        return notices

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.selector.close()
        for source in self.sources:
            source.close()
