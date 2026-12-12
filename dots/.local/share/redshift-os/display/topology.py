"""Monitor inventory and geometry shared by all projection modes."""

import math
import re
from dataclasses import asdict, dataclass, fields, replace
from hashlib import sha256
from itertools import combinations

MODES = ("internal", "mirror", "extend", "external")
SCHEMA = 1
CONNECTOR = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
PANEL = re.compile(r"(?:eDP|LVDS|DSI)(?:[-0-9]|$)", re.I)
VIRTUAL = re.compile(r"(?:HEADLESS|TESTER|VIRTUAL|WL|WAYLAND)(?:[-0-9]|$)", re.I)
MODE_SIZE = re.compile(r"([1-9][0-9]{0,4})x([1-9][0-9]{0,4})@[0-9.]+Hz")


class DisplayError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def name_ok(value):
    return isinstance(value, str) and CONNECTOR.fullmatch(value) is not None


def number_ok(value, low, high):
    return type(value) in (int, float) and low <= value <= high


def int_ok(value, low, high):
    return type(value) is int and low <= value <= high


@dataclass(frozen=True)
class Rule:
    name: str
    enabled: bool = True
    mirror: str = ""
    width: int = 0
    height: int = 0
    refresh: float = 0
    scale: float = 0
    transform: int | None = None
    x: int | None = None
    y: int | None = None

    @classmethod
    def parse(cls, data):
        if not isinstance(data, dict) or data.keys() != {field.name for field in fields(cls)}:
            raise ValueError("invalid rule fields")
        rule = cls(**data)
        if not (
            name_ok(rule.name) and type(rule.enabled) is bool
            and (rule.mirror == "" or (rule.enabled and name_ok(rule.mirror) and rule.mirror != rule.name))
            and int_ok(rule.width, 0, 32768) and int_ok(rule.height, 0, 32768)
            and number_ok(rule.refresh, 0, 2000) and number_ok(rule.scale, 0, 16)
            and (rule.scale == 0 or rule.scale >= 0.25)
            and (rule.transform is None or int_ok(rule.transform, 0, 7))
            and (rule.x is None) == (rule.y is None)
            and all(coord is None or int_ok(coord, -262144, 262144) for coord in (rule.x, rule.y))
        ):
            raise ValueError("invalid rule values")
        return rule

    @property
    def size(self):
        if not (self.width and self.height and self.scale):
            raise DisplayError("verification", f"No usable geometry for {self.name}.")
        pixels = (self.height, self.width) if (self.transform or 0) % 2 else (self.width, self.height)
        return tuple(math.floor(dimension / self.scale + 0.5) for dimension in pixels)

    def matches(self, monitor):
        if not self.enabled:
            return not monitor.enabled
        return (
            monitor.operational and self.mirror == monitor.mirror
            and (not self.width or (self.width, self.height) == (monitor.width, monitor.height))
            and (not self.refresh or abs(self.refresh - monitor.refresh) <= 0.1)
            and (not self.scale or abs(self.scale - monitor.scale) <= 0.001)
            and (self.transform is None or self.transform == monitor.transform)
            and (self.mirror or self.x is None or (self.x, self.y) == (monitor.x, monitor.y))
        )


def parse_rules(data):
    if not isinstance(data, list) or not 0 < len(data) <= 128:
        raise ValueError("invalid rule list")
    rules = [Rule.parse(item) for item in data]
    independent = {rule.name for rule in rules if rule.enabled and not rule.mirror}
    if (not independent or len({rule.name for rule in rules}) != len(rules)
            or any(rule.mirror and rule.mirror not in independent for rule in rules)):
        raise ValueError("invalid topology")
    return rules


@dataclass(frozen=True)
class Monitor:
    name: str
    identity: str
    description: str
    physical: bool
    width: int
    height: int
    refresh: float
    x: int
    y: int
    scale: float
    transform: int
    enabled: bool
    dpms: bool
    focused: bool
    mirror: str
    modes: tuple

    @property
    def operational(self):
        return self.enabled and self.dpms and bool(self.width and self.height and self.refresh and self.scale)

    def rule(self):
        if not self.enabled:
            return Rule(self.name, enabled=False)
        return Rule(self.name, True, self.mirror, self.width, self.height, self.refresh,
                    self.scale, self.transform, self.x, self.y)

    def aspect(self):
        size = (self.width, self.height)
        if not all(size):
            match = next(filter(None, map(MODE_SIZE.fullmatch, self.modes)), None)
            if match is None:
                return None
            size = tuple(map(int, match.groups()))
        return size[1] / size[0] if self.transform % 2 else size[0] / size[1]


