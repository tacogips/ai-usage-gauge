import os
from pathlib import Path
import tempfile
import unittest
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from gauge_bundle_paths import open_directory_chain, require_private_directory


class BundlePathsTest(unittest.TestCase):
    def test_pins_real_directory_and_rejects_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            directory = root / 'space name'
            directory.mkdir(mode=0o700)
            fd = open_directory_chain(str(directory))
            try:
                self.assertEqual(require_private_directory(fd).st_ino, directory.stat().st_ino)
                directory.chmod(0o777)
                with self.assertRaises(ValueError):
                    require_private_directory(fd)
            finally:
                os.close(fd)
            (root / 'link').symlink_to(directory)
            with self.assertRaises(OSError):
                open_directory_chain(str(root / 'link'))
            with self.assertRaises(ValueError):
                open_directory_chain(str(root) + '/./space name')


if __name__ == '__main__':
    unittest.main()
