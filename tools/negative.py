#!/usr/bin/env python3
"""Mutate valid evidence, reseal it, and drive the actual verifier."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from verify import seal


def change_json(path, change):
    content = json.loads(path.read_text())
    change(content)
    path.write_text(json.dumps(content, sort_keys=True) + "\n")


def change_trace(path, change):
    content = [json.loads(line) for line in path.read_text().splitlines()]
    change(content)
    path.write_text("".join(json.dumps(record, sort_keys=True) + "\n" for record in content))


def shift_first_point(records):
    first = next(record for record in records if record["kind"] == "down")
    first["point"]["x"] = 0.61


def move_deadline(records):
    records[0]["deadlineNs"] += 1


def change_dispatch(records):
    records[1]["index"] = records[0]["index"]


def change_owner(records):
    first = next(record for record in records if record["kind"] == "up")
    first["button"] = "right"


def stop_too_late(record):
    record["signal"]["timeNs"] -= 105_000_000


def omit_case(campaign):
    campaign["cases"].pop()
    campaign["expected"].pop()



def pixel_control_cases():
    emitted = Path("pixel-release")
    timed_out = Path("pixel-timeout")

    def sample(records, **fields):
        next(row for row in reversed(records) if row["kind"] == "pixel").update(fields)

    def shorten(receipt):
        receipt["result"]["endedNs"] = receipt["result"]["startedNs"] + 1

    return [
        ("wrong-pixel", lambda p: change_trace(p / emitted / "observed.ndjson",
                                               lambda rows: sample(rows, value=0xBE7A10)),
         "pixel release lacks a matching sampled color", True),
        ("outside-swatch", lambda p: change_trace(p / emitted / "observed.ndjson",
                                                   lambda rows: sample(rows, detail="other-window")),
         "pixel sample lacks the authorized swatch identity", True),
        ("early-timeout", lambda p: change_json(p / timed_out / "result.json", shorten),
         "timeout ended before its declared bound", True),
        ("late-control", lambda p: change_json(p / emitted / "result.json",
                                                lambda row: row["signal"].update(timeNs=row["finalTimeNs"])),
         "pointer request precedes the matching pixel sample", True),
    ]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--source", required=True)
    args = parser.parse_args()
    verify = Path(__file__).with_name("verify.py")

    def invoke(root):
        return subprocess.run([sys.executable, str(verify), str(root), "--source", args.source],
                              capture_output=True, text=True, timeout=20)

    baseline = invoke(args.root)
    if baseline.returncode:
        sys.exit("Baseline is invalid: " + baseline.stderr)
    prefix = Path("click-drag-repeat")
    controls = [
        ("coordinate", lambda p: change_trace(p / prefix / "observed.ndjson", shift_first_point), "coordinate mismatch", True),
        ("owner", lambda p: change_trace(p / prefix / "observed.ndjson", change_owner), "button mismatch", True),
        ("order", lambda p: change_trace(p / prefix / "requested.ndjson", change_dispatch), "duplicate or reordered", True),
        ("schedule", lambda p: change_trace(p / "legacy-right-double/requested.ndjson", move_deadline), "independent schedule", True),
        ("trap", lambda p: change_json(p / "switch-after-repeat/decoy.json",
                                      lambda row: row.update(hitCount=1)), "decoy received a click", True),
        ("stop-sla", lambda p: change_json(p / "stop-held/result.json", stop_too_late), "stop SLA missed", True),
        ("denominator", lambda p: change_json(p / "campaign.json", omit_case), "denominator mismatch", True),
        ("plan", lambda p: change_json(p / prefix / "plan.json", lambda row: row.update(inputCount=28)),
         "independent plan mismatch", True),
        ("corrupt", lambda p: (p / prefix / "observed.ndjson").write_text("garbled"), "manifest mismatch", False),
        ("missing", lambda p: (p / prefix / "requested.ndjson").unlink(), "missing or oversized requested.ndjson", True),
        ("input", lambda p: change_json(p / prefix / "recipe.json", lambda row: row.update(name="wrong")),
         "input identity mismatch", True),
    ]
    profile = json.loads(baseline.stdout)["profile"]
    if profile == "pixel":
        controls = pixel_control_cases()
    elif profile != "demo":
        sys.exit("Use a demo or pixel campaign as the negative-control baseline.")
    outcomes = []
    with tempfile.TemporaryDirectory(dir=args.root.parent, prefix=".negative-") as scratch:
        tree = Path(scratch) / "case"
        for name, mutate, reason, reseal in controls:
            shutil.copytree(args.root, tree)
            mutate(tree)
            if reseal:
                seal(tree)
            attempt = invoke(tree)
            if attempt.returncode != 1 or reason not in attempt.stderr:
                sys.exit(f"{name} failed the negative control: {attempt.stderr}")
            outcomes.append({"case": name, "exit": attempt.returncode, "reason": attempt.stderr.strip(),
                             "manifestRecomputed": reseal})
            shutil.rmtree(tree)
    print(json.dumps({"controls": outcomes, "source": args.source, "verified": True}, indent=2))


if __name__ == "__main__":
    main()