def inventory(rows):
    if not isinstance(rows, list) or len(rows) > 128:
        raise ValueError("invalid Hyprland inventory")
    if not all(isinstance(row, dict) and name_ok(row.get("name")) and int_ok(row.get("id"), 0, 2147483647)
               for row in rows):
        raise ValueError("invalid output identifiers")
    ids = {str(row["id"]): row["name"] for row in rows}
    names = set(ids.values())
    if len(ids) != len(rows) or len(names) != len(rows):
        raise ValueError("duplicate outputs")
    monitors = {}
    for row in rows:
        name = row["name"]
        # Hyprland 0.57 reports the mirror source as a numeric ID in a string.
        source = row.get("mirrorOf")
        mirror = "" if source in (None, "", "none") else ids.get(str(source), source)
        if not isinstance(mirror, str) or (mirror and mirror not in names):
            mirror = "?"
        description = row.get("description", "")
        details = row.get("hardwareDetails", {})
        modes = row.get("availableModes", [])
        if not (
            type(row.get("disabled")) is bool and type(row.get("dpmsStatus")) is bool
            and int_ok(row.get("width"), 0, 32768) and int_ok(row.get("height"), 0, 32768)
            and number_ok(row.get("refreshRate"), 0, 2000) and number_ok(row.get("scale"), 0, 16)
            and int_ok(row.get("transform"), 0, 7)
            and all(int_ok(row.get(axis), -262144, 262144) for axis in ("x", "y"))
            and isinstance(description, str) and isinstance(details, dict)
            and isinstance(modes, list) and all(isinstance(mode, str) for mode in modes)
        ):
            raise ValueError(f"invalid Hyprland output metadata for {name}")
        identity = sha256("\0".join(str(row.get(key, "")) for key in ("make", "model", "serial", "description"))
                          .encode("utf-8")).hexdigest()[:24]
        physical = details.get("backend") == "drm" and not VIRTUAL.match(name)
        monitors[name] = Monitor(name, identity, description, physical, row["width"], row["height"], row["refreshRate"],
                                 row["x"], row["y"], row["scale"], row["transform"], not row["disabled"],
                                 row["dpmsStatus"], row.get("focused") is True, mirror, tuple(modes))
    return dict(sorted(monitors.items()))


def connections(monitors):
    return {name: mon.identity for name, mon in monitors.items()}


def independent(monitors):
    return [mon for mon in monitors.values() if mon.operational and not mon.mirror]


def primary_output(monitors, prefs, previous=None):
    if not monitors:
        return None
    if prefs["primary"] in monitors:
        return prefs["primary"]
    panels = [name for name in monitors if PANEL.match(name)]
    if panels:
        return previous if previous in panels else panels[0]
    if previous in monitors:
        return previous
    return min(monitors.values(), key=lambda mon: (not mon.enabled or bool(mon.mirror),
                                                   (mon.x, mon.y) != (0, 0), mon.name)).name


def targets(mode, monitors, primary, prefs):
    if primary is None:
        return []
    others = [name for name in monitors if name != primary]
    selected = [name for name in others if not prefs["external"] or name in prefs["external"]]
    return {
        "internal": [primary], "mirror": [primary, *selected] if selected else [],
        "extend": [primary, *others] if others else [], "external": selected,
    }[mode]


def inferred_mode(monitors, primary, prefs):
    if not independent(monitors):
        return "unavailable"
    active = {name for name, mon in monitors.items() if mon.operational}
    for mode in MODES:
        chosen = targets(mode, monitors, primary, prefs)
        if active == set(chosen) and all(
            monitors[name].mirror == (primary if mode == "mirror" and name != primary else "")
            for name in chosen
        ):
            return mode
    return "custom"


def json_rules(rules):
    return [asdict(rule) for rule in rules]


def snapshot(monitors):
    try:
        return parse_rules(json_rules([mon.rule() for mon in monitors.values()]))
    except ValueError as error:
        raise DisplayError("topology", "The live topology cannot be captured for rollback.") from error


def overlaps(first, second):
    ax, ay, aw, ah = first
    bx, by, bw, bh = second
    return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah


def overlap_free(rules):
    rects = [(rule.x, rule.y, *rule.size) for rule in rules if rule.enabled and not rule.mirror]
    return not any(overlaps(a, b) for a, b in combinations(rects, 2))


def arrange(chosen, current, initial, hints, saved, mirror_source=None):
    rects = {}
    unplaced = []
    for name in chosen:
        if mirror_source and name != mirror_source:
            continue
        old = initial[name]
        size = current[name].rule().size
        live = (old.x, old.y) if old.operational and not old.mirror else None
        for point in (hints.get(name), live, saved.get(name)):
            if point is not None and not any(overlaps((*point, *size), rect) for rect in rects.values()):
                rects[name] = (*point, *size)
                break
        else:
            unplaced.append(name)
    for name in unplaced:
        size = current[name].rule().size
        x, y, width, _ = max(rects.values(), key=lambda rect: rect[0] + rect[2], default=(0, 0, 0, 0))
        rects[name] = (x + width, y, *size)
    rules = []
    for name, mon in current.items():
        if name not in chosen:
            rules.append(Rule(name, False))
        elif name in rects:
            x, y, _, _ = rects[name]
            rules.append(replace(mon.rule(), mirror="", x=x, y=y))
        else:
            rules.append(replace(mon.rule(), mirror=mirror_source, x=None, y=None))
    return rules
