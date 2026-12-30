"""Regression for clean Raven mirror preparation and link isolation."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("resident_check", Path(__file__).with_name("check.py"))
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class MirrorTest(unittest.TestCase):
    def test_clean_mirror_and_escaping_link(self):
        with tempfile.TemporaryDirectory(dir=check.raven_paths.output_dir()) as tmp:
            root = Path(tmp) / 'source'
            for rel in ('odin/resident_app/check.py', 'odin/resident_app/policy/transition.odin', 'scripts/odin-build.py'):
                path = root / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(rel)
            (root / 'odin' / 'escape').symlink_to(Path(tmp))
            class Run:
                R = Path(tmp) / 'run'
                problems = []
                def problem(self, message):
                    self.problems.append(message)
            run = Run()
            with patch.object(check, 'ROOT', root):
                dest = check.mirror(run, 'mirror')
            self.assertFalse((dest / '.raven').exists())
            self.assertTrue(any('escaping link' in p for p in run.problems))
            self.assertFalse(any('hash differs' in p for p in run.problems))


if __name__ == '__main__':
    unittest.main()
