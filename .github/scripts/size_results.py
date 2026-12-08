#!/usr/bin/env python3
"""Measures what a built SDK object adds to an app and writes it in the result format perf_report.py reads."""
# For each Mach-O object, as Swift Package Manager builds a library target for an app to link: its size once debug
# symbols are stripped, the size of its code and C strings (log text included) and of its data sections, how many Swift
# types (classes, structs and enums) it defines and how many functions. Every value is exact and none depends on the
# folder the object was built in, so builds of the base and the head compare byte for byte.
#
# usage: size_results.py --out FILE NAME=OBJECT [NAME=OBJECT ...]

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

# each entry of the type list is a 32-bit relative pointer to one type's descriptor
TYPE_ENTRY_BYTES = 4


def run(*args):
    """Runs a command and returns its standard output."""
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def sections(binary):
    """The size of every section of the object, keyed by (segment, section), zero-fill sections left out."""
    sizes = {}
    for line in run("size", "-m", binary).splitlines():
        match = re.match(r"\s*Section \((\S+), (\S+)\): (\d+)(.*)", line)
        if match and "zerofill" not in match.group(4):
            sizes[(match.group(1), match.group(2))] = int(match.group(3))
    return sizes


def measure(name, binary):
    """The size entries of one object, named <name>.<metric>."""
    with tempfile.TemporaryDirectory() as work:
        stripped = os.path.join(work, "stripped")
        subprocess.run(["strip", "-S", "-x", "-o", stripped, binary], check=True, capture_output=True)
        stripped_bytes = os.path.getsize(stripped)
    sizes = sections(binary)
    if not sizes:
        sys.exit(f"size_results: no sections read from {binary}")
    data = sum(size for (segment, section), size in sizes.items() if segment.startswith("__DATA") and section not in ("__bss", "__common"))
    functions = sum(1 for line in run("nm", "-m", "-U", binary).splitlines() if "(__TEXT,__text)" in line)

    def entry(metric, unit, value):
        """One exact count, lower is better."""
        return {"metric": f"{name}.{metric}", "unit": unit, "better": "lower", "value": value}

    return [
        entry("binary_bytes", "bytes", stripped_bytes),
        entry("code_bytes", "bytes", sizes.get(("__TEXT", "__text"), 0)),
        entry("cstring_bytes", "bytes", sizes.get(("__TEXT", "__cstring"), 0)),
        entry("data_bytes", "bytes", data),
        entry("types", "", sizes.get(("__TEXT", "__swift5_types"), 0) // TYPE_ENTRY_BYTES),
        entry("functions", "", functions),
    ]


def main():
    """Parses the arguments and writes the entries of every object to the output file."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, help="result file to write")
    parser.add_argument("binaries", nargs="+", metavar="NAME=OBJECT", help="a name for the entries and the object")
    args = parser.parse_args()
    entries = []
    for pair in args.binaries:
        name, sep, binary = pair.partition("=")
        if not sep or not os.path.isfile(binary):
            sys.exit(f"size_results: expected NAME=OBJECT with an existing object, got {pair}")
        entries += measure(name, binary)
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(entries, fh, indent=2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
