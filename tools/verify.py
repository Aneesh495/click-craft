#!/usr/bin/env python3
"""Verify a frozen campaign without launching Click Craft or posting input."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import sys

from oracle import decode, parse, replay
from matrix import PROFILES, workload

ACTIONS = {"down", "up", "drag", "scroll"}
SCENARIOS = {
    "complete": "complete", "focus": "focusLost", "focus-held": "focusLost",
    "modal": "interrupted", "stop": "stopped", "crash": "crashed",
    "resize": "geometryChanged", "ready-timeout": "readyTimeout", "ready-release": "complete",
    "pixel-timeout": "pixelTimeout", "pixel-release": "complete",
}
MAX_BYTES = 300_000_000


def require(rule, message):
    if not rule:
        raise ValueError(message)


def sha(path):
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        while chunk := stream.read(1_048_576):
            digest.update(chunk)
        return digest.hexdigest()


def bounded_tree(root):
    require(root.is_dir() and not root.is_symlink(), "evidence must be a real directory")
    result = {}
    queue = [root]
    count = size = 0
    while queue:
        directory = queue.pop()
        for entry in directory.iterdir():
            count += 1
            require(count <= 250, "evidence file budget exceeded")
            require(not entry.is_symlink(), "symlink evidence entry")
            name = entry.relative_to(root).as_posix()
            require(re.fullmatch(r"[a-zA-Z0-9._/-]+", name) is not None, "bad evidence path")
            if entry.is_dir():
                require(name.count("/") < 2, "evidence directory depth exceeded")
                queue.append(entry)
            else:
                require(entry.is_file(), "unsupported evidence member")
                size += entry.stat().st_size
                require(size <= MAX_BYTES, "evidence byte budget exceeded")
                if name != "manifest.json":
                    result[name] = sha(entry)
    return result


def seal(root):
    (root / "manifest.json").write_text(json.dumps(bounded_tree(root), sort_keys=True, indent=2) + "\n")


def lines(path):
    require(path.is_file() and path.stat().st_size < 48_000_000, f"missing or oversized {path.name}")
    records = []
    with path.open(encoding="utf-8") as stream:
        while line := stream.readline(8193):
            require(line.endswith("\n") and len(line) <= 8192, "oversized or partial trace record")
            require(len(records) < 122_000, "trace entry budget exceeded")
            records.append(decode(line))
    return records


def compare(expected, actual, message, epsilon=1e-10):
    require(type(expected) is type(actual) or (type(expected) in (float, int)
             and type(actual) in (float, int)), message)
    if isinstance(expected, dict):
        require(expected.keys() == actual.keys(), message)
        for key in expected:
            compare(expected[key], actual[key], message, epsilon)
    elif isinstance(expected, list):
        require(len(expected) == len(actual), message)
        for left, right in zip(expected, actual):
            compare(left, right, message, epsilon)
    elif type(expected) is float:
        require(math.isclose(expected, actual, abs_tol=epsilon, rel_tol=0), message)
    else:
        require(expected == actual, message)


def stats(samples):
    if not samples:
        return None
    values = sorted(samples)
    return {
        key: round(values[math.ceil(len(values) * quantile) - 1] / 1_000_000, 4)
        for key, quantile in (("p50", .5), ("p95", .95), ("p99", .99), ("max", 1))
    }


def swatch_matches(sample, expected):
    target = {"amber": (190, 122, 16), "teal": (22, 123, 114)}[expected]
    return type(sample) is int and 0 <= sample <= 0xFFFFFF and all(
        abs(((sample >> shift) & 255) - channel) <= 5
        for shift, channel in zip((16, 8, 0), target)
    )


def check_run(root, case, source):
    directory = root / case["id"]
    scenario = case["scenario"]
    require(scenario in SCENARIOS, "unknown scenario")
    for fault in ("error.json", "canvas-error.json"):
        require(not (directory / fault).exists(), f"{case['id']} contains {fault}")
    run = parse(directory / "run.json")
    box = run["canvas"]
    token, pid = run["token"], box["pid"]
    require(run["mode"] == "quartz-process-targeted" and run["scenario"] == scenario, "run type mismatch")
    require(run["source"] == source and run["stopSLAms"] == 100, "source or stop contract mismatch")
    require(run["controllerPID"] != pid > 1 and box["focused"] and not box["modal"] and box["token"] == token,
            "independent canvas identity mismatch")
    trusted_scenario, trusted_recipe = workload(case["id"])
    trusted_sha = hashlib.sha256(trusted_recipe).hexdigest()
    require(scenario == trusted_scenario and sha(root / (case["id"] + ".input.json")) == trusted_sha
            and sha(directory / "recipe.json") == case["recipeSHA256"] == trusted_sha, "recipe input identity mismatch")
    require(case["timedOut"] is False, "campaign command timed out")
    resources = parse(root / (case["id"] + ".resources.json"), 65_536)
    compare({key: resources[key] for key in ("wallSeconds", "userCPUSeconds", "systemCPUSeconds")},
            {key: case[key] for key in ("wallSeconds", "userCPUSeconds", "systemCPUSeconds")}, "resource timing mismatch")
    require(resources["wallSeconds"] > 0, "missing recorded wall time")
    require(len(resources["wholeMachineBattery"]) >= 2, "missing battery samples")
    plan = replay(parse(directory / "recipe.json", 262_144))
    compare(plan, parse(directory / "plan.json"), "independent plan mismatch")
    expected = [(index, step) for index, step in enumerate(plan["instructions"]) if step["operation"] in ACTIONS]
    requests = lines(directory / "requested.ndjson")
    canvas = lines(directory / "observed.ndjson")
    require(len(requests) <= len(expected), "emitted past plan")
    require(all(row["pid"] == pid and row["token"] == token for row in canvas), "observed identity mismatch")
    require(all(second["receivedNs"] >= first["receivedNs"] for first, second in zip(canvas, canvas[1:])),
            "receiver clock moved backward")
    require(bool(canvas) and canvas[-1]["kind"] == "closed", "missing terminal canvas receipt")
    require(all(row["kind"] in ACTIONS | {"closed", "guard", "cleanup", "reset", "duplicate", "ready", "pixel"} for row in canvas),
            "rejected or unknown canvas record")
    observed = [row for row in canvas if row["kind"] in ACTIONS]
    closed = parse(directory / "canvas-end.json")
    require(closed["observed"] == len(observed) == len(requests) == canvas[-1]["value"] and closed["rejected"] == 0,
            "requested versus observed count mismatch")
    duplicates = 0
    last_action = None
    for row in canvas:
        if row["kind"] in ACTIONS:
            last_action = row
        if row["kind"] == "duplicate":
            require(last_action and row.get("index") == last_action["index"]
                    and row.get("button") == last_action.get("button") and row["detail"] == last_action["kind"],
                    "invalid duplicate suppression record")
            duplicates += 1
    require(duplicates == closed["duplicates"], "duplicate count mismatch")
    require("held" not in closed, "canvas closed with a held button")
    swatch = [row for row in canvas if row["kind"] == "pixel"]
    if scenario.startswith("pixel-"):
        require(bool(swatch) and all(sample.get("detail") == "signal-swatch" for sample in swatch),
                "pixel sample lacks the authorized swatch identity")
        require(swatch[0]["value"] == box.get("sampledRGB") and swatch_matches(swatch[0]["value"], "amber"),
                "initial pixel sample does not match the armed canvas")
    if scenario in {"ready-timeout", "pixel-timeout"}:
        require(not observed, "condition timeout emitted a pointer event")
        if scenario == "ready-timeout":
            require(not box["ready"], "Ready was enabled at arm time")
        else:
            require(all(swatch_matches(row["value"], "amber") for row in swatch),
                    "pixel timeout evidence includes a matching teal sample")
        final = parse(directory / "result.json")["result"]
        require(case["exit"] == 0 and final["reason"] == SCENARIOS[scenario] and final["processedCount"] == 0,
                "timeout did not stop at the conditional step")
        condition = next(step for step in plan["instructions"] if step["operation"] in {"ready", "pixel"})
        require(final["endedNs"] - final["startedNs"] >= (condition["offsetMs"] + condition["value"]) * 1_000_000,
                "timeout ended before its declared bound")
        return {"suppressedDuplicates": duplicates, "reason": SCENARIOS[scenario], "planned": plan["inputCount"],
                "requested": 0, "received": 0}
    require(len(observed) > 0, "no canvas action received")

    dispatch, delivery, total, interval_error = [], [], [], []
    prior = None
    owned = None
    result = None if scenario == "crash" else parse(directory / "result.json")["result"]
    phase_delay = 0
    phase_index = 0
    for request, actual, (index, operation) in zip(requests, observed, expected):
        require(request["index"] == actual["index"] == index, "missing, duplicate or reordered action")
        compare(operation, request["instruction"], "request does not match replay")
        require(actual["kind"] == operation["operation"] and actual.get("button") == operation.get("button")
                and actual["value"] == operation["value"], "receiver operation or button mismatch")
        compare(operation["point"], actual["point"], "received coordinate mismatch", epsilon=0.003)
        deadline, sent, received = request["deadlineNs"], request["requestedNs"], actual["receivedNs"]
        if result is not None:
            conditional_allowance = sum(step["value"] for step in plan["instructions"][phase_index:index]
                                        if step["operation"] in {"ready", "pixel"}) * 1_000_000
            scheduled = result["startedNs"] + operation["offsetMs"] * 1_000_000
            require(phase_delay <= deadline - scheduled <= phase_delay + conditional_allowance,
                    "deadline does not follow the independent schedule")
            phase_delay = deadline - scheduled
            phase_index = index + 1
        require(deadline <= sent <= received and sent - deadline <= 250_000_000, "impossible event timing")
        if prior is not None:
            require(sent - prior[0] >= 5_000_000, "request rate exceeds wall-clock limit")
            interval_error.append(abs((received - prior[1]) - (deadline - prior[2])))
        prior = sent, received, deadline
        dispatch.append(sent - deadline)
        delivery.append(received - sent)
        total.append(received - deadline)
        if actual["kind"] == "down":
            require(owned is None, "receiver double-owned a button")
            owned = actual["button"]
        if actual["kind"] in ("up", "drag"):
            require(owned == actual["button"], "receiver release or drag lost ownership")
            if actual["kind"] == "up":
                owned = None

    cleanup = [row for row in canvas if row["kind"] == "cleanup"]
    resets = [row for row in canvas if row["kind"] == "reset"]
    require(len(resets) == (1 if owned else 0), "receiver did not clear final owned press exactly once")
    if owned:
        require(resets[0]["button"] == owned and resets[0]["receivedNs"] >= observed[-1]["receivedNs"],
                "reset button mismatch")
    reason = SCENARIOS[scenario]
    stop_ms = None
    if scenario == "crash":
        signal = parse(directory / "crash.json")
        require(case["exit"] == -9 and len(observed) == 1 and owned == "left", "crash did not strand an owned press")
        require(closed["reason"] == resets[0]["detail"] == "lease-expired", "crash watchdog did not recover")
        require(0 <= resets[0]["receivedNs"] - signal["timeNs"] <= 850_000_000, "crash recovery budget exceeded")
        require(not cleanup and not (directory / "result.json").exists(), "crash trace has controller cleanup or success")
    else:
        require(case["exit"] == 0, "native command did not succeed")
        receipt = parse(directory / "result.json")
        final = receipt["result"]
        require(final["reason"] == reason and final["requestedCount"] == len(requests)
                and final["cleanupRequired"] == bool(owned), "run result does not match trace")
        require(final["startedNs"] <= requests[0]["deadlineNs"] and
                final["endedNs"] >= requests[-1]["requestedNs"], "run timing bounds are invalid")
        require(bool(cleanup) == final["cleanupDispatched"], "cleanup dispatch or receipt mismatch")
        if scenario in {"complete", "ready-release", "pixel-release"}:
            require(len(observed) == plan["inputCount"] and final["processedCount"] == len(plan["instructions"])
                    and not owned and not cleanup, "complete run is missing replay work")
            if scenario == "ready-release":
                transitions = [row for row in canvas if row["kind"] == "ready" and row["value"] == 1]
                require(not box["ready"] and len(transitions) == 1
                        and receipt["signal"]["timeNs"] <= transitions[0]["receivedNs"] <= requests[0]["requestedNs"],
                        "ready-gated input ran before the actual control became ready")
            if scenario == "pixel-release":
                condition = next(step for step in plan["instructions"] if step["operation"] == "pixel")
                require(len(swatch) == 2 and swatch_matches(swatch[-1]["value"], condition["color"]),
                        "pixel release lacks a matching sampled color")
                require(receipt["signal"]["timeNs"] <= swatch[-1]["receivedNs"] <= requests[0]["requestedNs"],
                        "pointer request precedes the matching pixel sample")
        else:
            if scenario in {"focus", "focus-held"}:
                trap = parse(directory / "decoy.json")
                require(trap["pid"] == run["controllerPID"] and trap["hitCount"] == 0, "focus decoy received a click")
            require(len(requests) < len(expected) and "signal" in receipt, "cancel path did not suppress future action")
            signal = receipt["signal"]["timeNs"]
            require(requests[-1]["requestedNs"] <= signal <= final["endedNs"], "request after cancellation signal")
            if scenario == "stop":
                require(len(cleanup) == 1 and resets[0]["detail"] == "backend-release", "emergency release was not received")
                stop_ns = max(cleanup[0]["receivedNs"], final["endedNs"]) - signal
                require(0 <= stop_ns <= 100_000_000, "emergency stop SLA missed")
                stop_ms = round(stop_ns / 1_000_000, 4)
            else:
                guard_detail = {
                    "modal": "modal", "resize": "window-resize",
                }.get(scenario, "focus-loss")
                guards = [row for row in canvas if row["kind"] == "guard" and row["detail"] == guard_detail
                          and row["receivedNs"] >= requests[0]["requestedNs"]]
                require(bool(guards) and observed[-1]["receivedNs"] <= guards[0]["receivedNs"],
                        "missing guard transition or observed input after guard")
                if owned:
                    require(resets[0]["detail"] in {guard_detail, "focus-loss"}, "unexpected focus or modal cleanup")
    if case["id"] == "full-100000":
        require(len(observed) == 100_000 and resources["wallSeconds"] >= 3600, "full workload did not reach its gate")
        require(len(resources["wholeMachineBattery"]) >= 120, "full workload is missing power samples")
    if scenario in {"complete", "ready-release", "pixel-release"}:
        require(final["endedNs"] - final["startedNs"] >= plan["durationMs"] * 1_000_000,
                "complete run omitted the terminal dwell")
    return {
        "suppressedDuplicates": duplicates, "reason": reason, "planned": plan["inputCount"], "requested": len(requests), "received": len(observed),
        "deadlineLatenessMs": stats(dispatch), "requestToCanvasMs": stats(delivery),
        "deadlineToCanvasMs": stats(total), "interarrivalErrorMs": stats(interval_error),
        "driftMs": round((total[-1] - total[0]) / 1_000_000, 4),
        "observedSpanMs": round((observed[-1]["receivedNs"] - observed[0]["receivedNs"]) / 1_000_000, 4),
        "stopMs": stop_ms,
    }


def verify(root, expected_source=None):
    manifest = parse(root / "manifest.json", 65_536)
    require(manifest == bounded_tree(root), "manifest mismatch")
    campaign = parse(root / "campaign.json", 65_536)
    require(campaign["profile"] in PROFILES
            and campaign["expected"] == list(PROFILES[campaign["profile"]]), "campaign denominator mismatch")
    source = campaign["source"]
    require(re.fullmatch(r"[0-9a-f]{40}", source) is not None, "missing frozen source SHA")
    if expected_source:
        require(source == expected_source, "unexpected source SHA")
    summaries = {}
    for item in campaign["cases"]:
        case_id = item["id"]
        require(re.fullmatch(r"[a-z][a-z0-9-]{0,30}", case_id) and case_id not in summaries, "invalid or duplicate case")
        summaries[case_id] = check_run(root, item, source)
    require(set(summaries) == set(campaign["expected"]), "campaign denominator mismatch")
    require(summaries, "no campaign cases")
    return {"verified": True, "source": source, "profile": campaign["profile"], "cases": summaries}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--source")
    args = parser.parse_args()
    try:
        print(json.dumps(verify(args.root, args.source), sort_keys=True, indent=2))
    except (OSError, ValueError, KeyError, TypeError, IndexError) as error:
        print(f"verification failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
