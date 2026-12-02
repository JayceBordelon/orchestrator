"""No use of the old product name but the listed ones."""
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "rename"))
import gate
import inventory


class GateTest(unittest.TestCase):
    def test_every_use_is_listed_with_its_reason(self):
        self.assertEqual(gate.problems(), [])

    def test_a_new_use_would_be_found(self):
        for line, name in [
            ("Run `build agent list` now", "command"),
            ("BUILD_RT_PANE_ID", "env"),
            ("~/.config/build/config.toml", "directory"),
            ("started by build, and", "product name"),
        ]:
            self.assertIn(name, [found for found, _ in inventory.classify(line)], line)
        self.assertEqual([name for name, _ in inventory.classify("cargo build --release")], ["tool, stays"])

    def test_the_files_a_build_script_waits_for_are_there(self):
        """The rename had made build.zig, Zig's own name, into one that is not there.
        Cargo then takes every build for stale, says nothing, and links anew each time."""
        root = Path(__file__).resolve().parent.parent
        script = (root / "crates/ghostty-vt/build.rs").read_text()
        block = script[script.index("cargo:rerun-if-changed=build.rs"):]
        block = block[:block.index("println!", 10)]
        names = re.findall(r'(vendor_dir|vendored_dir)\.join\("([^"]+)"\)', block)
        self.assertGreater(len(names), 5)
        for folder, name in names:
            place = root / "vendor" / ("libghostty-vt" if folder == "vendored_dir" else "") / name
            self.assertTrue(place.exists(), place)


if __name__ == "__main__":
    unittest.main()
