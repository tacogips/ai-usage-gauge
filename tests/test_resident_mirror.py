"""Check resident verification through a relocated Raven output directory."""
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import Mock


class ResidentMirror(unittest.TestCase):
    def test_relocated_output_and_escaping_link(self):
        mirror = runpy.run_path("odin/resident_app/check.py")["mirror"]
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            output = root / "build output"
            output.mkdir()
            alias = root / ".raven"
            alias.symlink_to(output, target_is_directory=True)
            for name in ("odin/resident_app/check.py", "odin/resident_app/policy/transition.odin",
                         "scripts/odin-build.py", "bin/raven"):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("fixture")
            (root / "bin/raven-ir").symlink_to("raven")
            (root / "bin/raven-lean").symlink_to("raven-ir")
            run = Mock(R=alias)
            mirror.__globals__["ROOT"] = root
            mirror(run, "valid")
            run.problem.assert_not_called()
            (root / "bin/escape").symlink_to(root / "bin/raven")
            (root / "bin/indirect").symlink_to("escape")
            mirror(run, "invalid")
            self.assertEqual(run.problem.call_count, 2)
            for call in run.problem.call_args_list:
                self.assertIn("mirror contains escaping link", call.args[0])


if __name__ == "__main__":
    unittest.main()
