"""LLL-909: tasks start from a clean env, and verify.py cleans up only its own.

No server is booted here; `mise run verify` itself is the end-to-end check.
"""

import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
AGENT_ENV = {
    'LLL_TOKEN': 'agent-token', 'LLL_AGENT': 'lll-909', 'LLL_CONFIG_HOME': '/agent/config',
    'LLL_URL': 'https://example.invalid', 'LLL_SOMETHING_NEW': 'x', 'XDG_CONFIG_HOME': '/xdg',
    'LLL_DEMO_DIR': '/demo',
}

BANNER = """\
created team SCRAT
scratch data   /tmp/T/lll-scratch-42
scratch config /tmp/T/lll-scratch-42/config
scratch admin  admin@local.invalid / SECRETPASS (shown once)
lll    1.10.0
api    http://127.0.0.1:5001
team   SCRAT
member scratch
board  http://127.0.0.1:5002
board  login http://127.0.0.1:5002/?board_token=TOK123 (sets a cookie; LLL_BOARD_TOKEN pins it)
"""


class TaskEnv(unittest.TestCase):
    def sourced_env(self, extra):
        env = dict(os.environ, **extra)
        out = subprocess.run(['sh', '-c', '. scripts/task_env.sh 2>/dev/null; env'], cwd=REPO, env=env,
                             capture_output=True, text=True, check=True).stdout
        return dict(line.split('=', 1) for line in out.splitlines() if '=' in line)

    def test_clears_every_lll_var_and_xdg(self):
        env = self.sourced_env(AGENT_ENV)
        leaked = sorted(k for k in env if k.startswith('LLL_') and k != 'LLL_DEMO_DIR')
        self.assertEqual(leaked, [])
        self.assertNotIn('XDG_CONFIG_HOME', env)
        self.assertEqual(env.get('LLL_DEMO_DIR'), '/demo')

    def test_keeps_an_explicit_browser_config(self):
        env = self.sourced_env({'PLAYWRIGHT_MCP_CONFIG': '/ci.json', 'PLAYWRIGHT_BROWSERS_PATH': '/cache'})
        self.assertEqual(env['PLAYWRIGHT_MCP_CONFIG'], '/ci.json')
        self.assertEqual(env['PLAYWRIGHT_BROWSERS_PATH'], '/cache')

    def test_names_a_browser_cache(self):
        base = {k: v for k, v in os.environ.items() if k != 'PLAYWRIGHT_BROWSERS_PATH'}
        out = subprocess.run(['sh', '-c', '. scripts/task_env.sh 2>/dev/null; echo "$PLAYWRIGHT_BROWSERS_PATH"'],
                             cwd=REPO, env=base, capture_output=True, text=True, check=True).stdout.strip()
        self.assertTrue(out.endswith('ms-playwright'), out)

    def test_every_task_that_boots_lll_sources_it(self):
        text = (REPO / 'mise.toml').read_text()
        tasks = re.split(r'^\[tasks\.', text, flags=re.MULTILINE)[1:]
        boots = re.compile(r'scripts/(e2e\w*|scratch|seed|verify|gen_api_schema|test_agent_dx_fleet)\.(sh|py)|lis test')
        for task in tasks:
            name = task.split(']', 1)[0]
            run = task.split('run = ', 1)[-1]
            if boots.search(run):
                self.assertIn('. scripts/task_env.sh', run, f'task {name} boots lll without task_env.sh')


class Verify(unittest.TestCase):
    def test_scrubbed_drops_inherited_identity(self):
        env = verify.scrubbed(dict(AGENT_ENV, PATH='/bin'))
        self.assertEqual(env, {'PATH': '/bin', 'LLL_DEMO_DIR': '/demo'})

    def test_parse_banner(self):
        self.assertIsNone(verify.parse_banner(BANNER.split('board  login')[0]))
        b = verify.parse_banner(BANNER)
        self.assertEqual(b['dir'], '/tmp/T/lll-scratch-42')
        self.assertEqual(b['config'], '/tmp/T/lll-scratch-42/config')
        self.assertEqual(b['api'], 'http://127.0.0.1:5001')
        self.assertEqual(b['web'], 'http://127.0.0.1:5002')
        self.assertEqual(b['board_token'], 'TOK123')
        self.assertEqual(b['team'], 'SCRAT')
        self.assertEqual(b['admin_password'], 'SECRETPASS')

    def test_script_env_points_lll_at_the_scratch_config_only(self):
        b = verify.parse_banner(BANNER)
        saved = dict(os.environ)
        try:
            os.environ.update(AGENT_ENV)
            env = verify.script_env(b, Path('/ev'))
        finally:
            os.environ.clear()
            os.environ.update(saved)
        lll = {k: v for k, v in env.items() if k.startswith('LLL_')}
        self.assertEqual(lll, {'LLL_CONFIG_HOME': '/tmp/T/lll-scratch-42/config', 'LLL_DEMO_DIR': '/demo'})
        self.assertEqual(env['SCRATCH_BOARD_TOKEN'], 'TOK123')
        self.assertEqual(env['VERIFY_EVIDENCE'], '/ev')
        # LLL-940: plain `lll` in the script is the build under test, not the
        # installed release.
        self.assertEqual(env['PATH'].split(os.pathsep)[0], str(verify.BINARY.parent))

    def test_evidence_dir(self):
        repo = Path(tempfile.mkdtemp())
        key = repo / 'target' / 'verify' / 'LLL-1'
        key.mkdir(parents=True)
        self.assertEqual(verify.evidence_dir(key / 'v.py', repo), key.resolve())
        other = repo / 'elsewhere' / 'check.sh'
        self.assertEqual(verify.evidence_dir(other, repo), (repo / 'target' / 'verify').resolve() / 'check')

    def test_deletes_only_its_own_scratch_dir(self):
        ours = tempfile.mkdtemp(prefix='lll-scratch-')
        self.assertTrue(verify.owned_scratch_dir(ours))
        self.assertIn('removed', verify.remove_scratch(ours))
        self.assertFalse(os.path.exists(ours))
        not_scratch = tempfile.mkdtemp(prefix='keep-me-')
        nested = Path(tempfile.mkdtemp()) / 'lll-scratch-1'
        nested.mkdir()
        for path in (not_scratch, str(nested), '/', ''):
            self.assertFalse(verify.owned_scratch_dir(path), path)
            verify.remove_scratch(path)
        self.assertTrue(os.path.isdir(not_scratch))
        self.assertTrue(nested.is_dir())

    def test_command_for(self):
        self.assertEqual(verify.command_for(Path('/a/v.py'))[1:], ['/a/v.py'])
        self.assertEqual(verify.command_for(Path('/a/v.sh')), ['bash', '/a/v.sh'])
        self.assertEqual(verify.command_for(Path('/a/v.js')), ['node', '/a/v.js'])
        self.assertEqual(verify.command_for(Path('/a/v')), ['/a/v'])


if __name__ == '__main__':
    unittest.main()
