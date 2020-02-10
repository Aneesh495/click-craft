#!/usr/bin/env python3
"""Check action replay from a real Click Craft Windows canvas session."""
import argparse
import json
from pathlib import Path
import sys

from oracle import parse, replay
from verify import ACTIONS, compare, lines, require, stats


def observed_before_crash(received, crash, reset, closed):
    return (received[-1]["receivedNs"] <= crash <= reset["receivedNs"] <= closed["receivedNs"]
            <= crash + 500_000_000)


def verify(root, expected_source=None):
    bound = parse(root / "run.json", 65_536)
    if expected_source:
        require(bound["source"] == expected_source, "Windows source identity mismatch")
    scenario = bound["scenario"]
    result = None if scenario == "crash" else parse(root / "result.json", 65_536)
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
    require(records[-1]["value"] == len(received), "Windows terminal count mismatch")
    if result:
        require(result["childExit"] == 0, "Windows receiver exited unsuccessfully")
        require(result["result"]["requestedCount"] == len(received), "Windows result count mismatch")
    else:
        require(not (root / "result.json").exists(), "crashed Windows controller wrote a normal result")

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
    recovery_ms = None
    reset_cause = None
    reason = result["result"]["reason"] if result else "crashed"
    readiness = [row for row in records if row["kind"] == "ready"]
    if scenario in {"ready-timeout", "ready-release"}:
        require(bound["initiallyReady"] is False and readiness and readiness[0]["value"] == 0,
                "Windows canvas did not begin with Ready off")
    if scenario == "ready-timeout":
        condition = next(step for step in plan["instructions"] if step["operation"] == "ready")
        final = result["result"]
        require(reason == "readyTimeout" and not received and all(row["value"] == 0 for row in readiness),
                "Windows Ready timeout emitted input or changed Ready")
        require(final["endedNs"] - final["startedNs"] >= (condition["offsetMs"] + condition["value"]) * 1_000_000,
                "Windows Ready timeout ended before its bound")
    elif scenario == "crash":
        crash = parse(root / "crash.json", 65_536)["timeNs"]
        require(len(received) == 1 and lease == "left" and not cleanup and len(resets) == 1,
                "Windows crash did not leave one observed press for the canvas to clear")
        require(parse(root / "launcher.json", 65_536)["exitCode"] == 73,
                "Windows launcher did not observe the intentional crash exit")
        reset_cause = resets[0]["detail"]
        require(resets[0]["button"] == lease and reset_cause in {"controller-exited", "focus-loss"}
                and records[-1]["detail"] == "controller-exited", "Windows crash did not trigger guarded cleanup")
        require(observed_before_crash(received, crash, resets[0], records[-1]),
                "Windows crash recovery exceeded 500 ms or had impossible ordering")
        if reset_cause == "focus-loss":
            require(any(row["kind"] == "guard" and row["detail"] == "focus-loss"
                        and crash <= row["receivedNs"] <= resets[0]["receivedNs"] for row in records),
                    "Windows crash did not have a matching native focus-loss observation")
        recovery_ms = (resets[0]["receivedNs"] - crash) / 1_000_000
    elif scenario in {"complete", "ready-release"}:
        require(reason == "complete" and len(received) == len(expected) and lease is None and not cleanup and not resets,
                "Windows replay was incomplete")
        if scenario == "ready-release":
            require(len(readiness) == 2 and readiness[-1]["value"] == 1
                    and result["signalNs"] <= readiness[-1]["receivedNs"] <= requests[0]["requestedNs"],
                    "Windows pointer input preceded the Ready transition")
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
    summary = {"verified": True, "source": bound["source"], "scenario": bound["scenario"], "reason": reason,
               "requested": len(requests), "received": len(received), "requestToCanvasMs": stats(delivery),
               "stopMs": signal_ms}
    if scenario == "crash":
        summary.update(crashRecoveryMs=recovery_ms, resetCause=reset_cause)
    return summary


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
