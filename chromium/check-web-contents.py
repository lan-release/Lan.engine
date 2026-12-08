#!/usr/bin/env python3
"""Check the embedder's map against the WebContentsDelegate in a Chromium checkout."""
import argparse
import re
import sys
from pathlib import Path


HEADER = Path("content/public/browser/web_contents_delegate.h")
COVERAGE = Path(__file__).resolve().parents[1] / "tests/web-contents-delegate.tsv"


def delegate_methods(source):
    source = re.sub(r"//[^\n]*|/\*.*?\*/", "", source, flags=re.DOTALL)
    body = re.search(r"^class\s+CONTENT_EXPORT\s+WebContentsDelegate\b[^;{]*\{(.*?)^};",
                     source, flags=re.MULTILINE | re.DOTALL)
    if body is None:
        raise ValueError("cannot find the WebContentsDelegate declaration")
    names = set(re.findall(r"\bvirtual\s+[^;{(]*?\b(\w+)\s*\(", body.group(1)))
    return names - {"WebContentsDelegate"}


def covered_methods(source):
    methods = set()
    for line_no, line in enumerate(source.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 3 or not all(field.strip() for field in fields):
            raise ValueError(f"invalid method, coverage or description on line {line_no}")
        method = fields[0]
        if not method.isidentifier() or method in methods:
            raise ValueError(f"invalid or duplicate method {method!r} on line {line_no}")
        methods.add(method)
    if not methods:
        raise ValueError("the WebContentsDelegate coverage map is empty")
    return methods


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("src", type=Path, help="Chromium src checkout")
    args = parser.parse_args()
    try:
        mapped = covered_methods(COVERAGE.read_text())
        actual = delegate_methods((args.src / HEADER).read_text())
    except (OSError, ValueError) as error:
        sys.exit(str(error))
    for method in sorted(actual - mapped):
        print(f"New WebContentsDelegate::{method} needs a row in {COVERAGE.name}", file=sys.stderr)
    for method in sorted(mapped - actual):
        print(f"WebContentsDelegate::{method} no longer exists in Chromium", file=sys.stderr)
    if actual != mapped:
        return 1
    print(f"Matched {len(actual)} Chromium WebContentsDelegate methods.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
