"""Frozen workload definitions, shared as input by generation and verification."""
from pathlib import Path
import json

ROOT = Path(__file__).resolve().parents[1]
CASE_MATRIX = {
    "click-drag-repeat": ("complete", "first-run.json"),
    "legacy-right-double": ("complete", "legacy.json"),
    "switch-after-repeat": ("focus", "first-run.json"),
    "switch-held": ("focus-held", "guard-hold.json"),
    "stop-held": ("stop", "guard-hold.json"),
    "modal-held": ("modal", "guard-hold.json"),
    "controller-crash": ("crash", "guard-hold.json"),
    "resize-held": ("resize", "guard-hold.json"),
    "ready-timeout": ("ready-timeout", "wait-ready.json"),
    "ready-release": ("ready-release", "wait-ready.json"),
    "pilot-1200": ("complete", "pilot"),
    "full-100000": ("complete", "full"),
    "pixel-timeout": ("pixel-timeout", "pixel-fixture"),
    "pixel-release": ("pixel-release", "pixel-fixture"),
}
PROFILES = {
    "demo": tuple(CASE_MATRIX)[:10],
    "pixel": ("pixel-timeout", "pixel-release"),
    "pilot": ("pilot-1200",),
    "full": ("full-100000",),
}


def paced(count, pause):
    return {
        "version": 2,
        "name": f"Paced canvas pulse x{count}",
        "entry": "main",
        "nodes": {
            "main": {"op": "repeat", "step": "cycle", "count": count},
            "cycle": {"op": "sequence", "steps": ["click", "dwell"]},
            "click": {"op": "click", "at": {"x": 0.46, "y": 0.55}},
            "dwell": {"op": "wait", "ms": pause},
        },
    }


def workload(case):
    scenario, reference = CASE_MATRIX[case]
    if reference == "full":
        content = json.dumps(paced(50_000, 62), indent=2, sort_keys=True).encode() + b"\n"
    elif reference == "pilot":
        content = json.dumps(paced(600, 62), indent=2, sort_keys=True).encode() + b"\n"
    elif reference == "pixel-fixture":
        sample = json.loads((ROOT / "examples/wait-pixel.json").read_bytes())
        sample["nodes"]["signal"]["timeoutMs"] = 800
        content = json.dumps(sample, indent=2, sort_keys=True).encode() + b"\n"
    else:
        content = (ROOT / "examples" / reference).read_bytes()
    return scenario, content
