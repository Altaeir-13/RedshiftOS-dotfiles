"""Small shared primitives for the selector and monitor transaction runtime."""

import errno
import fcntl
import os
import stat
import time
from contextlib import contextmanager


class DisplayError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


EXIT = {
    "unavailable": 4, "no_preview": 4, "no_saved": 4, "busy": 5,
    "hotplug": 6, "verification": 6, "rollback": 6, "topology": 6,
    "preferences": 7, "persistence": 7, "runtime": 7,
}


def exit_status(code):
    return EXIT.get(code, 3)


def preview_time(clock="boottime"):
    # A preview expires while the machine is suspended as well as while it is awake.
    return time.monotonic() if clock == "monotonic" else time.clock_gettime(time.CLOCK_BOOTTIME)


def preview_remaining(pending):
    return pending["deadline"] - preview_time(pending.get("clock", "monotonic"))


def valid_signature(value):
    return (isinstance(value, str) and 0 < len(value) <= 116 and value.isascii() and value[0].isalnum()
            and all(char.isalnum() or char in "_.-" for char in value))


def session_runtime():
    path = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    if os.path.isabs(path):
        try:
            info = os.stat(path)
            if stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077:
                return path
        except OSError:
            pass
    raise DisplayError("runtime", "XDG_RUNTIME_DIR must be a private directory belonging to the current user.")


def session_dir(runtime, instance):
    if not valid_signature(instance):
        raise DisplayError("instance", "Invalid Hyprland instance signature.")
    return os.path.join(runtime, "redshift-display", instance)


def state_home():
    path = os.environ.get("XDG_STATE_HOME", "")
    return path if os.path.isabs(path) else os.path.expanduser("~/.local/state")


def private_directory(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    info = os.lstat(path)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
        raise DisplayError("persistence", f"Unsafe directory: {path}.")
    if info.st_mode & 0o077:
        os.chmod(path, 0o700)


@contextmanager
def locked(path, timeout=0, *, shared=False):
    private_directory(os.path.dirname(path))
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise DisplayError("runtime", f"Invalid lock file: {os.path.basename(path)}.")
        deadline = time.monotonic() + timeout
        how = fcntl.LOCK_SH if shared else fcntl.LOCK_EX
        while True:
            try:
                fcntl.flock(fd, how | fcntl.LOCK_NB)
                break
            except BlockingIOError as error:
                if time.monotonic() >= deadline:
                    raise DisplayError("busy", "A Redshift Display operation is already in progress.") from error
                time.sleep(0.05)
        yield
    finally:
        os.close(fd)


def signal_send(path, message="wake"):
    try:
        fd = os.open(path, os.O_WRONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError as error:
        if error.errno in (errno.ENOENT, errno.ENXIO):
            return False
        raise
    try:
        info = os.fstat(fd)
        if not stat.S_ISFIFO(info.st_mode) or info.st_uid != os.getuid():
            return False
        if message is not None:
            os.write(fd, (message + "\n").encode("ascii"))
        return True
    except BrokenPipeError:
        return False
    finally:
        os.close(fd)
