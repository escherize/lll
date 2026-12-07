#!/usr/bin/env python3
"""Project-level grants (LLL-547): a member granted one project and no team
reaches exactly that project's issues and their comments, claims, asks,
evidence and attachments, plus the team record and labels; every other path
is refused or answers like a missing record. The checks live in
project_scope_checks.py, shared with the scratch-board verification."""
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
from board_startup import wait_for_endpoints
import project_scope_checks as checks

binary = str(Path(sys.argv[1]).resolve())


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


with tempfile.TemporaryDirectory(prefix='lll-project-scope-') as directory:
    root = Path(directory)
    home = root / 'home'
    home.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(home), LLL_URL=f'http://127.0.0.1:{port()}', LLL_BIND='127.0.0.1', LLL_TEAM='HOME', USER='scope-owner',
               LLL_ADMIN_EMAIL='project-scope@example.invalid', LLL_ADMIN_PASSWORD='local-project-scope-password',
               LLL_BOARD_TOKEN='local-project-scope-board')
    log = root / 'up.log'
    with log.open('w') as output:
        child = subprocess.Popen([binary, 'up', '--no-open', '--port', str(port()), '--pb-dir', str(root / 'data')],
                                 cwd=root, env=env, stdout=output, stderr=subprocess.STDOUT)
    try:
        endpoint = wait_for_endpoints(log)
        api, board = endpoint['db_url'], endpoint['board_url']
        _, auth = checks.call(api, '/api/collections/_superusers/auth-with-password',
                              {'identity': env['LLL_ADMIN_EMAIL'], 'password': env['LLL_ADMIN_PASSWORD']})
        cli_env = {k: v for k, v in env.items() if not k.startswith('LLL_ADMIN')}
        mode, rows = checks.run(api, board, auth['token'], binary, root, cli_env)
        text, failed = checks.report(mode, rows)
        if os.environ.get('PROJECT_SCOPE_REPORT'):
            Path(os.environ['PROJECT_SCOPE_REPORT']).write_text(text + '\n')
        if failed or mode != 'project-grant':
            print(text)
            sys.exit(1)
    finally:
        child.terminate()
        try:
            child.wait(timeout=20)
        except subprocess.TimeoutExpired:
            child.kill()
print('project scope: ok')
