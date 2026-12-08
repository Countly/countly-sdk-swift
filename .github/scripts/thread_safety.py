#!/usr/bin/env python3
"""Compares the Thread Sanitizer reports of runs of the base and the head and writes a Markdown report."""
# Each report is named by its kind and, for each of its first two stacks, the first SDK function on it, so the same race
# keeps its name when line numbers move. An SDK function is one in a Swift source file that is not one of the
# benchmarks' own. Which reports a run prints depends on how its threads met, so each side runs
# more than once: a report fails the head only when every head run printed it and no base run did. Without base runs
# the head's reports are listed and nothing fails.
#
# usage: thread_safety.py [--base LOG [LOG ...]] --head LOG [LOG ...]
# Exit status: 1 when the head has a report that every head run printed and no base run did; 0 otherwise.

import argparse
import re
import sys

ESCAPES = re.compile(r"\x1b\[[0-9;]*m")
WARNING = re.compile(r"WARNING: ThreadSanitizer: (.+?)(?: \(pid=\d+\))?\s*$")
STACK = re.compile(r"^\s{2}\S.*:\s*$")
FRAME = re.compile(r"^\s+#\d+ (.+) (\S+) \([^()]*\)\s*$")
SWIFT_SOURCE = re.compile(r"([^/]+\.swift)(:\d+)*$")
BENCHMARK_SOURCES = {"BenchmarkSupport.swift", "CallCostBenchmarks.swift", "ServerAnswers.swift", "WorkCountBenchmarks.swift"}


def frame_of(frames):
    """The stack's first SDK function, else its first frame mentioning Countly, else its first frame."""
    for function, location in frames:
        source = SWIFT_SOURCE.search(location)
        if source and source.group(1) not in BENCHMARK_SOURCES:
            return function
    for function, _ in frames:
        if "Countly" in function:
            return function
    return frames[0][0] if frames else "unknown"


def reports(path):
    """The names of the Thread Sanitizer reports in one run's output."""
    names = set()
    kind = None
    stacks = []
    with open(path, encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = ESCAPES.sub("", raw.rstrip("\r\n"))
            match = WARNING.search(line)
            if match:
                kind, stacks = match.group(1), []
                continue
            if kind is None:
                continue
            if line.startswith("SUMMARY: ThreadSanitizer"):
                places = sorted({frame_of(frames) for frames in stacks[:2]})
                names.add(f"{kind}: {' / '.join(places)}")
                kind = None
            elif STACK.match(line):
                stacks.append([])
            elif stacks:
                frame = FRAME.match(line)
                if frame:
                    stacks[-1].append((frame.group(1), frame.group(2)))
    return names


def main():
    """Reads every run of both sides, prints the report and returns the exit status."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", nargs="*", default=[], help="output of each base run")
    parser.add_argument("--head", nargs="+", required=True, help="output of each head run")
    args = parser.parse_args()
    base = [reports(path) for path in args.base]
    head = [reports(path) for path in args.head]
    new = sorted(set.intersection(*head) - set.union(*base)) if base else []
    title = "Thread safety (Thread Sanitizer)"
    lines = [f"#### {title}" if base else f"#### {title}, head alone", ""]
    names = sorted(set.union(*base, *head))
    if names:
        lines += ["| Report | Base runs | Head runs |", "| --- | --- | --- |"]
        for name in names:
            in_base = f"{sum(name in run for run in base)} of {len(base)}" if base else "not run"
            in_head = sum(name in run for run in head)
            mark = " **new**" if name in new else ""
            lines.append(f"| {name.replace('|', '/')}{mark} | {in_base} | {in_head} of {len(head)} |")
        lines.append("")
    if new:
        lines.append(f"{len(new)} new: printed by every head run and by no base run.")
    elif base:
        lines.append("No report the base does not have.")
    else:
        lines.append("The base was not run, so nothing is compared.")
    print("\n".join(lines))
    return 1 if new else 0


if __name__ == "__main__":
    sys.exit(main())
