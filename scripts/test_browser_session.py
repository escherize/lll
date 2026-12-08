import io
import os
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from browser_session import diagnostic, new_session, open_session, require_browser, require_result


class BrowserSessionTests(unittest.TestCase):
    def test_success_requires_the_actual_returned_value(self):
        require_result(subprocess.CompletedProcess([], 0, '### Result\n"verified"\n', ''),
                       'verified', 'http://localhost/')
        for output in ('### Ran Playwright code\nreturn "verified";',
                       '### Ran Playwright code\n### Result\n"verified"',
                       '### Result\n"not verified"',
                       '### Result\nundefined'):
            with self.subTest(output=output), self.assertRaises(AssertionError):
                require_result(subprocess.CompletedProcess([], 0, output, ''),
                               'verified', 'http://localhost/')

    def test_action_failure_exposes_the_redacted_tool_error(self):
        url = 'http://localhost/?board_token=handoff-secret'
        for code in (0, 1):
            with self.subTest(code=code), self.assertRaises(AssertionError) as caught:
                require_result(subprocess.CompletedProcess([], code,
                    '### Error\nTimeout waiting for card at ' + url, ''), 'verified', url)
            self.assertIn('Timeout waiting for card', str(caught.exception))
            self.assertNotIn('handoff-secret', str(caught.exception))

    def test_session_names_fit_the_macos_socket_budget_and_are_distinct(self):
        names = {new_session() for _ in range(100)}
        self.assertEqual(len(names), 100)
        prefix = '/var/folders/dw/_2dd8rzs1_1dvtbbt2tdsxy80000gn/T/pw-2a0249a4/cli/99f6e7029aa6be60-'
        for name in names:
            self.assertRegex(name, r'^[0-9a-f]{14}$')
            self.assertLess(len((prefix + name + '.sock').encode()), 104)

    def test_preserves_failure_and_redacts_credentials(self):
        url = 'http://localhost:8100/?board_token=board-secret'
        text = 'EADDRINUSE /tmp/session.sock ' + url + ' board-secret member-secret'
        result = subprocess.CompletedProcess([], 1, '', text)
        with patch.dict(os.environ, {'LLL_TOKEN': 'member-secret'}), patch('browser_session.subprocess.run', return_value=result):
            with self.assertRaises(AssertionError) as caught:
                open_session('owned-session', url)
        message = str(caught.exception)
        self.assertIn('EADDRINUSE /tmp/session.sock', message)
        self.assertIn('exit 1', message)
        self.assertNotIn('board-secret', message)
        self.assertNotIn('member-secret', message)

    def test_tool_error_is_failure_even_with_exit_zero(self):
        result = subprocess.CompletedProcess([], 0, '### Error\nBrowser failed', '')
        with patch('browser_session.subprocess.run', return_value=result):
            with self.assertRaisesRegex(AssertionError, 'Browser failed'):
                open_session('owned-session', 'http://localhost/')

    def test_timeout_keeps_partial_diagnostic_without_command_arguments(self):
        error = subprocess.TimeoutExpired(['open', 'secret-command-arg'], 2,
                                          output=b'partial startup', stderr=b' connection stalled')
        with patch('browser_session.subprocess.run', side_effect=error):
            with self.assertRaises(AssertionError) as caught:
                open_session('owned-session', 'http://localhost/', timeout=2)
        self.assertIn('partial startup connection stalled', str(caught.exception))
        self.assertNotIn('secret-command-arg', str(caught.exception))

    def test_success_and_bounded_diagnostic(self):
        with patch('browser_session.subprocess.run', return_value=subprocess.CompletedProcess([], 0, 'Opened', '')):
            open_session('owned-session', 'http://localhost/')
        result = diagnostic('start' + 'x' * 20000 + 'end', 'http://localhost/', [])
        self.assertTrue(result.startswith('start') and result.endswith('end'))
        self.assertLess(len(result), 12100)


class RequireBrowserTests(unittest.TestCase):
    """LLL-945: a missing playwright-cli fails unless the skip is deliberate."""

    lib = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lib.sh')

    def without_tool(self, **extra):
        env = {k: v for k, v in os.environ.items() if k != 'LLL_SKIP_BROWSER'}
        # A PATH with bash and the coreutils but no playwright-cli.
        env['PATH'] = '/usr/bin:/bin'
        env.update(extra)
        return env

    def test_python_missing_tool_fails(self):
        with patch.dict(os.environ, self.without_tool(), clear=True), self.assertRaises(AssertionError) as caught:
            require_browser('probe section')
        self.assertIn('probe section: playwright-cli not found', str(caught.exception))
        self.assertIn('LLL_SKIP_BROWSER=1', str(caught.exception))

    def test_python_deliberate_skip_says_skipped(self):
        with patch.dict(os.environ, self.without_tool(LLL_SKIP_BROWSER='1'), clear=True), \
                patch('sys.stderr', new_callable=io.StringIO) as err:
            self.assertFalse(require_browser('probe section'))
        self.assertIn('SKIPPED: probe section', err.getvalue())

    def test_python_present_tool_runs(self):
        with patch('shutil.which', return_value='/bin/playwright-cli'):
            self.assertTrue(require_browser('probe section'))

    def shell(self, env):
        with tempfile.TemporaryDirectory() as data:
            env = dict(env, DATA_DIR=data)
            return subprocess.run(['/bin/bash', '-c',
                                   'set -euo pipefail; source "$1"; if have_browser "probe section"; then echo RAN; else echo NOT-RAN; fi',
                                   'probe', self.lib], env=env, capture_output=True, text=True, timeout=30)

    def test_shell_missing_tool_fails(self):
        result = self.shell(self.without_tool())
        self.assertEqual(result.returncode, 1, result)
        self.assertIn('probe section: playwright-cli not found', result.stderr)
        self.assertNotIn('RAN', result.stdout)

    def test_shell_deliberate_skip_says_skipped(self):
        result = self.shell(self.without_tool(LLL_SKIP_BROWSER='1'))
        self.assertEqual((result.returncode, result.stdout.strip()), (0, 'NOT-RAN'), result)
        self.assertIn('SKIPPED: probe section', result.stderr)
