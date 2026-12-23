"""Prevent regression to the Darwin.flock struct/function name collision."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

class MacFileLockCalls(unittest.TestCase):
    def test_all_mac_calls_resolve_to_the_unqualified_posix_function(self):
        mac = ROOT / "Kelvin/Mac"
        for source in mac.rglob("*.swift"):
            self.assertNotRegex(source.read_text(), r"\bDarwin\.flock\s*\(", str(source))
        app = (mac / "KelvinMacApp.swift").read_text()
        setup = (mac / "ZeroSetup/KelvinZeroRuntime.swift").read_text()
        self.assertIn("import Darwin", app)
        self.assertIn("import Darwin", setup)
        self.assertIn("flock(fd, LOCK_EX | LOCK_NB) != 0", app)
        self.assertIn("flock(fd, LOCK_UN)", app)
        self.assertIn("flock(fd,LOCK_EX|LOCK_NB)==0", setup)
        self.assertIn("throw SetupError.busy", setup)
        self.assertIn("EWOULDBLOCK || code == EAGAIN", app)

if __name__ == "__main__":
    unittest.main()
