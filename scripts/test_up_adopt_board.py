#!/usr/bin/env python3
"""Plain `lll up` never adopts another board's running server (LLL-925).

Two directories boot with `lll up` (not `lll new`) on one configured
address, sharing administrator credentials. A boot that finds the other
board running there stops with exit 4, naming both boards, and creates
nothing on it. A boot that starts its own server while the home login is
the other board's says so in one line and signs in as administrator. A fake
board that records every request must see neither a token nor a superuser
sign-in.
"""
from http.server import BaseHTTPRequestHandler
import json
from local_http import LocalHTTPServer
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request

binary = str(Path(sys.argv[1]).resolve())
DEADLINE = 120
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def value(text, name):
    m = re.search(rf'^{name} = "([^"]*)"', text, re.M)
    return m.group(1) if m else ''


with tempfile.TemporaryDirectory(prefix='lll-up-adopt-') as directory:
    root = Path(directory)
    base_env = {k: v for k, v in os.environ.items()
                if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    base_env.update(HOME=str(root / 'home'), USER='adopt-owner')
    env, dirs = {}, {}  # set per variant below

    def up(key, run_env=None, cwd=None):
        """Boot `lll up`; (process, output) once the board is up or it exited."""
        log = root / f'{key}-{time.monotonic_ns()}.log'
        with log.open('w') as handle:
            proc = subprocess.Popen([binary, 'up', '--no-open', '--port', str(free_port())],
                                    cwd=cwd or dirs[key], env=dict(run_env or env, LLL_TEAM=key),
                                    stdout=handle, stderr=subprocess.STDOUT, start_new_session=True)
        started = time.monotonic()
        while time.monotonic() - started < DEADLINE:
            out = log.read_text()
            if 'board  http' in out or proc.poll() is not None:
                return proc, out
            time.sleep(0.1)
        stop(proc)
        raise AssertionError(f'lll up did not start:\n{log.read_text()}')

    def stop(proc):
        if proc.poll() is None:
            os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout=30)

    def board_of(url):
        with opener.open(url + '/api/health', timeout=5) as r:
            return r.headers.get('Lll-Board', '')

    def teams(url):
        req = urllib.request.Request(url + '/api/collections/_superusers/auth-with-password',
                                     data=json.dumps({'identity': env['LLL_ADMIN_EMAIL'],
                                                      'password': env['LLL_ADMIN_PASSWORD']}).encode(),
                                     headers={'Content-Type': 'application/json'})
        with opener.open(req, timeout=10) as r:
            su = json.load(r)['token']
        req = urllib.request.Request(url + '/api/collections/teams/records',
                                     headers={'Authorization': 'Bearer ' + su})
        with opener.open(req, timeout=10) as r:
            return {t['key'] for t in json.load(r)['items']}

    # Twice: with a CLI command between the boots, and with none (the data
    # directory's board_id alone must stop the adoption).
    for variant, with_command in (('command', True), ('bare', False)):
        shared = f'http://127.0.0.1:{free_port()}'
        env = dict(base_env, LLL_CONFIG_HOME=str(root / f'config-{variant}'), LLL_URL=shared,
                   LLL_ADMIN_EMAIL='adopt@example.invalid', LLL_ADMIN_PASSWORD='adopt-password-1234')
        home = root / f'config-{variant}/lll/lll.toml'
        dirs = {'AAA': root / f'a-{variant}', 'BBB': root / f'b-{variant}'}
        for d in dirs.values():
            d.mkdir()

        # A boots at the shared address and its login learns A's board.
        proc, out = up('AAA')
        try:
            assert 'board  http' in out, out
            board_a = board_of(shared)
            assert board_a.startswith('b-'), board_a
            # lll up records the board with the login it saves.
            assert value(home.read_text(), 'board') == board_a, home.read_text()
            if with_command:
                r = subprocess.run([binary, 'issue', 'create', '-t', 'from a'], cwd=dirs['AAA'],
                                   env=dict(env, LLL_TEAM='AAA'), text=True, capture_output=True, timeout=30)
                assert r.returncode == 0, r.stdout + r.stderr
        finally:
            stop(proc)

        # B starts its own server there. The home login is A's: one line says
        # so, without the wrong-board advice meant for an adopted server.
        proc_b, out = up('BBB')
        try:
            assert 'board  http' in out, out
            board_b = board_of(shared)
            assert board_b.startswith('b-') and board_b != board_a, (board_a, board_b)
            lines = [l for l in out.splitlines() if 'saved for another board' in l]
            assert len(lines) == 1 and lines[0].startswith('auth   '), out
            assert 'another local board has this address' not in out, out
            assert 'is not valid' not in out, out

            # A again, while B runs: B is not adopted. Exit 4, both boards
            # named, and no team AAA on B.
            proc, out = up('AAA')
            assert proc.wait(timeout=30) == 4, (proc.returncode, out)
            assert board_a in out and board_b in out, out
            assert 'created team' not in out and 'superuser' not in out, out
            assert 'AAA' not in teams(shared), teams(shared)
        finally:
            stop(proc_b)

    # A fake board at the configured address: no token, and no superuser
    # sign-in with the directory's administrator password.
    seen = []

    class Imposter(BaseHTTPRequestHandler):
        def reply(self):
            length = int(self.headers.get('Content-Length') or 0)
            body = self.rfile.read(length).decode() if length else ''
            seen.append((self.command, self.path, self.headers.get('Authorization'), body))
            self.send_response(200)
            self.send_header('Lll-Board', 'b-imposter')
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"code":200,"message":"API is healthy.","data":{}}')

        do_GET = do_POST = reply

        def log_message(self, *args):
            pass

    server = LocalHTTPServer(('127.0.0.1', 0), Imposter)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    fake = f'http://127.0.0.1:{server.server_address[1]}'
    try:
        fenv = dict(base_env, LLL_CONFIG_HOME=str(root / 'config-fake'))
        fhome = root / 'config-fake/lll/lll.toml'
        fhome.parent.mkdir(parents=True)
        fhome.write_text(f'url = "{fake}"\ntoken = "vis-token"\nboard = "b-vis"\n')
        vis = root / 'vis'
        (vis / 'pb/pb_data').mkdir(parents=True)
        admin = vis / 'pb/pb_data/.lll-admin.json'
        admin.write_text(json.dumps({'url': fake, 'email': 'vis@example.invalid', 'password': 'vis-admin-secret'}))
        admin.chmod(0o600)
        proc, out = up('VIS', run_env=fenv, cwd=vis)
        assert proc.wait(timeout=30) == 4, (proc.returncode, out)
        assert 'b-imposter' in out and 'b-vis' in out, out
        assert not any(s[2] for s in seen), seen
        assert not any('_superusers' in s[1] or 'vis-admin-secret' in s[3] for s in seen), seen
    finally:
        server.shutdown()
    print('lll up: another board at the address is never adopted: ok')
