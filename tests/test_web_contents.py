import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "chromium/check-web-contents.py"
spec = importlib.util.spec_from_file_location("web_contents", SCRIPT)
web_contents = importlib.util.module_from_spec(spec)
spec.loader.exec_module(web_contents)


class WebContentsDelegateTests(unittest.TestCase):
    def test_missing_and_obsolete_methods_are_reported(self):
        mapped = web_contents.covered_methods(web_contents.COVERAGE.read_text())
        stale = "RunFileChooser"
        self.assertIn(stale, mapped)
        methods = (mapped - {stale}) | {"OpenANewChooser"}
        declarations = "\n".join(f"  virtual void {name}();" for name in sorted(methods))
        declaration = ("class CONTENT_EXPORT WebContentsDelegate {\n"
                       "  virtual ~WebContentsDelegate();\n"
                       "  // virtual bool OldCommentOnly();\n" + declarations + "\n};\n")
        with tempfile.TemporaryDirectory() as tmp:
            header = Path(tmp) / web_contents.HEADER
            header.parent.mkdir(parents=True)
            header.write_text(declaration)
            result = subprocess.run([sys.executable, "-I", str(SCRIPT), tmp], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr.splitlines(), [
            f"New WebContentsDelegate::OpenANewChooser needs a row in {web_contents.COVERAGE.name}",
            f"WebContentsDelegate::{stale} no longer exists in Chromium",
        ])

    def test_duplicate_methods_are_rejected(self):
        row = "RunFileChooser\tscenarios upload-picker\t<input type=file>\n"
        with self.assertRaisesRegex(ValueError, "duplicate method"):
            web_contents.covered_methods(row + row)


if __name__ == "__main__":
    unittest.main()
