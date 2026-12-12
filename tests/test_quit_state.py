import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class QuitStateTests(unittest.TestCase):
    def test_deferred_cancelled_and_committed_quits(self):
        root = Path(__file__).resolve().parent.parent
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "quit-state-test"
            subprocess.run(
                [
                    os.environ.get("CXX", "c++"),
                    "-std=c++20",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-I",
                    str(root),
                    str(root / "tests" / "quit_state_test.cc"),
                    "-o",
                    str(binary),
                ],
                check=True,
            )
            subprocess.run([str(binary)], check=True)
