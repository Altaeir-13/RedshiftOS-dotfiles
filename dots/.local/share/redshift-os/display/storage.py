"""Private XDG files, atomic replacements and per-session synchronization."""

import errno
import fcntl
import json
import os
import re
import stat
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

from topology import MODES, SCHEMA, DisplayError, Rule, name_ok, number_ok, parse_rules

MAX_FILE = 256 * 1024
TOKEN = re.compile(r"[0-9a-f]{32}")
IDENTITY = re.compile(r"[0-9a-f]{24}")
DEFAULTS = {"primary": None, "external": [], "allow_virtual": []}


def xdg(var, default):
    value = Path(os.environ.get(var) or Path.home() / default)
    return value if value.is_absolute() else Path.home() / default


def private_directory(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
        raise DisplayError("persistence", f"Unsafe directory: {path}.")
    if info.st_mode & 0o077:
        path.chmod(0o700)


def read_json(path, validate):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise ValueError("file must be a regular file belonging to the current user")
        content = source.read(MAX_FILE + 1)
    if len(content) > MAX_FILE:
        raise ValueError("file is too large")
    value = json.loads(content)
    if not isinstance(value, dict) or type(value.get("schema")) is not int or value["schema"] != SCHEMA:
        raise ValueError("unsupported schema")
    return validate(value)


def write_bytes(path, content, *, durable=False):
    if len(content) > MAX_FILE:
        raise DisplayError("persistence", f"File exceeds the size limit: {path}.")
    private_directory(path.parent)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with os.fdopen(fd, "wb") as sink:
            sink.write(content)
            if durable:
                sink.flush()
                os.fsync(sink.fileno())
        os.replace(tmp, path)
        if durable:
            fd_dir = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
            try:
                os.fsync(fd_dir)
            finally:
                os.close(fd_dir)
    finally:
        Path(tmp).unlink(missing_ok=True)


def write_json(path, data, *, durable=False):
    payload = json.dumps({**data, "schema": SCHEMA}, ensure_ascii=True, allow_nan=False)
    write_bytes(path, (payload + "\n").encode(), durable=durable)


def read_preferences(path):
    def validate(data):
        if data.keys() - {"schema", *DEFAULTS}:
            raise ValueError("unknown preference")
        prefs = {**DEFAULTS, **data}
        if prefs["primary"] is not None and not name_ok(prefs["primary"]):
            raise ValueError("invalid primary connector")
        for key in ("external", "allow_virtual"):
            values = prefs[key]
            if (not isinstance(values, list) or len(values) > 128
                    or not all(name_ok(name) for name in values) or len(set(values)) != len(values)):
                raise ValueError(f"invalid connector list: {key}")
        return prefs
    return read_json(path, validate) or DEFAULTS


def validate_connections(connections):
    if (not isinstance(connections, dict) or len(connections) > 128
            or not all(name_ok(name) and isinstance(identity, str) and IDENTITY.fullmatch(identity)
                       for name, identity in connections.items())):
        raise ValueError("invalid connection list")
    return connections


def valid_token(value):
    return isinstance(value, str) and TOKEN.fullmatch(value) is not None


def read_confirmed(path):
    def validate(data):
        data["confirmed"] = parse_rules(data.get("confirmed"))
        outputs = validate_connections(data.get("connections"))
        if (not valid_token(data.get("token")) or data.get("mode") not in MODES
                or not name_ok(data.get("primary")) or data["primary"] not in outputs
                or {rule.name for rule in data["confirmed"]} != outputs.keys()):
            raise ValueError("invalid confirmed state")
        geometry = data.get("geometry")
        if not isinstance(geometry, dict) or len(geometry) > 128:
            raise ValueError("invalid saved geometry")
        for name, item in geometry.items():
            if not name_ok(name) or not isinstance(item, dict) or item.keys() != {"identity", "rule"}:
                raise ValueError("invalid saved geometry entry")
            validate_connections({name: item["identity"]})
            rule = Rule.parse(item["rule"])
            if rule.name != name or not rule.enabled or rule.mirror or rule.x is None:
                raise ValueError("invalid saved independent output")
        history = data.get("history")
        if not isinstance(history, list) or len(history) > 10:
            raise ValueError("invalid history")
        for entry in history:
            if (not isinstance(entry, dict) or entry.get("mode") not in MODES
                    or not number_ok(entry.get("time"), 0, 1e12)
                    or not isinstance(entry.get("outputs"), list) or len(entry["outputs"]) > 128
                    or not all(name_ok(name) for name in entry["outputs"])):
                raise ValueError("invalid history entry")
        return data
    return read_json(path, validate)


def read_pending(path):
    def validate(data):
        if (not valid_token(data.get("token")) or not number_ok(data.get("deadline"), 0, time.monotonic() + 60)
                or data.get("phase") not in ("applying", "confirming") or data.get("mode") not in MODES):
            raise ValueError("invalid pending transaction")
        outputs = validate_connections(data.get("connections"))
        if not name_ok(data.get("primary")) or data["primary"] not in outputs:
            raise ValueError("invalid transaction primary")
        stages = ("before", "after") if data["phase"] == "confirming" else ("before",)
        for stage in stages:
            data[stage] = parse_rules(data.get(stage))
            if {rule.name for rule in data[stage]} != outputs.keys():
                raise ValueError("invalid transaction topology")
        return data
    return read_json(path, validate)


@contextmanager
def locked(path, timeout=0, *, shared=False):
    private_directory(path.parent)
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
            raise DisplayError("runtime", f"Invalid lock file: {path.name}.")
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


class Signal:
    """A private FIFO used to wake a process blocked on events."""

    def __init__(self, path):
        self.path = path
        self.fd = -1

    def __enter__(self):
        private_directory(self.path.parent)
        self.path.unlink(missing_ok=True)
        os.mkfifo(self.path, 0o600)
        try:
            self.fd = os.open(self.path, os.O_RDWR | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
        except OSError:
            self.path.unlink(missing_ok=True)
            raise
        return self

    def read(self):
        try:
            return os.read(self.fd, 8192).decode("ascii", errors="ignore").splitlines()
        except BlockingIOError:
            return []

    def __exit__(self, *_):
        self.path.unlink(missing_ok=True)
        os.close(self.fd)

    @staticmethod
    def send(path, message="wake"):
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


class Paths:
    def __init__(self, compositor):
        self.state_home = xdg("XDG_STATE_HOME", ".local/state")
        self.preferences = xdg("XDG_CONFIG_HOME", ".config") / "redshift/display/preferences.json"
        self.confirmed = self.state_home / "redshift/display/confirmed.json"
        self.runtime = compositor.runtime / "redshift-display" / compositor.instance
        self.lock = self.runtime / "operation.lock"
        self.pending = self.runtime / "pending.json"
        self.overlay = self.runtime / "rules.tsv"
        self.seen = self.runtime / "connections.json"
        self.hold = self.runtime / "safe"
        self.panel_lock = self.runtime / "panel.lock"
        self.dispatch_lock = self.runtime / "selector.lock"
        self.watch = self.runtime / "watch.fifo"
        self.fallback = self.runtime / "fallback.fifo"

    def worker(self, token):
        return self.runtime / f"preview-{token}.fifo"
