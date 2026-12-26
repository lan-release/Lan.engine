#!/usr/bin/env python3
"""Apply chromium/patches/series and the startup hooks to Chromium. Run by apply.sh.

Start from the checkout's HEAD in a temporary directory. Apply the patches in series order, then the hooks.
Copy only changed files back to the checkout so a second run preserves timestamps and avoids a rebuild.
Checking each patch with `git apply --reverse --check` used to fail when a later patch edited its context.
For example, lan-demand-content-filter.patch edits lines next to the changes in extension-profiles.patch.

A file the checkout has changed some other way (an edit by hand) is set back to what the series makes, and said."""
from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))  # python3 -I omits the script directory.
import rebrand_strings  # noqa: E402


def series(patches: pathlib.Path) -> list[pathlib.Path]:
    names = [line.strip() for line in (patches / "series").read_text().splitlines()]
    return [patches / n for n in names if n and not n.startswith("#")]


def touched(patch: pathlib.Path) -> set[str]:
    """The paths a patch reads or writes (-p1), /dev/null left out."""
    paths = set()
    for line in patch.read_text(errors="replace").splitlines():
        m = re.match(r"^(?:\+\+\+ b|--- a)/(\S+)", line)
        if m:
            paths.add(m.group(1))
    return paths


# The hooks: (path, old, new, done). Each edit goes in once; `done` says it's in.
NOTIFIER = '''  main_parts->AddParts(
      std::make_unique<ChromeBrowserMainExtraPartsThreadNotifier>(
          std::move(threads_ready_closure)));'''
MAC = "chrome/browser/chrome_browser_main_mac.mm"
# The Objective-C classes that the host links against: data, after every function.
CLASSES = ["LanApplication", "LanBrowser", "LanEngineRuntime", "LanDownloadInfo", "LanSSLStatus"]
OBJC = "".join(f"_OBJC_CLASS_$_{c}\n_OBJC_METACLASS_$_{c}\n" for c in CLASSES)
HOOKS = [
    ("chrome/browser/chrome_browser_main.cc", NOTIFIER, NOTIFIER + '''
  if (lan::g_extra_parts_factory) {
    main_parts->AddParts(lan::g_extra_parts_factory());
  }''', "lan::g_extra_parts_factory"),
    ("chrome/browser/chrome_browser_main.cc", '#include "chrome/browser/chrome_browser_main.h"\n',
     '#include "chrome/browser/chrome_browser_main.h"\n\n#include "chrome/browser/lan_engine_hooks.h"\n',
     '#include "chrome/browser/lan_engine_hooks.h"'),
    (MAC, '#include "chrome/browser/chrome_browser_main_mac.h"\n',
     '#include "chrome/browser/chrome_browser_main_mac.h"\n\n#include "chrome/browser/lan_engine_hooks.h"\n',
     '#include "chrome/browser/lan_engine_hooks.h"'),
    (MAC, '''  // Create the app delegate by requesting the shared AppController.
  CHECK_EQ(nil, NSApp.delegate);''', '''  // Lan's app keeps its own delegate and main menu.
  if (lan::g_embedder_owns_app) {
    return content::RESULT_CODE_NORMAL_EXIT;
  }

  // Create the app delegate by requesting the shared AppController.
  CHECK_EQ(nil, NSApp.delegate);''', "lan::g_embedder_owns_app) {\n    return"),
    (MAC, '''void ChromeBrowserMainPartsMac::DidEndMainMessageLoop() {
  [AppController.sharedController didEndMainMessageLoop];''', '''void ChromeBrowserMainPartsMac::DidEndMainMessageLoop() {
  if (lan::g_embedder_owns_app) {
    return;
  }
  [AppController.sharedController didEndMainMessageLoop];''',
     "if (lan::g_embedder_owns_app) {\n    return;\n  }\n  [AppController"),
    ("chrome/app/framework.exports", "_ChromeMain\n", "_ChromeMain\n_LanEngineMain\n" + OBJC,
     "_OBJC_CLASS_$_LanBrowser"),
    # framework.order places class data after every function and _ChromeMain last among functions.
    ("chrome/app/framework.order", "\n_ChromeMain\n", "\n_LanEngineMain\n_ChromeMain\n" + OBJC,
     "_OBJC_CLASS_$_LanBrowser"),
]
BUILD_GN = "chrome/BUILD.gn"


