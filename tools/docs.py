#!/usr/bin/env python3
"""Render diagrams or validate that editable and rendered copies are present."""
import argparse
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET

from matrix import ROOT


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    diagrams = ROOT / "docs/diagrams"
    sources = sorted(diagrams.glob("*.dot"))
    if len(sources) != 12:
        raise SystemExit("The architecture requires twelve editable diagrams.")
    for source in sources:
        rendered = source.with_suffix(".svg")
        if not args.check:
            subprocess.run(["dot", "-Tsvg", str(source), "-o", str(rendered)], check=True)
        svg = ET.parse(rendered).getroot()
        if not svg.tag.endswith("}svg"):
            raise SystemExit(f"Invalid SVG {rendered.name}")
        labels = [node.text for node in svg.iter() if node.tag.endswith("}text")]
        if any(label and label not in source.read_text() for label in labels):
            raise SystemExit(f"Stale diagram {rendered.name}")
    print(f"Checked {len(sources)} editable and rendered diagrams.")


if __name__ == "__main__":
    main()
