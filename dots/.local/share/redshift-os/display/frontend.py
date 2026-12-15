"""Open the panel or acquire its lease before importing the display backend."""

from instrumentation import mark

if __name__ == "__main__":
    mark("python.start")

import os
import signal
import stat
import sys

from runtime import (DisplayError, exit_status, locked, session_dir, session_runtime, signal_send,
                     state_home)

if __name__ == "__main__":
    mark("python.imported")

IPC_TIMEOUT = 0.45
ENDPOINTS = {"ii": ".rd-ii", "caelestia-hybrid": ".rd-ch"}


def frontend_order():
    home = state_home()

    def value(relative):
        try:
            fd = os.open(os.path.join(home, relative), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            try:
                # An ordinary state file is the only input expected here.
                if stat.S_ISREG(os.fstat(fd).st_mode):
                    return os.read(fd, 64).strip()
            finally:
                os.close(fd)
        except OSError:
            pass
        return b""

    if value("redshift-os/frontend-policy") == b"end4":
        return ("ii",)
    if value("quickshell/ui-switch/current") == b"caelestia":
        return ("caelestia-hybrid", "ii")
    return ("ii", "caelestia-hybrid")


def endpoint_action(runtime, instance, frontend, action):
    import socket
    import time

    path = os.path.join(runtime, "hypr", instance, ENDPOINTS[frontend])
    mark(f"ipc.start.{frontend}")
    deadline = time.monotonic() + IPC_TIMEOUT
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        def remaining():
            delay = deadline - time.monotonic()
            if delay <= 0:
                raise TimeoutError
            client.settimeout(delay)

        def read_reply(expected):
            reply = b""
            while len(reply) < len(expected):
                remaining()
                chunk = client.recv(len(expected) - len(reply))
                if not chunk:
                    break
                reply += chunk
            return reply == expected

        try:
            remaining()
            client.connect(path)
            peer = client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
            if int.from_bytes(peer[4:8], sys.byteorder) != os.getuid():
                raise DisplayError("ipc", "Unexpected owner for the projection endpoint.")
            # Until the greeting arrives, falling back cannot replay an action.
            if not read_reply(b"rd-display/1\n"):
                return False
            remaining()
        except TimeoutError:
            mark(f"ipc.timeout.{frontend}")
            return False
        except OSError:
            return False
        try:
            client.sendall(action.encode("ascii") + b"\n")
            if not read_reply(b"ok\n"):
                raise DisplayError("ipc", "Unconfirmed projection selector request.")
        except OSError as error:
            mark(f"ipc.unconfirmed.{frontend}")
            raise DisplayError("ipc", "Unconfirmed projection selector request.") from error
    mark(f"ipc.reply.{frontend}")
    return True


def run_action(runtime, instance, action, compositor=None):
    path = session_dir(runtime, instance)
    mark("dispatch.lock.start")
    mark("frontend.start")
    frontends = frontend_order()
    mark("frontend.ready")
    # The dispatch lease covers probing through Fuzzel's panel reservation.
    with locked(os.path.join(path, "selector.lock"), 2):
        mark("dispatch.lock.ready")
        if signal_send(os.path.join(path, "fallback.fifo"), action):
            return
        if any(endpoint_action(runtime, instance, frontend, action) for frontend in frontends):
            return
    # Legacy IPC and Fuzzel perform their established arbitration. Recheck the
    # lease after importing those uncommon paths to catch another opener.
    from controller import Display
    from hyprland import Hyprland
    from selector import dispatch
    display = Display(compositor or Hyprland(instance))
    dispatch(display, action, frontends=frontends)


def run_watcher(runtime, instance, display=None, emit=None):
    path = session_dir(runtime, instance)
    mark("watch.lock.start")
    with locked(os.path.join(path, "panel.lock"), 0.35):
        mark("watch.lease")
        if emit is None:
            # Keep the first bytes on the pipe independent of JSON or monitor
            # imports. Only this marker allows the QML layer to become visible.
            print('{"selector":"ready"}', flush=True)
            import json

            def emit(packet):
                print(json.dumps(packet, ensure_ascii=True, allow_nan=False), flush=True)
        else:
            emit({"selector": "ready"})
        if display is None:
            from controller import Display
            from hyprland import Hyprland
            display = Display(Hyprland(instance))
        from selector import watch
        watch(display, emit)


def interrupted(*_):
    raise KeyboardInterrupt


def main(action):
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGHUP, interrupted)
    try:
        mark("session.start")
        runtime = session_runtime()
        instance = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
        if not instance:
            from hyprland import Hyprland
            instance = Hyprland.resolve_instance()
        mark("session.ready")
        if action == "watch":
            run_watcher(runtime, instance)
        else:
            run_action(runtime, instance, action)
        return 0
    except BrokenPipeError:
        return 1
    except KeyboardInterrupt:
        return 130
    except (DisplayError, OSError, ValueError) as error:
        code = error.code if isinstance(error, DisplayError) else "persistence"
        if action == "watch":
            import json
            print(json.dumps({"error": {"code": code, "message": str(error)}}), flush=True)
        else:
            print(f"redshift-display: {error}", file=sys.stderr)
        return exit_status(code)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
