#!/usr/bin/env python3
"""Verify the Chromium backports in the build and bind them to the packaged framework."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tarfile
import tempfile

PATCHES = Path(__file__).resolve().parents[1] / "chromium" / "patches"


def stream_digest(stream):
    digest = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(block)
    return digest.hexdigest()


def file_digest(path):
    with path.open("rb") as stream:
        return stream_digest(stream)


def verify_source(src, patches, version, revision):
    config = json.loads((patches / "security/backports.json").read_text())
    head = subprocess.check_output(["git", "-C", str(src), "rev-parse", "HEAD"], text=True).strip()
    if (version, revision) != (config["chromium_version"], config["chromium_revision"]) or head != revision:
        raise ValueError("Chromium checkout and security backports must match chromium.pin")

    entries = [line.strip() for line in (patches / "series").read_text().splitlines()]
    security = [name for name in entries if name.startswith("security/")]
    records = config["backports"]
    names = [f"security/{record['cve']}.patch" for record in records]
    if security != names or len(names) != len(set(names)):
        raise ValueError("security backports differ from the patch series")

    verified = []
    for name, record in zip(names, records):
        cve, commit = record["cve"], record["upstream_commit"]
        if not re.fullmatch(r"CVE-\d{4}-\d{4,}", cve) or not re.fullmatch(r"[0-9a-f]{40}", commit):
            raise ValueError(f"invalid upstream security record: {name}")
        patch = patches / name
        content = patch.read_bytes()
        digest = hashlib.sha256(content).hexdigest()
        headers = content.decode().splitlines()
        if (digest != record["patch_sha256"] or f"CVE: {cve}" not in headers
                or f"Upstream: https://chromium.googlesource.com/chromium/src/+/{commit}" not in headers):
            raise ValueError(f"{cve}: upstream reference or patch digest differs")
        files = record["files"]
        targets = {line[6:] for line in headers if line.startswith("+++ b/")}
        if not files or set(files) != targets:
            raise ValueError(f"{cve}: patched file list differs")
        for filename, expected in files.items():
            path = PurePosixPath(filename)
            if path.is_absolute() or ".." in path.parts or file_digest(src / path) != expected:
                raise ValueError(f"{cve}: patched source differs: {filename}")
        check = subprocess.run(["git", "-C", str(src), "apply", "--reverse", "--check", str(patch.resolve())],
                               capture_output=True, text=True)
        if check.returncode:
            raise ValueError(f"{cve}: the patch cannot be reversed in the Chromium checkout: {check.stderr.strip()}")
        verified.append({"cve": cve, "upstream_commit": commit, "patch_sha256": digest})
    return {"schema": 1, "chromium_version": version, "chromium_revision": revision, "backports": verified}


def check_archive(archive, version, binary_digest):
    versions = ("Lan Framework.framework", "Versions")
    current_found = binary_found = False
    with tarfile.open(archive, "r|xz") as bundle:
        for item in bundle:
            name = PurePosixPath(item.name)
            parts = name.parts
            if not parts or parts[0] not in ("Lan Framework.framework", "licenses") or ".." in parts:
                raise ValueError(f"unexpected archive entry: {item.name}")
            if parts[:2] != versions or len(parts) < 3:
                continue
            if parts[2] == "Current":
                if len(parts) != 3 or current_found or not item.issym() or item.linkname != version:
                    raise ValueError(f"incorrect framework version link in {archive.name}")
                current_found = True
            elif parts[2] != version:
                raise ValueError(f"unexpected framework version in {archive.name}: {parts[2]}")
            elif parts[3:] == ("Lan Framework",):
                if binary_found or not item.isfile() or stream_digest(bundle.extractfile(item)) != binary_digest:
                    raise ValueError(f"framework binary in {archive.name} differs from the build")
                binary_found = True
    if not current_found or not binary_found:
        raise ValueError(f"{archive.name} lacks the current framework binary or version link")


def record_build(record, result):
    with tempfile.NamedTemporaryFile(mode="w", dir=record.parent, delete=False) as output:
        pending = Path(output.name)
        try:
            output.write(json.dumps(result, indent=2) + "\n")
            output.flush()
            os.replace(pending, record)
        finally:
            pending.unlink(missing_ok=True)


def verify(operation, src, binary, record, version, revision, archive=None, patches=PATCHES):
    report = verify_source(src, patches, version, revision)
    binary_digest = file_digest(binary)
    built = {**report, "framework_sha256": binary_digest}
    if operation == "build":
        record_build(record, built)
        return
    if not record.is_file() or json.loads(record.read_text()) != built:
        raise ValueError("run make build to verify this framework against the current backports")
    check_archive(archive, version, binary_digest)
    report["archive_sha256"] = file_digest(archive)
    Path(str(archive) + ".security.json").write_text(json.dumps(report, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("build", "package"))
    parser.add_argument("src", type=Path)
    parser.add_argument("binary", type=Path)
    parser.add_argument("record", type=Path)
    parser.add_argument("version")
    parser.add_argument("revision")
    parser.add_argument("archive", type=Path, nargs="?")
    args = parser.parse_args()
    if (args.operation == "package") != (args.archive is not None):
        parser.error("only package takes an archive")
    try:
        verify(**vars(args))
    except (OSError, KeyError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit(f"Engine security verification failed: {error}")


if __name__ == "__main__":
    main()
