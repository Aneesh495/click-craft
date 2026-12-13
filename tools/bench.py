#!/usr/bin/env python3
"""Measure release-mode offline expansion and fake-clock replay."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import resource
import subprocess
import tempfile
import time

from matrix import ROOT, workload


def run(cli, recipe):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    begin = time.monotonic_ns()
    result = subprocess.run([str(cli), "simulate", str(recipe)], capture_output=True, check=True, timeout=30)
    elapsed = (time.monotonic_ns() - begin) / 1_000_000
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    data = json.loads(result.stdout)
    if data["mode"] != "simulated" or data["result"]["reason"] != "complete" or data["plannedCount"] != 100_000:
        raise ValueError("Incomplete or non-simulated workload")
    return {"wallMs": elapsed, "userCPUms": 1000 * (after.ru_utime - before.ru_utime),
            "systemCPUms": 1000 * (after.ru_stime - before.ru_stime),
            "events": data["result"]["requestedCount"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    args = parser.parse_args()
    work = ROOT / ".evidence"
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as scratch:
        recipe = Path(scratch) / "bench.json"
        _, content = workload("full-100000")
        recipe.write_bytes(content)
        result = {
            "mode": "offline-fake-clock", "platform": platform.platform(),
            "source": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
            "workloadSHA256": hashlib.sha256(content).hexdigest(),
            "binarySHA256": hashlib.sha256(args.cli.read_bytes()).hexdigest(),
            "toolchain": subprocess.check_output(["swift", "--version"], text=True).splitlines()[0],
            "warmup": run(args.cli.resolve(), recipe),
            "samples": [run(args.cli.resolve(), recipe) for _ in range(5)],
        }
        print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
