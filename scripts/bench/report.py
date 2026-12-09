#!/usr/bin/env python3
# Copyright 2026 Han Li and contributors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Builds the benchmark table from the per-run hyperfine JSON files.

bench.sh and bench.ps1 run one hyperfine invocation per case, tool and round,
and name each export <case>__<tool>__r<round>.json. This script pools the
individual runs of every round for a case and tool, and prints a Markdown
table with the mean, the standard deviation and the minimum and maximum.

Usage: report.py RESULTS_DIR [--title TITLE] [--meta TEXT]...
"""

import argparse
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

CASES = [
    ("hook", "Prompt hook"),
    ("runtime", "Run the runtime (activation or shims)"),
    ("exec", "Run the runtime (exec)"),
    ("current", "Read the selected version"),
    ("switch", "Switch the version in a project"),
    ("shell", "Start a shell with the activation"),
]

TOOLS = ["vfox-pr", "vfox-main", "asdf", "mise", "proto"]


def load(results: Path):
    samples = defaultdict(list)
    versions = set()
    for path in sorted(results.glob("*__*__r*.json")):
        case, tool, _ = path.stem.split("__", 2)
        data = json.loads(path.read_text(encoding="utf-8"))
        versions.add(data.get("metadata", {}).get("hyperfine_version", "?"))
        for result in data["results"]:
            for run in result.get("measurements", []):
                samples[(case, tool)].append(run["time_wall_clock"]["value"] * 1000.0)
    return samples, versions


def fmt(values):
    if not values:
        return "n/a"
    mean = statistics.fmean(values)
    sd = statistics.stdev(values) if len(values) > 1 else 0.0
    return f"{mean:.1f} ± {sd:.1f} ({min(values):.1f}–{max(values):.1f})"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path)
    parser.add_argument("--title", default="Benchmark")
    parser.add_argument("--meta", action="append", default=[])
    args = parser.parse_args()

    samples, versions = load(args.results)
    if not samples:
        print(f"no hyperfine results in {args.results}", file=sys.stderr)
        return 1

    tools = [t for t in TOOLS if any(tool == t for _, tool in samples)]
    print(f"### {args.title}")
    print()
    for line in args.meta:
        print(f"- {line}")
    print(f"- hyperfine {', '.join(sorted(versions))}; times in ms: mean ± sd (min–max), pooled over the rotated rounds")
    print()
    print("| Case | " + " | ".join(tools) + " |")
    print("|---|" + "---:|" * len(tools))
    for case, label in CASES:
        cells = []
        for tool in tools:
            if case == "hook" and tool == "asdf":
                cells.append("n/a (shims)")
            else:
                cells.append(fmt(samples.get((case, tool), [])))
        print(f"| {label} | " + " | ".join(cells) + " |")
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
