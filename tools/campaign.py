#!/usr/bin/env python3
"""Run a foreground campaign using a packaged Apple Silicon app."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import resource
import signal
import subprocess
import sys
import time

from matrix import PROFILES, ROOT, workload
from verify import seal


def record(path, data):
    staged = path.with_suffix(".tmp")
    staged.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    staged.replace(path)


def battery():
    try:
        result = subprocess.run(["/usr/sbin/ioreg", "-r", "-c", "AppleSmartBattery", "-a"],
                                check=True, capture_output=True, timeout=2)
        payload = plistlib.loads(result.stdout)
        if not payload and isinstance(payload, list):
            return {"available": False}
        fields = payload[0] if isinstance(payload, list) else payload
        milliamps = fields.get("Amperage")
        if isinstance(milliamps, int) and milliamps > 2 ** 63:
            milliamps -= 2 ** 64
        return {"available": True, "charging": fields.get("IsCharging"), "external": fields.get("ExternalConnected"),
                "milliamps": milliamps, "millivolts": fields.get("Voltage")}
    except (OSError, ValueError, subprocess.SubprocessError):
        return {"available": False}


def run_case(app, root, case, profile):
    scenario, content = workload(case)
    recipe = root / (case + ".input.json")
    recipe.write_bytes(content)
    trace = root / case
    samples = [{"offsetSeconds": 0.0, "battery": battery()}]
    next_sample = 30
    started = time.monotonic()
    resources = resource.getrusage(resource.RUSAGE_CHILDREN)
    timeout = {"pilot": 100, "full": 3660}.get(profile, 18)
    timed_out = False
    with (root / (case + ".command.log")).open("wb") as log:
        process = subprocess.Popen([str(app), "--fixture", str(recipe), str(trace), scenario],
                                   stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            while process.poll() is None:
                elapsed = time.monotonic() - started
                if elapsed > timeout:
                    timed_out = True
                    process.terminate()
                    break
                if elapsed >= next_sample:
                    samples.append({"offsetSeconds": round(elapsed, 3), "battery": battery()})
                    next_sample += 30
                time.sleep(.2 if profile in {"pilot", "full"} else .05)
            code = process.wait(timeout=3)
        except BaseException:
            # Keep intentional crash scope separate from a cancelled or timed-out campaign.
            try:
                os.killpg(process.pid, signal.SIGTERM)
                process.wait(timeout=3)
            except (ProcessLookupError, subprocess.TimeoutExpired):
                pass
            raise
    elapsed = time.monotonic() - started
    end = resource.getrusage(resource.RUSAGE_CHILDREN)
    if scenario == "crash":
        deadline = time.monotonic() + 3
        while not (trace / "canvas-end.json").is_file() and time.monotonic() < deadline:
            time.sleep(.025)
    samples.append({"offsetSeconds": round(elapsed, 3), "battery": battery()})
    entry = {
        "id": case, "scenario": scenario, "recipeSHA256": hashlib.sha256(content).hexdigest(),
        "exit": code, "timedOut": timed_out, "wallSeconds": round(elapsed, 6),
        "userCPUSeconds": round(end.ru_utime - resources.ru_utime, 6),
        "systemCPUSeconds": round(end.ru_stime - resources.ru_stime, 6),
    }
    record(root / (case + ".resources.json"), {"wallSeconds": entry["wallSeconds"],
                                             "userCPUSeconds": entry["userCPUSeconds"],
                                             "systemCPUSeconds": entry["systemCPUSeconds"],
                                             "wholeMachineBattery": samples})
    print(f"{case} exit={code} seconds={elapsed:.3f}", flush=True)
    return entry


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--profile", choices=PROFILES, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if platform.system() != "Darwin":
        parser.error("macOS desktop required")
    app = args.app.resolve(strict=True)
    source = plistlib.loads((app.parent.parent / "Info.plist").read_bytes())["CraftSourceSHA"]
    clean_source = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    dirty = subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True).strip()
    if source != clean_source or dirty:
        parser.error("use a clean checkout and an app packaged from its exact source")
    root = args.output.absolute()
    root.parent.mkdir(parents=True, exist_ok=True)
    root.mkdir(mode=0o700)
    campaign = {
        "source": source, "profile": args.profile, "expected": list(PROFILES[args.profile]), "cases": [],
        "platform": platform.machine(), "system": platform.mac_ver()[0], "requestedPowerIntervalSeconds": 30,
        "toolchain": subprocess.check_output(["swift", "--version"], text=True).splitlines()[0],
        "seed": None, "workload": "fixed-v1", "runID": root.name,
    }
    record(root / "campaign.json", campaign)
    try:
        for case in PROFILES[args.profile]:
            campaign["cases"].append(run_case(app, root, case, args.profile))
            record(root / "campaign.json", campaign)
    finally:
        seal(root)
    failed = [entry for entry in campaign["cases"] if entry["exit"] != (-9 if entry["scenario"] == "crash" else 0)]
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
