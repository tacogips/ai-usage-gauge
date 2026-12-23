#!/usr/bin/env python3
"""Regression for the developer bundle workflow's required entry points."""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class GaugeBundleWorkflow(unittest.TestCase):
    def test_build_and_verification_tasks_exist(self):
        config = (ROOT / 'mise.toml').read_text()
        for name in ('build:gauge-bundle', 'verify:gauge-bundle'):
            with self.subTest(task=name):
                self.assertTrue('[tasks."' + name + '"]' in config, 'missing required ' + name + ' entry point')

    def test_task_implementation_scripts_exist(self):
        for path in ('scripts/gauge_bundle.py', 'tests/gauge_bundle.py'):
            with self.subTest(path=path):
                self.assertTrue((ROOT / path).is_file(), 'missing required ' + path)


if __name__ == '__main__':
    unittest.main()
