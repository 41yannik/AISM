import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
from types import SimpleNamespace
from datetime import datetime, timezone

SPEC = importlib.util.spec_from_file_location('harness', Path(__file__).resolve().parents[2] / 'scripts/provider-acceptance-harness.py')
h = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(h)

def record(phase='live', since=None):
    assessment = {phase: {}}
    if phase == 'staleSuspected':
        assessment[phase] = dict(reason='processMissing', since=since)
    return dict(identity=dict(key=dict(provider='codex', providerSessionID='secret-id'),
                              process=dict(pid=42, startTimeMicros=100), processEvidence=dict(source='hook', confidence='exact')),
                evidence=dict(metadata=dict(cwd='/synthetic', fullWindowTitle='SECRET', prompt='SECRET'),
                              liveness=dict(assessment=assessment),
                              providerStatus=dict(activity={'working': {}}, confidence='exact')))

class HarnessTests(unittest.TestCase):
    def test_manifest(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for name in ('aism', 'aism-relay'):
                (root/name).write_bytes(b'fixture')
                (root/name).chmod(0o700)
            manifest = dict(schema_version=1, source_revision='abcdef0', package_fingerprint='0'*64,
                            bundle_acceptance=False, executables={n: dict(sha256=h.digest(root/n)) for n in ('aism','aism-relay')})
            path = root/'manifest.json'
            path.write_text(json.dumps(manifest))
            self.assertFalse(h.manifest_identity(root/'aism', path)['bundle_acceptance'])
            (root/'aism-relay').write_bytes(b'changed')
            with self.assertRaisesRegex(h.Rejected, 'mismatch'):
                h.manifest_identity(root/'aism', path)

    def test_unrelated_ambiguous_and_baseline(self):
        item = record()
        self.assertIsNone(h.select_session({'sessions': {'a': item}}, 'qwen-code', Path('/synthetic'), 42, 100, set()))
        self.assertIsNone(h.select_session({'sessions': {'a': item}}, 'codex', Path('/other'), 42, 100, set()))
        self.assertIsNone(h.select_session({'sessions': {'a': item}}, 'codex', Path('/synthetic'), 42, 101, set()))
        with self.assertRaisesRegex(h.Rejected, 'ambiguous'):
            h.select_session({'sessions': {'a': item, 'b': item}}, 'codex', Path('/synthetic'), 42, 100, set())
        with self.assertRaisesRegex(h.Rejected, 'predates'):
            h.select_session({'sessions': {'a': item}}, 'codex', Path('/synthetic'), 42, 100, {'a'})

    def test_local_store_heuristic_binding_requires_independent_exact_identity(self):
        item = record()
        item['identity']['processEvidence'] = dict(source='localStore', confidence='heuristic',
                                                  observedAt='2026-09-15T00:00:00Z', ingestSequence=1)
        state = {'sessions': {'new-session': item}}
        selected = h.select_session(state, 'codex', Path('/synthetic'), 42, 100, set())
        self.assertEqual(selected[0], 'new-session')
        observation = h.Closure().observe(0, True, item, True)
        self.assertEqual(observation['process_binding_source'], 'localStore')
        self.assertEqual(observation['process_binding_confidence'], 'heuristic')
        for pid, generation, workspace in [(43, 100, '/synthetic'), (42, 101, '/synthetic'), (42, 100, '/other')]:
            self.assertIsNone(h.select_session(state, 'codex', Path(workspace), pid, generation, set()))
        for proof in ({}, dict(source='ax', confidence='heuristic'),
                      dict(source='hook', confidence='heuristic')):
            item['identity']['processEvidence'] = proof
            with self.assertRaisesRegex(h.Rejected, 'unsupported_evidence'):
                h.select_session(state, 'codex', Path('/synthetic'), 42, 100, set())

    def test_no_session_or_no_end_cannot_pass(self):
        closure = h.Closure()
        closure.observe(0, True, None, False)
        closure.observe(600, False, None, False)
        self.assertFalse(closure.passed(700))
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        with self.assertRaisesRegex(h.Rejected, 'stale_bound'):
            closure.observe(1, False, record(), True)
            closure.observe(200, False, record(), True)
        self.assertFalse(closure.passed(700))

    def test_clocks_bounds_and_revival(self):
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        closure.observe(1, False, record(), True)
        since = datetime.fromtimestamp(1000, timezone.utc).isoformat()
        with patch.object(h.time, 'time', return_value=1000):
            closure.observe(90, False, record('staleSuspected', since), True)
        with self.assertRaisesRegex(h.Rejected, 'process_since_reset'):
            closure.observe(100, False, record('staleSuspected', 'other'), True)
        closure.observe(180, False, record('staleSuspected', since), False)
        closure.observe(400, False, record('ended'), False)
        self.assertTrue(closure.passed(476))
        with self.assertRaisesRegex(h.Rejected, 'roster_revival'):
            closure.observe(477, False, record(), False)
        with self.assertRaisesRegex(h.Rejected, 'regressed'):
            closure.observe(1, False, record(), False)

    def test_never_ended_and_premature_hide_fail(self):
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        closure.observe(1, False, record(), True)
        since = datetime.fromtimestamp(1000, timezone.utc).isoformat()
        with patch.object(h.time, 'time', return_value=1000):
            closure.observe(90, False, record('staleSuspected', since), True)
        with self.assertRaisesRegex(h.Rejected, 'hidden_without'):
            closure.observe(100, False, record('staleSuspected', since), False)
        closure.observe(180, False, record('staleSuspected', since), False)
        with self.assertRaisesRegex(h.Rejected, 'ended_bound'):
            closure.observe(446, False, record('staleSuspected', since), False)
        self.assertFalse(closure.passed(700))

    def test_privacy_allowlist(self):
        result = h.Closure().observe(0, True, record(), True)
        output = json.dumps(result)
        for secret in ('SECRET', 'secret-id', '/synthetic', '100', '42'):
            self.assertNotIn(secret, output)
        self.assertEqual(result['session'], 'session-1')

    def test_cleanup_requires_owned_generation(self):
        process = Mock(pid=42)
        process.poll.return_value = None
        with self.assertRaisesRegex(h.Rejected, 'unverified'):
            h.cleanup_owned(process, 100, lambda pid: 101)
        process.terminate.assert_not_called()
        process.kill.assert_not_called()
        h.cleanup_owned(process, 100, lambda pid: 100)
        process.terminate.assert_called_once()

    def test_bounded_probe_timeout_failure_and_output_cleanup(self):
        created = []
        real_popen = subprocess.Popen
        def launch(*args, **kwargs):
            child = real_popen(*args, **kwargs)
            created.append(child)
            return child
        with patch.object(h.subprocess, 'Popen', side_effect=launch):
            start = time.monotonic()
            with self.assertRaisesRegex(h.Rejected, '^probe_timeout$'):
                h.command([sys.executable, '-c', 'import time; time.sleep(10)'], timeout=.1)
            self.assertLess(time.monotonic() - start, 2)
            self.assertIsNotNone(created[-1].poll(), 'owned timed-out probe was reaped')
            with self.assertRaisesRegex(h.Rejected, '^probe_failed$'):
                h.command([sys.executable, '-c', 'import sys; sys.exit(3)'], timeout=2)
            with patch.object(h, 'MAX_BYTES', 1024):
                with self.assertRaisesRegex(h.Rejected, '^probe_output_too_large$'):
                    h.command([sys.executable, '-c',
                               'import os,time; os.write(1,b"x"*65536); time.sleep(10)'], timeout=2)
            self.assertIsNotNone(created[-1].poll(), 'oversized owned probe was reaped')
            self.assertTrue(created[-1].stdout.closed)
        self.assertEqual(h.command([sys.executable, '-c', 'print("bounded")'], timeout=2), b'bounded\n')

    def test_polling_loss_bracket_accepts_five_and_ten_second_lag(self):
        since = datetime.fromtimestamp(1000, timezone.utc).isoformat()
        for lag in (5, 10):
            closure = h.Closure()
            closure.observe(0, True, record(), True)
            closure.observe(lag, False, record(), True)
            with patch.object(h.time, 'time', return_value=1010):
                closure.observe(70, False, record('staleSuspected', since), True)
            self.assertEqual(closure.since_t, 60)
            self.assertEqual((closure.last_alive, closure.loss), (0, lag))
            closure.observe(150, False, record('staleSuspected', since), False)
            closure.observe(370, False, record('ended'), False)
            self.assertTrue(closure.passed(500))
            self.assertFalse(closure.passed(450), 'full observation horizon includes probe allowance')
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        closure.observe(10, False, record(), True)
        with patch.object(h.time, 'time', return_value=1000):
            with self.assertRaisesRegex(h.Rejected, 'too_early'):
                closure.observe(55, False, record('staleSuspected', since), True)

    def test_lost_probe_time_widens_only_the_next_observation_and_never_the_pass_horizon(self):
        since = datetime.fromtimestamp(1000, timezone.utc).isoformat()
        # Two full probe timeouts (the retry budget) lost before closure.
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        closure.observe(10, False, record(), True)
        closure.note_lost(20)
        closure.note_lost(20)
        self.assertEqual(closure.allowance, closure.poll_allowance + 40)
        with patch.object(h.time, 'time', return_value=1010):
            closure.observe(70, False, record('staleSuspected', since), True)
        # Consumed by that observation; the bracket is tight again.
        self.assertEqual(closure.allowance, closure.poll_allowance)
        self.assertEqual(closure.lost, 40)
        # A product still visible past the tight hide bound fails despite the
        # earlier blip: the blip cannot launder a late transition minutes later.
        with self.assertRaisesRegex(h.Rejected, 'hidden_bound'):
            closure.observe(60 + 90 + 30 + 25 + 1, False, record('staleSuspected', since), True)
        # The post-closure horizon is unchanged: the run that would have
        # passed at t=500 without any timeout still passes at t=500.
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        closure.observe(10, False, record(), True)
        closure.note_lost(40)
        with patch.object(h.time, 'time', return_value=1010):
            closure.observe(70, False, record('staleSuspected', since), True)
        closure.observe(150, False, record('staleSuspected', since), False)
        closure.observe(370, False, record('ended'), False)
        self.assertTrue(closure.passed(500))
        self.assertFalse(closure.passed(450))

    def test_initial_hidden_is_allowed_but_never_visible_or_never_alive_cannot_pass(self):
        closure = h.Closure()
        closure.observe(0, True, record(), False)
        self.assertIsNone(closure.hidden)
        closure.observe(1, True, record(), True)
        closure.observe(10, False, record(), True)
        since = datetime.fromtimestamp(1000, timezone.utc).isoformat()
        with patch.object(h.time, 'time', return_value=1000):
            closure.observe(90, False, record('staleSuspected', since), True)
        closure.observe(180, False, record('staleSuspected', since), False)
        closure.observe(400, False, record('ended'), False)
        self.assertTrue(closure.passed(500))
        never_visible = h.Closure()
        never_visible.observe(0, True, record(), False)
        never_visible.observe(10, False, record(), False)
        with patch.object(h.time, 'time', return_value=1000):
            never_visible.observe(90, False, record('staleSuspected', since), False)
        never_visible.observe(400, False, record('ended'), False)
        self.assertFalse(never_visible.passed(500))
        never_alive = h.Closure()
        never_alive.observe(10, False, record(), True)
        with patch.object(h.time, 'time', return_value=1000):
            with self.assertRaisesRegex(h.Rejected, 'live_generation_not_observed'):
                never_alive.observe(90, False, record('staleSuspected', since), True)

    def test_rejection_classification_keeps_regressions_distinct_from_prerequisites(self):
        closure = h.Closure()
        closure.observe(0, True, record(), True)
        closure.observe(10, False, record(), True)
        for code in ('process_since_reset', 'roster_revival', 'visibility_revival', 'ended_bound_exceeded'):
            self.assertEqual(h.rejected_outcome(code, True, closure), 'fail')
            self.assertEqual(h.rejected_outcome(code, False, closure), 'test-precondition-failure')
        self.assertEqual(h.rejected_outcome('closure_timeout', True, closure), 'fail')
        self.assertEqual(h.rejected_outcome('closure_timeout', False, closure), 'test-precondition-failure')
        self.assertEqual(h.rejected_outcome('probe_timeout', True, closure), 'test-precondition-failure')
        self.assertEqual(h.rejected_outcome('client_failed_or_not_exited', True, closure), 'unavailable')
        row = dict(outcome='fail', error='process_since_reset')
        h.cleanup_failure(row, 'cleanup_failed')
        self.assertEqual((row['outcome'], row['error']), ('fail', 'process_since_reset'))
        self.assertEqual(row['cleanup_errors'], ['cleanup_failed'])


    def test_native_argv(self):
        codex = h.native_argv('codex', Path('/fixture'), Path('/synthetic'))
        self.assertIn('read-only', codex)
        self.assertEqual(codex[-1], h.PROMPT)
        self.assertEqual(h.native_argv('qwen-code', Path('/fixture'), Path('/synthetic'))[1], '--prompt')

    def test_grok_requires_explicit_verified_one_shot_mode(self):
        self.assertEqual(h.native_argv('grok', Path('/fixture'), Path('/synthetic'), 'one-shot'),
                         ['/fixture', '--single', h.PROMPT])
        for mode in ('headless', 'interactive', 'agentheadless', 'stdio'):
            with self.assertRaisesRegex(h.Rejected, 'mode_unverified'):
                h.native_argv('grok', Path('/fixture'), Path('/synthetic'), mode)
        for provider in ('codex', 'qwen-code'):
            with self.assertRaisesRegex(h.Rejected, 'mode_unverified'):
                h.native_argv(provider, Path('/fixture'), Path('/synthetic'), 'one-shot')
        self.assertEqual(h.native_pass_label('one-shot'), 'pass-native-one-shot')
        self.assertEqual(h.native_pass_label('headless'), 'pass-native-headless')

    def test_native_launch_refuses_observed_only_providers(self):
        for provider in ('claude-code', 'kimi-code', 'opencode'):
            for mode in ('headless', 'one-shot', 'interactive'):
                with self.assertRaisesRegex(h.Rejected, 'mode_unverified|unsupported_native'):
                    h.native_argv(provider, Path('/fixture'), Path('/synthetic'), mode)
            self.assertFalse(h.verified_mode(provider, 'interactive'))
            self.assertFalse(h.verified_mode(provider, 'headless'))

    def test_parser_accepts_observed_only_providers_and_refuses_cline(self):
        parser = h.build_parser()
        args = parser.parse_args([
            '--candidate', '/c', '--source-manifest', '/m', '--workspace', '/w',
            '--output', '/o/report.json', '--client-executable', '/e',
            '--provider-home', '/h', '--provider', 'claude-code',
            '--client-version', '1', '--mode', 'interactive', '--channel', 'local',
            '--observe-pid', '42', '--observe-start-time-micros', '100',
        ])
        self.assertEqual(args.provider, 'claude-code')
        self.assertEqual(args.observe_pid, [42])
        with self.assertRaises(SystemExit):
            parser.parse_args([
                '--candidate', '/c', '--source-manifest', '/m', '--workspace', '/w',
                '--output', '/o/report.json', '--client-executable', '/e',
                '--provider-home', '/h', '--provider', 'cline',
                '--client-version', '1', '--mode', 'interactive', '--channel', 'local',
            ])

    def test_parser_accepts_new_observed_only_providers(self):
        parser = h.build_parser()
        for provider in ('muse-code', 'cursor', 'antigravity', 'gemini-cli'):
            args = parser.parse_args([
                '--candidate', '/c', '--source-manifest', '/m', '--workspace', '/w',
                '--output', '/o/report.json', '--client-executable', '/e',
                '--provider-home', '/h', '--provider', provider,
                '--client-version', '1', '--mode', 'interactive', '--channel', 'local',
                '--observe-pid', '42', '--observe-start-time-micros', '100',
            ])
            self.assertEqual(args.provider, provider)
            self.assertFalse(h.verified_mode(provider, 'headless'))
            self.assertFalse(h.verified_mode(provider, 'interactive'))
            self.assertTrue(h.allows_execution(provider, 'interactive', observe_pid=True))
            self.assertFalse(h.allows_execution(provider, 'interactive', observe_pid=False))

    def test_config_snapshot_covers_new_providers(self):
        for relative in ('.cursor/hooks.json', '.config/muse/settings.json',
                         '.gemini/config/hooks.json',
                         '.config/opencode/plugins/aism-session-monitor.js',
                         '.config/mimocode/plugins/aism-session-monitor.js'):
            self.assertIn(relative, h.CONFIGS)
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            (home / '.config/muse').mkdir(parents=True)
            (home / '.cursor').mkdir(parents=True)
            (home / '.gemini/config').mkdir(parents=True)
            settings = home / '.config/muse/settings.json'
            hooks = home / '.cursor/hooks.json'
            gemini_hooks = home / '.gemini/config/hooks.json'
            settings.write_text('{"hooks":{}}')
            hooks.write_text('{}')
            gemini_hooks.write_text('{}')
            before = h.snapshot(home)
            settings.write_text('{"hooks":{"SessionStart":[]}}')
            self.assertNotEqual(before, h.snapshot(home))
            settings.write_text('{"hooks":{}}')
            hooks.write_text('{"hooks":{"beforeSubmitPrompt":[]}}')
            self.assertNotEqual(before, h.snapshot(home))
            hooks.write_text('{}')
            gemini_hooks.write_text('{"aism-session-monitor":{"SessionStart":[]}}')
            self.assertNotEqual(before, h.snapshot(home),
                                'a written Antigravity hooks file must change the snapshot')

    def test_verified_mode_is_not_required_when_observe_pid_is_set(self):
        self.assertFalse(h.verified_mode('claude-code', 'interactive'))
        self.assertTrue(h.allows_execution('claude-code', 'interactive', observe_pid=True))
        self.assertFalse(h.allows_execution('claude-code', 'interactive', observe_pid=False))
        self.assertTrue(h.allows_execution('codex', 'headless', observe_pid=False))
        self.assertTrue(h.allows_execution('codex', 'headless', observe_pid=True))
        self.assertFalse(h.allows_execution('grok', 'interactive', observe_pid=False))
        self.assertTrue(h.allows_execution('grok', 'interactive', observe_pid=True))

    def test_missing_fixture_requires_exit_elapsed_and_polls_and_never_bound(self):
        self.assertFalse(h.missing_fixture(89, 2, 0, None))
        self.assertFalse(h.missing_fixture(90, 1, 0, None))
        self.assertFalse(h.missing_fixture(90, 2, None, None))
        for code in (0, 3):
            self.assertTrue(h.missing_fixture(90, 2, code, None))
            self.assertFalse(h.missing_fixture(600, 20, code, 'bound'))
        self.assertEqual(h.rejected_outcome('client_exited_without_session_evidence', False, None), 'unavailable')

    def test_unbound_session_is_named_distinctly_from_no_session_evidence(self):
        unbound = dict(identity=dict(key=dict(provider='codex', providerSessionID='secret-id'), process=None),
                       evidence=dict(metadata=dict(cwd='/synthetic')))
        state = {'sessions': {'codex#new': unbound}}
        self.assertTrue(h.unbound_session_present(state, 'codex', Path('/synthetic'), set()))
        self.assertFalse(h.unbound_session_present(state, 'codex', Path('/synthetic'), {'codex#new'}),
                         'a session that predates the observer is not this fixture')
        self.assertFalse(h.unbound_session_present(state, 'qwen-code', Path('/synthetic'), set()))
        self.assertFalse(h.unbound_session_present(state, 'codex', Path('/elsewhere'), set()))
        self.assertFalse(h.unbound_session_present({'sessions': {'codex#new': record()}}, 'codex', Path('/synthetic'), set()),
                         'a bound record is a selection question, not an unbound one')
        for code in ('client_exited_with_unbound_session_only', 'client_exited_without_session_evidence'):
            self.assertEqual(h.rejected_outcome(code, False, None), 'unavailable')
            self.assertNotIn(code, h.LIFECYCLE_FAILURES)

    def test_workspace_matches_by_real_path_not_by_string(self):
        with tempfile.TemporaryDirectory() as temp:
            real = Path(temp).resolve() / 'workspace'
            real.mkdir()
            link = Path(temp).resolve() / 'link'
            link.symlink_to(real)
            self.assertTrue(h.same_workspace(str(real), link))
            self.assertTrue(h.same_workspace(str(link) + '/', str(real) + '//'))
            self.assertFalse(h.same_workspace(str(real) + '-other', real))
            self.assertFalse(h.same_workspace(None, real))
            self.assertFalse(h.same_workspace('', real))
            bound = record()
            bound['evidence']['metadata']['cwd'] = str(real)
            state = {'sessions': {'codex#new': bound}}
            self.assertEqual(h.select_session(state, 'codex', link, 42, 100, set())[0], 'codex#new')

    def test_exited_unbound_repeat_stops_with_structural_exit_code(self):
        with tempfile.TemporaryDirectory() as temp:
            args = SimpleNamespace(provider_home=Path(temp), candidate=Path('/candidate'),
                                   provider='grok', mode='one-shot', client_executable=Path('/client'),
                                   workspace=Path('/synthetic'), timeout=600)
            server, client = Mock(pid=50), Mock(pid=51)
            server.poll.return_value = None
            client.poll.return_value = 3
            def launch(argv, **kwargs):
                if argv[0] == '/candidate':
                    Path(argv[argv.index('--socket') + 1]).touch()
                    return server
                self.assertEqual(argv, ['/client', '--single', h.PROMPT])
                return client
            clock = [0]
            def sleep(seconds):
                clock[0] += seconds
            with patch.object(h.subprocess, 'Popen', side_effect=launch), \
                 patch.object(h, 'command', return_value=b'{}'), \
                 patch.object(h, 'process_generation', return_value=100), \
                 patch.object(h.time, 'monotonic', side_effect=lambda: clock[0]), \
                 patch.object(h.time, 'sleep', side_effect=sleep), \
                 patch.object(h, 'select_session', return_value=None), \
                 patch.object(h, 'unbound_session_present', return_value=False), \
                 patch.object(h, 'cleanup_owned'):
                result = h.run_repeat(args, None, None, 1)
            self.assertEqual((result['mode'], result['outcome'], result['error'], result['client_exit_code']),
                             ('one-shot', 'unavailable', 'client_exited_without_session_evidence', 3))
            self.assertNotIn('unbound_session_observed', result)
            clock[0] = 0
            with patch.object(h.subprocess, 'Popen', side_effect=launch), \
                 patch.object(h, 'command', return_value=b'{}'), \
                 patch.object(h, 'process_generation', return_value=100), \
                 patch.object(h.time, 'monotonic', side_effect=lambda: clock[0]), \
                 patch.object(h.time, 'sleep', side_effect=sleep), \
                 patch.object(h, 'select_session', return_value=None), \
                 patch.object(h, 'unbound_session_present', return_value=True), \
                 patch.object(h, 'cleanup_owned'):
                result = h.run_repeat(args, None, None, 1)
            self.assertEqual((result['outcome'], result['error'], result['unbound_session_observed']),
                             ('unavailable', 'client_exited_with_unbound_session_only', True))
            self.assertEqual(clock[0], 90)
            self.assertTrue(result['configuration_preserved'])

    def test_config_hash_only_and_atomic_report(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root/'.codex').mkdir()
            (root/'.codex/config.toml').write_text('SECRET')
            snap = h.snapshot(root)
            self.assertNotIn('SECRET', json.dumps(snap))
            self.assertNotIn(temp, json.dumps(snap))
            h.atomic_report(root/'report.json', {'configuration': snap})
            self.assertEqual((root/'report.json').stat().st_mode & 0o777, 0o600)
            (root/'.codex/hooks.json').symlink_to(root/'.codex/config.toml')
            with self.assertRaisesRegex(h.Rejected, 'symlink'):
                h.snapshot(root)

    def test_run_timeout_and_failing_native_launch_cleanup(self):
        with tempfile.TemporaryDirectory() as temp:
            args = SimpleNamespace(provider_home=Path(temp), candidate=Path('/candidate'),
                                   provider='codex', client_executable=Path('/client'),
                                   workspace=Path('/synthetic'), timeout=0)
            server, client = Mock(pid=50), Mock(pid=51)
            server.poll.return_value = client.poll.return_value = None
            def launch(argv, **kwargs):
                if argv[0] == '/candidate':
                    Path(argv[argv.index('--socket') + 1]).touch()
                    return server
                return client
            with patch.object(h.subprocess, 'Popen', side_effect=launch), patch.object(h, 'command', return_value=b'{}'), patch.object(h, 'process_generation', return_value=100), patch.object(h, 'cleanup_owned') as cleanup:
                result = h.run_repeat(args, None, None, 1)
                self.assertEqual(result['error'], 'closure_timeout')
                self.assertEqual([call.args[0] for call in cleanup.call_args_list], [client, server])
            def failed_launch(argv, **kwargs):
                if argv[0] == '/client':
                    raise OSError('PRIVATE PATH AND DIAGNOSTIC')
                return launch(argv, **kwargs)
            with patch.object(h.subprocess, 'Popen', side_effect=failed_launch), patch.object(h, 'command', return_value=b'{}'), patch.object(h, 'process_generation', return_value=100), patch.object(h, 'cleanup_owned') as cleanup:
                result = h.run_repeat(args, None, None, 1)
                self.assertEqual(result['error'], 'invalid_or_unavailable_input')
                self.assertNotIn('PRIVATE', json.dumps(result))
                cleanup.assert_called_once_with(server, 100)

    def test_bound_repeat_records_lifecycle_failure_without_leaking_diagnostics(self):
        with tempfile.TemporaryDirectory() as temp:
            args = SimpleNamespace(provider_home=Path(temp), candidate=Path('/candidate'),
                                   provider='codex', client_executable=Path('/client'),
                                   workspace=Path('/synthetic'), timeout=600)
            server, client = Mock(pid=50), Mock(pid=51)
            server.poll.return_value = None
            client.poll.return_value = 0
            def launch(argv, **kwargs):
                if argv[0] == '/candidate':
                    Path(argv[argv.index('--socket') + 1]).touch()
                    return server
                return client
            closure = SimpleNamespace(last_alive=0, loss=10, hidden=None, ended=None,
                                      ever_visible=True, observe_process=Mock(),
                                      observe=Mock(side_effect=h.Rejected('process_since_reset')))
            with patch.object(h.subprocess, 'Popen', side_effect=launch), \
                 patch.object(h, 'command', return_value=b'{}') as command, \
                 patch.object(h, 'process_generation', return_value=100), \
                 patch.object(h, 'select_session', return_value=('bound', record())), \
                 patch.object(h, 'Closure', return_value=closure), \
                 patch.object(h, 'cleanup_owned'):
                result = h.run_repeat(args, None, None, 1)
            self.assertEqual(result['outcome'], 'fail')
            self.assertEqual(result['error'], 'process_since_reset')
            self.assertNotIn('client_exit_code', result, 'bound closure failure must not become missing fixture')
            self.assertEqual(result['clocks']['first_dead'], 10)
            tracking = [call for call in command.call_args_list if 'tracking' in call.args[0]]
            self.assertEqual(tracking[0].kwargs['timeout'], 20)
            self.assertEqual(result['bounds_seconds']['polling_interval'], 5)

    def _probe_run(self, timeouts, observe=None, passes=False):
        """run_repeat driven by a projection probe that times out `timeouts` times."""
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        args = SimpleNamespace(provider_home=Path(temp.name), candidate=Path('/candidate'),
                               provider='codex', mode='headless', client_executable=Path('/client'),
                               workspace=Path('/synthetic'), timeout=600)
        server, client = Mock(pid=50), Mock(pid=51)
        server.poll.return_value = None
        client.poll.return_value = 0 if passes else None
        def launch(argv, **kwargs):
            if argv[0] == '/candidate':
                Path(argv[argv.index('--socket') + 1]).touch()
                return server
            return client
        remaining = [timeouts]
        def probe(argv, **kwargs):
            if 'tracking' in argv and remaining[0]:
                remaining[0] -= 1
                raise h.Rejected('probe_timeout')
            return b'{}'
        closure = h.Closure()
        closure.observe_process = Mock()
        closure.observe = Mock(side_effect=observe or h.Rejected('roster_revival'))
        closure.passed = Mock(return_value=passes)
        clock = [0.0]
        def sleep(seconds):
            clock[0] += seconds
        def monotonic():
            # Any real work also advances the clock, so a stalled loop ends at
            # the run timeout instead of hanging the suite.
            clock[0] += 0.001
            return clock[0]
        with patch.object(h.subprocess, 'Popen', side_effect=launch), \
             patch.object(h, 'command', side_effect=probe) as command, \
             patch.object(h, 'process_generation', return_value=100), \
             patch.object(h.time, 'sleep', side_effect=sleep), \
             patch.object(h.time, 'monotonic', side_effect=monotonic), \
             patch.object(h, 'select_session', return_value=('bound', record())), \
             patch.object(h, 'Closure', return_value=closure), \
             patch.object(h, 'cleanup_owned'):
            result = h.run_repeat(args, None, None, 1)
        probes = [call for call in command.call_args_list if 'tracking' in call.args[0]]
        return result, len(probes), clock[0]

    def test_probe_timeout_inside_budget_costs_one_observation_not_the_run(self):
        result, probes, slept = self._probe_run(h.PROBE_RETRY_BUDGET)
        # The run reaches the product observation instead of ending on the tool.
        self.assertEqual(result['error'], 'roster_revival')
        self.assertEqual(result['outcome'], 'fail')
        self.assertEqual(result['probe_timeouts'], h.PROBE_RETRY_BUDGET)
        self.assertEqual(probes, h.PROBE_RETRY_BUDGET + 1)
        self.assertGreaterEqual(slept, h.POLL_INTERVAL * h.PROBE_RETRY_BUDGET)
        self.assertIn('lost_observation_seconds', result)

    def test_exhausted_probe_budget_is_a_precondition_failure_not_a_product_verdict(self):
        result, probes, _ = self._probe_run(h.PROBE_RETRY_BUDGET + 1)
        self.assertEqual(result['error'], 'probe_timeout_budget_exhausted')
        self.assertEqual(result['outcome'], 'test-precondition-failure')
        self.assertEqual(probes, h.PROBE_RETRY_BUDGET + 1)
        self.assertNotIn('probe_timeout_budget_exhausted', h.LIFECYCLE_FAILURES)
        self.assertEqual(h.rejected_outcome('probe_timeout_budget_exhausted', True, None),
                         'test-precondition-failure')

    def test_bounds_publish_the_startup_blind_window_and_cover_probe_retries(self):
        result, _, _ = self._probe_run(0)
        bounds = result['bounds_seconds']
        self.assertEqual(bounds['host_startup_blind_window'], h.STARTUP_RECONCILIATION_ALLOWANCE)
        self.assertLess(bounds['host_startup_blind_window'], h.LIFECYCLE_TICK,
                        'the startup reconciliation must beat the periodic schedule')
        self.assertEqual(bounds['probe_retry_budget'], h.PROBE_RETRY_BUDGET)
        self.assertEqual(bounds['polling_allowance'], h.POLL_INTERVAL + h.PROBE_TIMEOUT)
        # A retry widens the bracket by exactly the time it lost, and a run
        # that lost nothing keeps the original tight bounds.
        closure = h.Closure()
        self.assertEqual(closure.allowance, closure.poll_allowance)
        closure.note_lost(7.5)
        self.assertEqual(closure.allowance, closure.poll_allowance + 7.5)
        with self.assertRaises(h.Rejected):
            closure.note_lost(-1)

    def test_observations_carry_the_probe_latency_that_produced_them(self):
        observation = dict(relative_seconds=0.0, session='session-1', liveness='live')
        result, _, _ = self._probe_run(0, observe=Mock(return_value=observation), passes=True)
        self.assertEqual(result['outcome'], 'pass-native-headless')
        self.assertIn('probe_seconds', result['observations'][0])
        self.assertLessEqual(result['observations'][0]['probe_seconds'], h.PROBE_TIMEOUT)

    def test_policy_source_matches_bounds(self):
        root = Path(__file__).resolve().parents[2]
        source = (root/'Sources/DomainCore/Projector.swift').read_text()
        for declaration in ('processMissingToStale: TimeInterval = 60',
                            'processMissingHideAfter: TimeInterval = 90',
                            'staleToEndedByReconciliation: TimeInterval = 5 * 60'):
            self.assertIn(declaration, source)
        pumps = (root/'Sources/ServerHost/HostPumps.swift').read_text()
        self.assertIn('lifecycleInterval: TimeInterval = 30', pumps)
        # The startup bound is a product contract the harness must respect:
        # the periodic tick is armed at now + interval with this leeway, and
        # the host runs one reconciliation at startup before that schedule.
        self.assertIn('schedule(every: configuration.lifecycleInterval, leeway: .seconds(5))', pumps)
        self.assertIn('timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)', pumps)
        self.assertIn('hostPumps.startInitialLifecycleTick()', (root/'Sources/ServerHost/ServerHost.swift').read_text())
        self.assertEqual(h.HOST_STARTUP_BLIND_WINDOW, 5)

if __name__ == '__main__':
    unittest.main()
