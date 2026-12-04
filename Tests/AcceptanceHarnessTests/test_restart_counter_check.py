import importlib.util
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

def load(name, relative):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

c = load('counter_check', 'scripts/restart-reconfirmation-counter-check.py')
h = load('harness', 'scripts/provider-acceptance-harness.py')

def row(**overrides):
    base = dict(reconfirm_bound_seconds=c.RECONFIRM_BOUND, saw_recovery_stale=True,
                reconfirmed_after_seconds=2.0, ended_in_window=False)
    base.update(overrides)
    return base

class CounterCheckTests(unittest.TestCase):
    def test_bounds_match_the_harness_and_the_host(self):
        self.assertEqual(c.LIFECYCLE_TICK, h.LIFECYCLE_TICK)
        self.assertEqual(c.TIMER_LEEWAY, h.TIMER_LEEWAY)
        self.assertEqual(c.STARTUP_RECONCILIATION_ALLOWANCE, h.STARTUP_RECONCILIATION_ALLOWANCE)
        self.assertEqual(c.STARTUP_RECONCILIATION_ALLOWANCE, h.HOST_STARTUP_BLIND_WINDOW)
        self.assertLess(c.RECONFIRM_BOUND, c.LIFECYCLE_TICK,
                        'the startup reconciliation must be proven faster than the periodic tick')
        self.assertGreater(c.WINDOW, c.RECONFIRM_BOUND)
        pumps = (ROOT / 'Sources/ServerHost/HostPumps.swift').read_text()
        self.assertIn('schedule(every: configuration.lifecycleInterval, leeway: .seconds(5))', pumps)
        self.assertIn('hostPumps.startInitialLifecycleTick()', (ROOT / 'Sources/ServerHost/ServerHost.swift').read_text())

    def test_classification_only_passes_a_reconfirmation_inside_the_first_tick_bound(self):
        self.assertEqual(c.classify(row()), ('pass', None))
        self.assertEqual(c.classify(row(reconfirmed_after_seconds=None))[1],
                         'restart_never_reconfirms_matching_live_control')
        self.assertEqual(c.classify(row(reconfirmed_after_seconds=c.RECONFIRM_BOUND + 0.01))[1],
                         'reconfirmation_later_than_startup_bound')
        self.assertEqual(c.classify(row(ended_in_window=True))[1], 'live_process_ended_across_restart')
        # Recovery-stale may be too brief to observe after an immediate
        # startup reconciliation; it is not a pass condition.
        self.assertEqual(c.classify(row(saw_recovery_stale=False)), ('pass', None))
        self.assertEqual(c.overall([row() | {'outcome': 'pass'}, row() | {'outcome': 'pass'}]), 'pass')
        self.assertEqual(c.overall([{'outcome': 'pass'}, {'outcome': 'fail'}]), 'fail')
        self.assertEqual(c.overall([{'outcome': 'pass'}, {'outcome': 'precondition-failure'}]),
                         'precondition-failure')

    def test_find_requires_the_fixture_identity(self):
        record = dict(identity=dict(key=dict(providerSessionID='counter-1'),
                                    process=dict(pid=42, startTimeMicros=100)),
                      evidence=dict(liveness=dict(assessment={'live': {}})))
        state = {'sessions': {'codex#counter-1': record}}
        self.assertEqual(c.find(state, 'counter-1', 42, 100)[2], True)
        self.assertEqual(c.find(state, 'counter-1', 42, 101)[2], False)
        self.assertEqual(c.find(state, 'other', 42, 100), (None, None, False))
        self.assertEqual(c.phase_of(record), ('live', None))
        stale = dict(evidence=dict(liveness=dict(assessment={'staleSuspected': {'reason': 'recovery', 'since': 'x'}})))
        self.assertEqual(c.phase_of(stale), ('staleSuspected', 'recovery'))

    def test_empty_preference_residue_is_removed_and_nothing_else(self):
        for module in (c, h):
            with tempfile.TemporaryDirectory() as temp:
                directory = Path(temp)
                empty = directory / 'aism.counter.empty.plist'
                with open(empty, 'wb') as stream:
                    plistlib.dump({}, stream)
                kept = directory / 'aism.counter.kept.plist'
                with open(kept, 'wb') as stream:
                    plistlib.dump({'key': True}, stream)
                (directory / 'aism.counter.garbage.plist').write_bytes(b'not a plist')
                link = directory / 'aism.counter.link.plist'
                os.symlink(empty, link)
                self.assertFalse(module.remove_empty_preferences('aism.counter.link', directory))
                self.assertFalse(module.remove_empty_preferences('aism.counter.garbage', directory))
                self.assertFalse(module.remove_empty_preferences('aism.counter.kept', directory))
                self.assertFalse(module.remove_empty_preferences('aism.counter.missing', directory))
                self.assertTrue(module.remove_empty_preferences('aism.counter.empty', directory))
                self.assertFalse(empty.exists())
                self.assertTrue(kept.exists())

    def test_report_rows_carry_no_paths_or_identifiers(self):
        verdict = c.classify(row())
        self.assertNotIn('/', json.dumps([verdict, row()]))

    def test_failure_records_carry_codes_not_operating_system_messages(self):
        self.assertEqual(c.error_code(RuntimeError('observer_exited')), 'observer_exited')
        leaked = c.error_code(OSError(2, 'No such file', '/Users/someone/private/aism'))
        self.assertEqual(leaked, 'FileNotFoundError')
        self.assertNotIn('/', leaked)

    def test_output_parent_must_be_private_and_the_window_must_exceed_the_bound(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            os.chmod(directory, 0o755)
            with self.assertRaisesRegex(RuntimeError, 'not_private'):
                c.private_directory(directory)
            os.chmod(directory, 0o700)
            c.private_directory(directory)
        self.assertGreater(c.WINDOW, c.RECONFIRM_BOUND)

if __name__ == '__main__':
    unittest.main()
