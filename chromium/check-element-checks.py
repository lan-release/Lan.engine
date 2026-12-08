#!/usr/bin/env python3
"""check-element-checks.py <chromium src>

Find CHECKs on Chrome UI elements that may be absent in an embedded browser.
For example, cancelling Clear browsing data must work even when the element
tracker cannot find the hidden browser's view. Run after applying the patches.
"""
import pathlib
import re
import sys

LOOKUP = re.compile(r"(\w+)\s*=\s*(?:ui::)?ElementTracker::GetElementTracker\(\)\s*->\s*(?:GetUniqueElement|GetFirstMatchingElement)\(")
LOOKUP_START = re.compile(r"(\w+)\s*=\s*$")
CALL = re.compile(r"ElementTracker::GetElementTracker\(\)\s*->\s*(?:GetUniqueElement|GetFirstMatchingElement)\(")


def findings(src: pathlib.Path):
    root = src / "chrome" / "browser"
    for path in sorted(root.rglob("*")):
        if path.suffix not in (".cc", ".mm") or "test" in path.name or "/test/" in str(path):
            continue
        lines = path.read_text(errors="replace").splitlines()
        for i, line in enumerate(lines):
            if not CALL.search(line):
                continue
            # The variable the lookup is assigned to, on this line or the one before (clang-format splits them).
            m = LOOKUP.search(line) or (LOOKUP_START.search(lines[i - 1]) if i else None)
            if not m:
                continue
            name = m.group(1)
            for j in range(i + 1, min(i + 6, len(lines))):
                if re.search(rf"\b(?:CHECK|DCHECK|CHECK_NE)\(\s*{re.escape(name)}\b", lines[j]):
                    yield f"{path.relative_to(src)}:{j + 1}: {lines[j].strip()}"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    found = list(findings(pathlib.Path(sys.argv[1])))
    if found:
        print("Chrome requires a UI element that a hidden browser window may lack.")
        print("Handle a missing element at each location:")
        print("\n".join(f"  {f}" for f in found))
        sys.exit(1)
    print("element checks: none")


if __name__ == "__main__":
    main()
