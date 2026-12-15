import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from oracle_gate import audit, FAMILIES


class TestTrayGate(unittest.TestCase):
    def test_controls(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "tray-host.run" / "manifest.json"
            logs = manifest.parent / "logs"
            logs.mkdir(parents=True)
            log = root / "check.log"
            log.write_text(f"PASS (manifest {manifest})\n")
            records = []

            def add(name, text):
                records.append(dict(name=name, status="ok", rc=0))
                (logs / (name + ".log")).write_text(text)

            def corpus(change=None):
                return "".join(f"CASE {i} {family} 0 = {int(key == change)}\n"
                               for i, (key, family) in enumerate(FAMILIES.items()))

            add("oracle-odin", corpus())
            lean = "".join(f"ORACLE {i} 0\n" for i in range(len(FAMILIES)))
            add("oracle-lean", lean)
            for key in FAMILIES:
                add(f"oracle-{key}-run", corpus(key))

            def save():
                manifest.write_text(json.dumps(dict(passed=True, failures=[], records=records)))

            save()
            audit(log, set())
            with self.assertRaises(ValueError):
                audit(log, {manifest.resolve()})
            record = next(r for r in records if r["name"] == "oracle-numbering-last-row-rejected-run")
            for rc in (-5, -11, 1, 3, 127, None):
                record["rc"] = rc
                save()
                with self.assertRaises(ValueError):
                    audit(log, set())
            record["rc"] = 0
            save()
            path = logs / (record["name"] + ".log")
            for bad in (corpus(), corpus("geometry-doubling-skipped"),
                        corpus("numbering-last-row-rejected").rsplit("CASE", 1)[0]):
                path.write_text(bad)
                with self.assertRaises(ValueError):
                    audit(log, set())
            path.write_text(corpus("numbering-last-row-rejected"))
            (logs / "oracle-lean.log").write_text(lean.replace("0 0", "0 1"))
            with self.assertRaises(ValueError):
                audit(log, set())


if __name__ == "__main__":
    unittest.main()
