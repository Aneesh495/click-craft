#!/usr/bin/env python3
"""Check action replay from a real Click Craft Windows canvas session."""
import argparse
import json
from pathlib import Path
import sys

from oracle import parse, replay
from verify import ACTIONS, compare, lines, require, stats


def verify(root, expected_source=None):
    bound = parse(root / "run.json", 65_536)
    if expected_source:
        require(bound["source"] == expected_source, "Windows source identity mismatch")
    result = parse(root / "result.json", 65_536)
    plan = replay(parse(root / "recipe.json", 262_144))
    compare(plan, parse(root / "plan.json"), "independent Windows plan mismatch")
    expected = [(index, op) for index, op in enumerate(plan["instructions"]) if op["operation"] in ACTIONS]
    requests = lines(root / "requested.ndjson")
    records = lines(root / "observed.ndjson")
    received = [record for record in records if record["kind"] in ACTIONS]
    require(bound["mode"] == "win32-canvas-window-message" and bound["controller"] != bound["canvas"],
            "missing distinct native receiver")
    require(bound["dpi"] > 0 and len(requests) == len(received) <= len(expected), "Windows requested and observed counts differ")
    require(all(row["pid"] == bound["canvas"] and row["token"] == bound["token"] for row in records),
            "Windows receiver identity changed")
    require(records and records[-1]["kind"] == "closed" and records[-1]["rejected"] == 0,
            "Windows trace lacks a clean closing observation")
    require(not any(row["kind"] == "rejected" for row in records), "Windows rejected a submitted request")
    require(records[-1]["value"] == len(received) and len(received) > 0, "Windows terminal count mismatch")
    require(result["childExit"] == 0, "Windows receiver exited unsuccessfully")
    require(result["result"]["requestedCount"] == len(received), "Windows result count mismatch")

    lease = None
    delivery = []
    prior_request = None
    for actual, request, (index, op) in zip(received, requests, expected):
        require(actual["index"] == request["index"] == index, "Windows receipt order mismatch")
        compare(op, request["instruction"], "Windows request differs from replay")
        require(actual["kind"] == op["operation"] and actual["value"] == op["value"]
                and actual["button"] == op.get("button", ""), "Windows operation differs from replay")
        compare(op["point"], actual["point"], "Windows normalized coordinates differ",
                epsilon=max(0.003, 1.5 / min(bound["width"], bound["height"])))
        require(request["deadlineNs"] <= request["requestedNs"] <= actual["receivedNs"], "Windows clock mismatch")
        if prior_request is not None:
            require(request["requestedNs"] - prior_request >= 5_000_000, "Windows requests are too close together")
        prior_request = request["requestedNs"]
        if actual["kind"] == "down":
            require(lease is None, "Windows accepted two button owners")
            lease = actual["button"]
        if actual["kind"] in {"up", "drag"}:
            require(lease == actual["button"], "Windows received an unowned release or drag")
            if actual["kind"] == "up":
                lease = None
        delivery.append(actual["receivedNs"] - request["requestedNs"])
    cleanup = [row for row in records if row["kind"] == "cleanup"]
    resets = [row for row in records if row["kind"] == "reset"]
    signal_ms = None
    reason = result["result"]["reason"]
    if bound["scenario"] == "complete":
        require(reason == "complete" and len(received) == len(expected) and lease is None and not cleanup and not resets,
                "Windows replay was incomplete")
    else:
        require(len(received) < len(expected) and lease is not None and len(resets) == 1 and resets[0]["button"] == lease,
                "Windows interrupt failed to stop and release")
        signal = result["signalNs"]
        require(requests[-1]["requestedNs"] <= signal <= result["result"]["endedNs"], "Windows signal order mismatch")
        if bound["scenario"] == "focus":
            require(reason == "focusLost" and resets[0]["detail"] == "focus-loss" and not cleanup,
                    "Windows did not observe foreground-loss recovery")
        elif bound["scenario"] == "stop":
            require(reason == "stopped" and len(cleanup) == 1 and resets[0]["detail"] == "backend-release",
                    "Windows did not receive a cleanup event")
            signal_ns = max(cleanup[0]["receivedNs"], result["result"]["endedNs"]) - signal
            require(0 <= signal_ns <= 100_000_000, "Windows emergency stop exceeded 100 ms")
            signal_ms = signal_ns / 1_000_000
        else:
            raise ValueError("Unknown Windows scenario")
    return {"verified": True, "source": bound["source"], "scenario": bound["scenario"], "reason": reason, "requested": len(requests),
            "received": len(received), "requestToCanvasMs": stats(delivery), "stopMs": signal_ms}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--source")
    args = parser.parse_args()
    try:
        print(json.dumps(verify(args.root, args.source), indent=2, sort_keys=True))
    except (OSError, TypeError, ValueError, KeyError, IndexError) as error:
        print(f"Windows verification failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
