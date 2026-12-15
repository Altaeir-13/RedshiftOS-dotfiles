"""Integration tests exercising the installed entry point against mock IPC."""
import json
import os
import signal
import socket
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
DISPLAY = REPO / "dots/.local/bin/redshift-display"
IPC = REPO / "tests/fixtures/display-ipc.py"
MODES = ("internal", "mirror", "extend", "external")


def monitor(name, index, *, x=0, y=0, width=1920, height=1080, hz=60, scale=1, rotation=0,
            enabled=True, backend="drm"):
    return dict(name=name, id=index, x=x, y=y, width=width, height=height, refreshRate=hz,
                scale=scale, transform=rotation, disabled=not enabled, dpmsStatus=True, mirrorOf="none",
                focused=index == 0, availableModes=[f"{width}x{height}@{hz}Hz"],
                description=f"Model {index}", hardwareDetails={"backend": backend})


class DisplayTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="rd-test-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bin = self.root / "bin"
        self.home = self.root / "home"
        runtime = self.root / "run"
        for directory in (self.bin, self.home, runtime):
            directory.mkdir(mode=0o700)
        for executable in ("hyprctl", "qs", "fuzzel"):
            (self.bin / executable).symlink_to(IPC)
        self.env = {**os.environ, "PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.home),
                    "XDG_CONFIG_HOME": str(self.home / ".config"), "XDG_STATE_HOME": str(self.home / "state"),
                    "XDG_RUNTIME_DIR": str(runtime), "XDG_DATA_HOME": str(self.home / "data"),
                    "XDG_BIN_HOME": str(self.bin), "HYPRLAND_INSTANCE_SIGNATURE": "test-session",
                    "DISPLAY_MOCK_ROOT": str(self.root)}
        self.runtime = runtime / "redshift-display/test-session"
        self.pending = self.runtime / "pending.json"
        self.confirmed = self.home / "state/redshift/display/confirmed.json"
        self.preferences = self.home / ".config/redshift/display/preferences.json"
        self.write("positions", "")
        self.write("version", "0.57.2")
        self.write("instances", "test-session")
        self.write("frontends", "ii")
        self.addCleanup(self.revert_pending)

    def revert_pending(self):
        if self.pending.is_file():
            self.call("--restore", expect=None)
        if self.runtime.exists():
            end = time.monotonic() + 1
            while list(self.runtime.glob("preview-*.fifo")) and time.monotonic() < end:
                time.sleep(0.02)

    def wait_until(self, predicate, seconds=5):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if predicate():
                return
            time.sleep(0.02)
        self.assertTrue(predicate())

    def pause_after_modeset(self):
        self.write("pause_after_disable", "eDP-2")
        process = subprocess.Popen([str(DISPLAY), "--mode", "external"], env=self.env,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(process.wait, 6)
        self.addCleanup((self.root / "resume_ipc").touch)
        self.wait_until((self.root / "modeset_applied").exists)
        return process

    def worker_pid(self, process):
        task = Path(f"/proc/{process.pid}/task/{process.pid}/children")
        for pid in map(int, task.read_text().split()):
            try:
                args = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")
            except FileNotFoundError:
                continue
            if b"--worker" in args:
                return pid
        self.fail("The rollback worker is not a child of the transaction")

    def write(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def outputs(self, *outputs):
        temporary = self.root / "new-outputs"
        temporary.write_text(json.dumps(outputs))
        temporary.replace(self.root / "outputs")

    def pair(self, external="HDMI-A-2", **kwargs):
        self.outputs(monitor("eDP-2", 0), monitor(external, 1, x=1920, **kwargs))

    def call(self, *arguments, expect=0, env=None):
        result = subprocess.run([str(DISPLAY), *arguments], env=env or self.env, capture_output=True,
                                text=True, timeout=12)
        if expect is not None:
            self.assertEqual(result.returncode, expect, (arguments, result.stdout, result.stderr))
        return result

    def json(self, *arguments, expect=0, env=None):
        return json.loads(self.call("--json", *arguments, expect=expect, env=env).stdout)

    def other_session(self, name="second-session"):
        root = self.root / name
        root.mkdir()
        for filename in ("positions", "version", "instances", "frontends", "outputs"):
            (root / filename).write_bytes((self.root / filename).read_bytes())
        return {**self.env, "HYPRLAND_INSTANCE_SIGNATURE": name, "DISPLAY_MOCK_ROOT": str(root)}

    def calls(self, tool=None):
        calls = [json.loads(line) for line in (self.root / "calls").read_text().splitlines()]
        return [args for args in calls if tool is None or args[0] == tool]

    def apply(self, mode, confirm=True):
        reply = self.json("--mode", mode)
        status = self.json()
        self.assertEqual(status["pending"]["token"], reply["token"])
        self.assertEqual(status["mode"], mode)
        self.assertEqual(status["pending"]["phase"], "confirming")
        self.assertLessEqual(status["pending"]["remainingMs"], 15000)
        if confirm:
            self.json("--confirm", "--transaction", status["pending"]["token"])
        return status

    def prefs(self, **data):
        self.write(self.preferences, json.dumps({"schema": 1, **data}))

    def test_integrated_only_and_excluded_virtual(self):
        self.outputs(monitor("LVDS-2", 0), monitor("HEADLESS-9", 1, backend="headless"))
        state = self.json("--list")
        self.assertEqual(state["primary"], "LVDS-2")
        self.assertEqual(state["available"], dict(internal=True, mirror=False, extend=False, external=False))
        self.assertIn("excluded", self.call("--list").stdout)
        self.assertEqual(self.json("--mode", "external", expect=4)["error"]["code"], "unavailable")
        self.apply("internal")
        self.prefs(allow_virtual=["HEADLESS-9"])
        self.assertTrue(self.json()["available"]["extend"])

    def test_external_enable_precedes_disable_and_wakes_dpms(self):
        external = monitor("HDMI-A-2", 1, enabled=False)
        external["dpmsStatus"] = False
        self.outputs(monitor("eDP-2", 0), external)
        self.apply("external")
        actions = [args[-1] for args in self.calls("hyprctl") if "eval" in args]
        enable = next(i for i, item in enumerate(actions) if 'output="HDMI-A-2",disabled=false' in item)
        wake = next(i for i, item in enumerate(actions) if 'action="enable", monitor="HDMI-A-2"' in item)
        disable = next(i for i, item in enumerate(actions) if 'output="eDP-2",disabled=true' in item)
        self.assertLess(enable, wake)
        self.assertLess(wake, disable)

    def test_desktop_primary_and_selected_externals(self):
        self.outputs(monitor("DP-3", 0, x=1920), monitor("HDMI-A-7", 1),
                     monitor("DP-9", 2, x=-1920))
        self.assertEqual(self.json()["primary"], "HDMI-A-7")
        self.prefs(primary="DP-3", external=["DP-9"])
        status = self.apply("external")
        self.assertEqual(status["primary"], "DP-3")
        self.assertEqual([mon["name"] for mon in status["monitors"] if mon["operational"]], ["DP-9"])
        self.assertEqual(len([mon for mon in self.apply("extend")["monitors"] if mon["enabled"]]), 3)

    def test_native_mirror_mixed_formats_and_unmirror(self):
        self.pair("DP-7", width=2560, height=1600, hz=143.97)
        status = self.apply("mirror")
        external, internal = status["monitors"]
        self.assertTrue(status["mirrorAspectWarning"])
        self.assertEqual((external["width"], external["height"], external["refresh"]), (2560, 1600, 143.97))
        self.assertEqual(external["mirror"], internal["name"])
        self.assertTrue(all(not mon["mirror"] for mon in self.apply("extend")["monitors"]))

    def test_extend_keeps_custom_geometry_and_repairs_overlaps(self):
        self.outputs(monitor("DSI-2", 0, width=2250, height=1500, scale=1.5),
                     monitor("DP-8", 1, width=1920, height=1200, scale=1.25, rotation=1, enabled=False),
                     monitor("DP-9", 2, enabled=False))
        self.write("positions", "DP-8 -960 0\nDP-9 900 0\n")
        self.apply("internal")
        state = self.apply("extend")
        positions = {mon["name"]: (mon["x"], mon["y"], mon["scale"], mon["transform"])
                     for mon in state["monitors"]}
        self.assertEqual(positions["DP-8"], (-960, 0, 1.25, 1))
        self.assertEqual(positions["DP-9"][:2], (1500, 0))
        self.apply("mirror")
        self.assertEqual({mon["name"]: (mon["x"], mon["y"], mon["scale"], mon["transform"])
                          for mon in self.apply("extend")["monitors"]}, positions)

    def test_transitions_all_pairs(self):
        self.pair()
        # Every ordered transition appears once.
        for mode in ("internal", "mirror", "internal", "extend", "internal", "external", "mirror",
                     "extend", "mirror", "external", "extend", "external", "internal"):
            self.apply(mode)
        saved = json.loads(self.confirmed.read_text())
        self.assertEqual(len(saved["history"]), 10)
        self.assertEqual(self.confirmed.stat().st_mode & 0o777, 0o600)

    def test_hotplug_during_activation_keeps_current_output(self):
        self.pair(enabled=False)
        self.write("disconnect_on_enable", "HDMI-A-2")
        self.assertEqual(self.json("--mode", "external", expect=6)["error"]["code"], "hotplug")
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.json()["mode"], "internal")

    def test_last_external_removed_recovers_and_does_not_switch_on_reconnect(self):
        self.pair()
        self.apply("external")
        integrated = monitor("eDP-2", 0, enabled=False)
        self.outputs(integrated)
        self.call("--event", "hotplug")
        self.assertTrue(self.json()["monitors"][0]["operational"])
        integrated["disabled"] = False
        self.outputs(integrated, monitor("HDMI-A-2", 1, enabled=False))
        self.call("--event", "hotplug")
        self.assertEqual(self.json()["mode"], "internal")
        self.assertEqual(self.json()["confirmedMode"], "external")

    def test_plug_during_preview_invalidates_its_token(self):
        self.pair()
        preview = self.apply("mirror", confirm=False)["pending"]
        self.outputs(monitor("eDP-2", 0), monitor("HDMI-A-2", 1, x=1920), monitor("DP-9", 2, x=3840))
        self.call("--event", "hotplug")
        self.assertFalse(self.pending.exists())
        self.call("--confirm", "--transaction", preview["token"], expect=4)

    def test_hotplug_restores_old_outputs_instead_of_leaving_external_preview(self):
        self.outputs(monitor("eDP-2", 0), monitor("HDMI-A-2", 1, x=1920, enabled=False))
        preview = self.apply("external", confirm=False)["pending"]
        self.outputs(monitor("eDP-2", 0, enabled=False), monitor("HDMI-A-2", 1),
                     monitor("DP-8", 2, x=3840))
        self.call("--event", "hotplug")
        self.call("--confirm", "--transaction", preview["token"], expect=4)
        enabled = {mon["name"] for mon in self.json()["monitors"] if mon["operational"]}
        self.assertEqual(enabled, {"eDP-2", "DP-8"})
        self.assertFalse(self.confirmed.exists())

    def test_mirror_source_unplug_during_concurrent_confirmation_and_hotplug(self):
        self.pair()
        token = self.apply("mirror", confirm=False)["pending"]["token"]
        sink = monitor("HDMI-A-2", 1)
        sink["mirrorOf"] = "0"
        self.outputs(sink)
        with subprocess.Popen([str(DISPLAY), "--confirm", "--transaction", token], env=self.env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as confirm:
            self.call("--event", "hotplug")
            confirm.communicate(timeout=6)
        self.assertIn(confirm.returncode, (4, 6))
        self.assertFalse(self.confirmed.exists())
        self.assertFalse(self.pending.exists())
        self.assertTrue(self.json()["monitors"][0]["operational"])
        self.assertEqual(self.json()["monitors"][0]["mirror"], "")

    def test_hotplug_does_not_replay_rules_onto_a_different_display_on_same_connector(self):
        self.pair(enabled=False)
        self.apply("external", confirm=False)
        replacement = monitor("HDMI-A-2", 1, width=2560, height=1440, x=1920)
        replacement["serial"] = "replacement"
        self.outputs(monitor("eDP-2", 0, enabled=False), replacement)
        self.call("--event", "hotplug")
        layout = {mon["name"]: mon for mon in self.json()["monitors"]}
        self.assertTrue(layout["eDP-2"]["operational"])
        self.assertTrue(layout["HDMI-A-2"]["operational"])
        self.assertEqual(layout["HDMI-A-2"]["width"], 2560)

    def test_worker_recovers_after_backend_is_killed_between_modeset_and_ack(self):
        self.pair()
        apply = self.pause_after_modeset()
        self.assertEqual(json.loads(self.pending.read_bytes())["phase"], "applying")
        apply.kill()
        apply.wait(timeout=5)
        self.wait_until(lambda: not self.pending.exists())
        self.assertEqual(self.json()["mode"], "extend")

    def test_duplicate_worker_cannot_steal_the_live_rollback_fifo(self):
        self.pair()
        token = self.apply("mirror", confirm=False)["pending"]["token"]
        fifo = self.runtime / f"preview-{token}.fifo"
        inode = fifo.stat().st_ino
        self.call("--worker", token, "3", expect=5)
        self.assertEqual(fifo.stat().st_ino, inode)
        self.call("--restore", "--transaction", token)
        self.assertFalse(self.pending.exists())

    def test_reload_rearms_preview_then_recovers_if_worker_is_killed(self):
        self.pair()
        apply = self.pause_after_modeset()
        pid = self.worker_pid(apply)
        (self.root / "resume_ipc").touch()
        self.assertEqual(apply.wait(timeout=5), 0)
        initial = self.json()["pending"]
        self.call("--event", "reload")
        self.assertEqual(self.json()["pending"]["token"], initial["token"])
        arms = [call[-1] for call in self.calls("hyprctl") if "RedshiftDisplay.arm(" in call[-1]]
        self.assertGreaterEqual(len(arms), 3)
        os.kill(pid, signal.SIGKILL)
        self.call("--event", "reload")
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.json()["mode"], "extend")

    def test_deadline_uses_boot_time_after_simulated_suspend(self):
        self.pair()
        preview = self.apply("external", confirm=False)["pending"]
        pending = json.loads(self.pending.read_bytes())
        self.assertEqual(pending["clock"], "boottime")
        # Replay a persisted deadline that elapsed in the boot-time clock.
        # This simulates resume without changing the running host's clock.
        pending["deadline"] = time.clock_gettime(time.CLOCK_BOOTTIME) - 1
        temp = self.pending.with_suffix(".simulated")
        temp.write_text(json.dumps(pending))
        temp.replace(self.pending)
        self.call("--event", "deadline")
        self.assertEqual(self.json()["mode"], "extend")
        self.call("--confirm", "--transaction", preview["token"], expect=4)

    def test_rollback_restores_video_even_if_overlay_cannot_be_written(self):
        self.pair()
        self.apply("external", confirm=False)
        overlay = self.runtime / "rules.tsv"
        overlay.unlink()
        overlay.mkdir()
        self.call("--restore", expect=7)
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.json()["mode"], "extend")

    def test_ipc_failure_and_failed_verification(self):
        self.pair(enabled=False)
        self.write("ipc_fail", "")
        self.assertEqual(self.json("--status", expect=3)["error"]["code"], "ipc")
        (self.root / "ipc_fail").unlink()
        self.write("refuse_enable", "")
        self.assertEqual(self.json("--mode", "external", expect=6)["error"]["code"], "verification")
        self.assertFalse(self.pending.exists())
        self.assertFalse(any('output="eDP-2",disabled=true' in args[-1] for args in self.calls("hyprctl")))

    def test_worker_rolls_back_without_frontend_at_real_deadline(self):
        self.pair()
        self.write("frontends", "")
        self.apply("internal", confirm=False)
        self.assertFalse(self.confirmed.exists())
        end = time.monotonic() + 18
        while self.pending.exists() and time.monotonic() < end:
            time.sleep(0.08)
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.json()["mode"], "extend")
        self.assertFalse(self.confirmed.exists())

    def test_corrupt_files_and_injection_rejected(self):
        self.pair()
        self.write(self.confirmed, "{broken")
        self.write(self.pending, '{"schema":1}')
        self.prefs(primary='DP-9"};os.execute("id")--')
        report = self.json("--diagnose", expect=3)
        self.assertEqual({issue["code"] for issue in report["issues"]},
                         {"persistence", "preferences", "transaction"})
        self.call("--mode", "internal", expect=7)
        self.call("--mode", "extend; id", expect=2)
        self.call("--instance", "bad;id", "--status", expect=3)
        self.call("--confirm", "--transaction", "bad token", expect=2)
        self.assertFalse(any("eval" in args for args in self.calls("hyprctl")))
        self.call("--safe")
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.confirmed.read_text(), "{broken")

    def test_persistence_failure_keeps_preview_revertible(self):
        self.pair()
        self.apply("external", confirm=False)
        self.write(self.confirmed.parent, "obstruct the state directory")
        self.assertEqual(self.json("--confirm", expect=7)["error"]["code"], "persistence")
        self.assertTrue(self.pending.exists())
        self.call("--restore")
        self.assertEqual(self.json()["mode"], "extend")

    def test_doctor_reports_display_diagnostics(self):
        self.pair()
        doctor = REPO / "dots/.local/bin/redshift-doctor"
        (self.bin / "redshift-display").symlink_to(DISPLAY)
        self.write("version", "0.56.2")
        result = subprocess.run([str(doctor), "--check", "display", "--json"], env=self.env,
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(json.loads(result.stdout)["checks"][0]["name"], "version")

    def test_exclusive_transaction_and_stale_token(self):
        self.pair()
        commands = [subprocess.Popen([str(DISPLAY), "--mode", mode], env=self.env, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE) for mode in ("internal", "external")]
        for process in commands:
            process.communicate(timeout=8)
        self.assertEqual(sorted(process.returncode for process in commands), [0, 5])
        self.call("--confirm", "--transaction", "a" * 32, expect=4)
        self.assertTrue(self.pending.exists())
        self.json("--restore")
        self.assertEqual(self.json()["mode"], "extend")

    def test_state_reapply_reload_new_session_and_user_config(self):
        self.pair()
        config = self.home / ".config/hypr/monitors.lua"
        self.write(config, 'hl.monitor({output="HDMI-A-2", scale=1.5})\n')
        original = config.read_bytes()
        self.apply("internal")
        self.pair()
        self.call("--event", "reload")
        self.assertEqual(self.json()["mode"], "internal")
        self.pair()
        self.call("--event", "reload", env={**self.env, "HYPRLAND_INSTANCE_SIGNATURE": "next-login"})
        self.assertEqual(self.json()["mode"], "internal")
        self.assertEqual(config.read_bytes(), original)

    def test_sessions_replay_their_own_confirmations_even_on_identical_connectors(self):
        self.pair()
        other = self.other_session()
        self.call("--event", "reload", env=other)
        self.apply("internal")
        self.call("--event", "reload", env=other)
        self.assertEqual(self.json(env=other)["mode"], "extend")
        self.assertIsNone(self.json(env=other)["confirmedMode"])
        self.call("--mode", "external", env=other)
        self.call("--confirm", env=other)
        self.pair()
        self.call("--event", "reload")
        self.assertEqual(self.json()["mode"], "internal")
        self.assertEqual(self.json(env=other)["mode"], "external")
        self.assertEqual(json.loads(self.confirmed.read_bytes())["mode"], "external")

    def test_durable_receipt_survives_local_write_error_and_another_session_commit(self):
        self.pair()
        other = self.other_session()
        self.call("--event", "reload", env=other)
        preview = self.apply("internal", confirm=False)["pending"]
        view = self.runtime / "confirmed-view.json"
        view.unlink()
        view.mkdir()
        self.call("--confirm", "--transaction", preview["token"], expect=7)
        self.assertTrue(self.pending.exists())
        self.assertEqual(json.loads(self.confirmed.read_bytes())["token"], preview["token"])
        self.call("--mode", "external", env=other)
        self.call("--confirm", env=other)
        view.rmdir()
        self.call("--event", "deadline")
        state = self.json()
        self.assertEqual(state["mode"], "internal")
        self.assertEqual(state["confirmedMode"], "internal")
        self.assertIsNone(state["pending"])
        self.assertEqual(self.json(env=other)["mode"], "external")

    def test_emergency_recovery_bypasses_failed_local_confirmation(self):
        self.pair()
        self.apply("external", confirm=False)
        view = self.runtime / "confirmed-view.json"
        view.unlink()
        view.mkdir()
        self.call("--confirm", expect=7)
        self.outputs(monitor("eDP-2", 0, enabled=False))
        self.call("--safe")
        self.assertTrue(self.json()["monitors"][0]["operational"])
        self.assertFalse(self.pending.exists())
        self.assertEqual(json.loads(self.confirmed.read_bytes())["mode"], "external")

    def test_socket_dispatch_performs_single_action_and_never_replays_missing_ack(self):
        runtime = Path(self.env["XDG_RUNTIME_DIR"])
        instance = runtime / "hypr/test-session"
        instance.mkdir(parents=True)
        requests = []
        with socket.socket(socket.AF_UNIX) as endpoint:
            endpoint.bind(str(instance / ".rd-ii"))
            endpoint.listen()
            endpoint.settimeout(4)

            def serve():
                for ack in (True, True, False):
                    channel, _ = endpoint.accept()
                    with channel, channel.makefile("rb") as source:
                        channel.sendall(b"rd-display/1\n")
                        requests.append(source.readline())
                        if ack:
                            channel.sendall(b"ok\n")

            peer = threading.Thread(target=serve, daemon=True)
            peer.start()
            self.call("--cycle")
            self.call("--cycle")
            self.call("--toggle", expect=3)
            peer.join(timeout=5)
        self.assertEqual(requests, [b"cycle\n", b"cycle\n", b"toggle\n"])
        self.assertFalse((self.root / "calls").exists())
        self.assertFalse(self.pending.exists())

    def test_legacy_ipc_targets_selected_wayland_socket(self):
        self.write("instances", "test-session other")
        env = {**self.env, "WAYLAND_DISPLAY": "wayland-1"}
        self.call("--instance", "other", "--cycle", env=env)
        self.assertEqual((self.root / "qs-socket").read_text(), "wayland-2")

    def test_switch_frontend_and_repeated_dispatch_are_read_only(self):
        self.pair()
        self.write(self.home / "state/quickshell/ui-switch/current", "caelestia\n")
        self.write("frontends", "caelestia-hybrid")
        self.call("--cycle")
        self.call("--cycle")
        self.write("frontends", "ii")
        self.call("--toggle")
        self.write(self.home / "state/redshift-os/frontend-policy", "end4\n")
        self.call()
        self.assertEqual([(args[2], args[-1]) for args in self.calls("qs")],
                         [("caelestia-hybrid", "cycle"), ("caelestia-hybrid", "cycle"),
                          ("caelestia-hybrid", "toggle"), ("ii", "toggle"), ("ii", "open")])
        self.assertFalse(self.pending.exists())
        self.assertFalse((self.root / "rows").exists())

    def test_fuzzel_single_instance_and_unavailable_labels(self):
        self.outputs(monitor("eDP-2", 0))
        self.write(self.home / "state/redshift-os/frontend-policy", "end4\n")
        self.write("frontends", "")
        with subprocess.Popen([str(DISPLAY), "--cycle"], env=self.env, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as selector:
            try:
                end = time.monotonic() + 5
                while not (self.root / "rows").exists() and time.monotonic() < end:
                    time.sleep(0.02)
                self.assertIn("Second screen only", (self.root / "rows").read_text())
                self.assertIn("unavailable", (self.root / "rows").read_text())
                self.call("--toggle")
                selector.communicate(timeout=4)
                self.assertEqual(selector.returncode, 0)
            finally:
                if selector.poll() is None:
                    selector.send_signal(signal.SIGTERM)
        self.assertEqual(len(self.calls("fuzzel")), 1)

    def test_version_and_explicit_tty_session(self):
        self.pair()
        self.write("version", "0.56.2")
        self.assertEqual(self.json("--diagnose", expect=3)["issues"][0]["code"], "version")
        self.write("instances", "session-a session-b")
        env = self.env.copy()
        del env["HYPRLAND_INSTANCE_SIGNATURE"]
        self.call("--status", expect=3, env=env)
        self.call("--instance", "session-a", "--status", env=env)


if __name__ == "__main__":
    unittest.main()
