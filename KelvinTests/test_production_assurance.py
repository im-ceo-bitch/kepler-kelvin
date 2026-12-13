import contextlib
import io
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch
import verify_production as gate

ROOT = Path(__file__).resolve().parents[1]

class ProductionAssurance(unittest.TestCase):
    def test_child_failure_is_not_swallowed(self):
        with patch.object(gate.subprocess,'run',side_effect=subprocess.CalledProcessError(1,['fixture'])):
            with contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(subprocess.CalledProcessError): gate.run('fixture',['fixture'])
    def test_timeout_is_not_swallowed(self):
        with patch.object(gate.subprocess,'run',side_effect=subprocess.TimeoutExpired(['fixture'],1)):
            with contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(subprocess.TimeoutExpired): gate.run('fixture',['fixture'],timeout=1)
    def test_missing_apple_sdk_cannot_downgrade(self):
        with patch('sys.argv',['verify_production.py','--apple-runner']), patch.object(gate.subprocess,'check_output',return_value='25.0'), patch.object(gate,'run') as run:
            with self.assertRaises(RuntimeError): gate.main()
            run.assert_not_called()
    def test_diagnostic_events_are_constant(self):
        state=(ROOT/'Kelvin/App/KelvinState.swift').read_text()
        block=state.split('enum KelvinDiagnostics {',1)[1].split('// Observable compatibility facade',1)[0]
        self.assertEqual(block.count('logger.error('),2)
        self.assertIn('logger.error("operation_failed")',block)
        self.assertIn('logger.error("storage_open_failed")',block)
        self.assertNotIn('\\(',block)
        self.assertNotIn('localizedDescription',block)
        self.assertIn('KelvinDiagnostics.operationFailed()',state)
        self.assertIn('KelvinDiagnostics.storageOpenFailed()', (ROOT/'Kelvin/App/KelvinStateLifecycle.swift').read_text())
    def test_gate_inventory(self):
        for name,sources in gate.SWIFT_CHECKS.items():
            self.assertTrue((ROOT/'KelvinTests'/f'{name}.swift').is_file())
            for path in sources:
                if path!='-I': self.assertTrue((ROOT/path).exists(),path)
        script=(ROOT/'KelvinTests/verify_production.py').read_text()
        self.assertIn('check=True, timeout=timeout',script)
        self.assertIn('run_strict_unittest.py',script)
        self.assertIn("'KelvinPassKit','release'",script)
        self.assertIn("'SpyderIdentityKit','debug'",script)

if __name__ == '__main__': unittest.main()
