"""Discover all client tests; a missing, skipped or failed test blocks release."""
from pathlib import Path
import sys
import unittest

if __name__ == '__main__':
    directory = Path(__file__).resolve().parent
    suite = unittest.defaultTestLoader.discover(str(directory), pattern='test_*.py')
    # This is a floor, not an exact count: new tests are discovered automatically.
    if suite.countTestCases() < 96:
        sys.exit('Incomplete client test discovery')
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    sys.exit(0 if result.wasSuccessful() and not result.skipped and not result.expectedFailures else 1)
