"""Compile and run the engine's standalone C++ policy tests."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class EnginePolicies(unittest.TestCase):
    def run_case(self, name):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / name
            subprocess.run([
                os.environ.get("CXX", "c++"), "-std=c++20", "-Wall", "-Wextra", "-Werror",
                "-I", str(ROOT / "chromium/lan"), str(ROOT / "tests" / f"{name}_test.cc"),
                "-o", str(binary),
            ], check=True)
            subprocess.run([str(binary)], check=True, timeout=30)

    def test_adaptive_dark_policy(self):
        self.run_case("adaptive_dark_policy")

    def test_content_blocker(self):
        self.run_case("content_blocker")

    def test_safe_browsing_update(self):
        self.run_case("safe_browsing_update")
