"""Independent recipe expansion used to replay observed evidence."""
from __future__ import annotations

import json
from pathlib import Path


def fail(message):
    raise ValueError(message)


def pairs(items):
    result = {}
    for key, value in items:
        if key in result:
            fail(f"duplicate JSON key {key}")
        result[key] = value
    return result


def decode(text):
    return json.loads(text, object_pairs_hook=pairs, parse_constant=fail)


def parse(path, limit=48_000_000):
    path = Path(path)
    if not path.is_file() or path.stat().st_size > limit:
        fail(f"missing or oversized input {path.name}")
    return decode(path.read_text(encoding="utf-8"))


def replay(recipe):
    version = recipe["version"]
    variables = recipe.get("variables", {})
    if version == 1:
        names = [f"step{idx}" for idx in range(len(recipe["steps"]))]
        all_nodes = dict(zip(names, recipe["steps"]))
        all_nodes["main"] = {"op": "sequence", "steps": names}
        root = "main"
    elif version == 2:
        all_nodes = recipe["nodes"]
        root = recipe["entry"]
    else:
        fail("unsupported recipe version")

    def value(item, key, expected_type):
        field = item[key]
        if isinstance(field, str):
            variable = variables[field.removeprefix("$")]
            if not field.startswith("$") or variable["type"] != expected_type:
                fail("invalid typed reference")
            return variable["value"]
        return field

    events, cursor, reserve, visits = [], 0, 0, 0
    owned = None

    def add(operation, point=None, button=None, amount=0, gap=5, color=None):
        nonlocal cursor, owned
        if operation == "down":
            if owned is not None:
                fail("invalid press ownership")
            owned = (button, cursor)
        if operation in ("up", "drag"):
            if owned is None or owned[0] != button or cursor - owned[1] > 2000:
                fail("invalid release or drag ownership")
            if operation == "up":
                owned = None
        if operation in ("scroll", "ready", "pixel") and owned is not None:
            fail("operation while pressed")
        event = {"operation": operation, "offsetMs": cursor, "value": amount}
        if point is not None:
            if not all(0.001 <= point[key] <= 0.999 for key in ("x", "y")):
                fail("unsafe point")
            event["point"] = point
        if button is not None:
            event["button"] = button
        if color is not None:
            event["color"] = color
        events.append(event)
        cursor += gap
        if len(events) > 120_000:
            fail("event budget exceeded")

    def expand(name, ancestors):
        nonlocal cursor, reserve, visits
        visits += 1
        if name in ancestors or len(ancestors) >= 16 or visits > 240_001:
            fail("graph exceeds replay budget")
        node = all_nodes[name]
        op = node["op"]
        button = node.get("button", "left")
        stack = (*ancestors, name)
        if op == "sequence":
            for step in node["steps"]:
                expand(step, stack)
        elif op == "repeat":
            count = value(node, "count", "count")
            if type(count) is not int or not 1 <= count <= 60_000:
                fail("repeat count out of bounds")
            for _ in range(count):
                expand(node["step"], stack)
        elif op == "wait":
            cursor += value(node, "ms", "milliseconds")
        elif op in {"wait-ready", "wait-pixel"}:
            timeout = value(node, "timeoutMs", "milliseconds")
            if type(timeout) is not int or not 5 <= timeout <= 10_000:
                fail("condition timeout out of bounds")
            reserve += timeout
            if op == "wait-ready":
                add("ready", amount=timeout, gap=0)
            else:
                color = node["color"]
                if color not in {"amber", "teal"}:
                    fail("unknown signal swatch color")
                add("pixel", amount=timeout, gap=0, color=color)
        elif op in ("click", "double"):
            point = value(node, "at", "point")
            add("down", point, button, 1)
            add("up", point, button, 1)
            if op == "double":
                cursor += 45
                add("down", point, button, 2)
                add("up", point, button, 2)
        elif op in ("down", "up"):
            add(op, value(node, "at", "point"), button, 1)
        elif op == "scroll":
            add("scroll", value(node, "at", "point"), amount=node["lines"])
        elif op == "drag":
            base = cursor
            start = value(node, "from", "point")
            finish = value(node, "to", "point")
            elapsed = value(node, "ms", "milliseconds")
            segments = value(node, "segments", "count")
            add("down", start, button, 1)
            for idx in range(1, segments + 1):
                cursor = base + elapsed * idx // (segments + 1)
                position = {axis: start[axis] + (finish[axis] - start[axis]) * (idx / segments)
                            for axis in ("x", "y")}
                add("drag", position, button)
            cursor = base + elapsed
            add("up", finish, button, 1)
        else:
            fail(f"unsupported operation {op}")

    expand(root, ())
    if owned is not None or not 0 <= cursor + reserve <= 3_700_000:
        fail("unbounded recipe replay")
    return {
        "name": recipe["name"],
        "sourceVersion": version,
        "durationMs": cursor,
        "worstCaseMs": cursor + reserve,
        "inputCount": sum(event["operation"] not in {"ready", "pixel"} for event in events),
        "instructions": events,
    }