def hook(work: pathlib.Path) -> None:
    for path, old, new, done in HOOKS:
        p = work / path
        s = p.read_text()
        if done in s:
            continue
        if s.count(old) != 1:
            sys.exit(f"apply.sh: {path} doesn't have the expected text once; update the hook")
        p.write_text(s.replace(old, new))
    # chrome_dll depends on //lan:core.
    p = work / BUILD_GN
    s = p.read_text()
    if '"//lan:core"' not in s:
        i = s.index('target(_dll_target_type, "chrome_dll")')
        anchor = '      "//chrome/common/profiler",\n'
        j = s.index(anchor, i)
        p.write_text(s[:j + len(anchor)] + '      "//lan:core",\n' + s[j + len(anchor):])


def pristine(src: pathlib.Path, paths: list[str]) -> dict[str, bytes | None]:
    """Read the original files in one git process. New files have no entry in HEAD."""
    r = subprocess.run(["git", "-C", str(src), "cat-file", "--batch"], check=True, capture_output=True,
                       input="".join(f"HEAD:{p}\n" for p in paths).encode())
    out, at = {}, 0
    for path in paths:
        end = r.stdout.index(b"\n", at)
        header = r.stdout[at:end].split()
        if header[-1] == b"missing":
            out[path], at = None, end + 1
            continue
        size = int(header[2])
        out[path], at = r.stdout[end + 1:end + 1 + size], end + 1 + size + 1
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("--patches", default=str(HERE / "patches"))
    ap.add_argument("--no-hooks", action="store_true", help="apply the patch series without the framework hooks")
    ap.add_argument("--dry-run", action="store_true", help="say which files would change, write nothing")
    args = ap.parse_args()
    src = pathlib.Path(args.src).resolve()
    patches = series(pathlib.Path(args.patches).resolve())

    paths = set().union(*(touched(p) for p in patches)) if patches else set()
    if not args.no_hooks:
        paths |= {h[0] for h in HOOKS} | {BUILD_GN}
        # Chromium's product strings and their translations say Lan (rebrand_strings.py).
        paths |= set(rebrand_strings.files(lambda path: (pristine(src, [path])[path] or b"").decode("utf-8")))

    with tempfile.TemporaryDirectory() as tmp:
        work = pathlib.Path(tmp)
        for path, data in pristine(src, sorted(paths)).items():
            if data is not None:
                (work / path).parent.mkdir(parents=True, exist_ok=True)
                (work / path).write_bytes(data)
        for patch in patches:
            # Outside any git repository, git apply patches the folder it runs in.
            r = subprocess.run(["git", "apply", str(patch)], cwd=work, capture_output=True, text=True)
            if r.returncode != 0:
                sys.stderr.write(r.stderr)
                name = patch.relative_to(pathlib.Path(args.patches).resolve())
                print(f"apply.sh: {name} doesn't apply to Chrome's files (after the patches before it in the series)",
                      file=sys.stderr)
                return 1
        if not args.no_hooks:
            hook(work)
            rebrand_strings.apply(work, rebrand_strings.grit_ids(src))

        for path in sorted(paths):
            made, target = work / path, src / path
            want = made.read_bytes() if made.exists() else None
            have = target.read_bytes() if target.exists() else None
            if want == have:
                continue
            if args.dry_run:
                print(f"would {'remove' if want is None else 'patch'} {path}")
            elif want is None:
                target.unlink()
                print(f"removed {path}")
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(want)
                print(f"patched {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
