#!/usr/bin/env python3
"""Two local boards on one machine (LLL-925).

Both directories' .lll.toml name the same address, as every local board's
default does. Started in either order, a command from either directory
reaches its own board, or refuses naming both boards. A board that did not
issue a login never receives its token: a fake board that records every
Authorization header must see none.
"""
from allowed_login import confirm_admin  # LLL-910: scripted admin commands are confirmed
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

binary = str(Path(sys.argv[1]).resolve())
DEADLINE = 120


def free_port():
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    port = s.getsockname()[1]
    s.close()
    return port


with tempfile.TemporaryDirectory(prefix='lll-two-boards-') as directory:
    root = Path(directory)
    env = {k: v for k, v in os.environ.items()
           if not k.startswith('LLL_') and k != 'XDG_CONFIG_HOME'}
    env.update(HOME=str(root / 'home'), LLL_CONFIG_HOME=str(root / 'config'))
    logins = root / 'config/lll/logins.toml'
    home = root / 'config/lll/lll.toml'
    shared = f'http://127.0.0.1:{free_port()}'
    dirs = {'VIS': root / 'vis', 'APR': root / 'apr'}
    for d in dirs.values():
        d.mkdir()

    def toml(key):
        return (dirs[key] / '.lll.toml').read_text()

    def value(text, name):
        m = re.search(rf'^{name} = "([^"]*)"', text, re.M)
        return m.group(1) if m else ''

    def attach(key, url, board=''):
        text = f'team = "{key}"\nurl = "{url}"\n'
        if board:
            text += f'board = "{board}"\n'
        (dirs[key] / '.lll.toml').write_text(text)

    def lll(key, *args, cwd=None):
        return subprocess.run([binary, *confirm_admin(args)], cwd=cwd or dirs[key], env=env,
                              text=True, capture_output=True, timeout=30)

    def ok(key, *args):
        r = lll(key, *args)
        assert r.returncode == 0, f'{key} {args}: {r.stdout}{r.stderr}'
        return r.stdout

    def boot(key):
        log = root / f'{key}-{time.monotonic_ns()}.log'
        with log.open('w') as handle:
            proc = subprocess.Popen(
                [binary, 'new', key.title(), '--key', key, '--no-open', '--port', str(free_port())],
                cwd=dirs[key], env=env, stdout=handle, stderr=handle, start_new_session=True)
        started = time.monotonic()
        while time.monotonic() - started < DEADLINE:
            out = log.read_text()
            if 'board  http' in out:
                return proc, out
            if proc.poll() is not None:
                raise AssertionError(f'lll new exited early:\n{out}')
            time.sleep(0.1)
        os.killpg(proc.pid, signal.SIGTERM)
        raise AssertionError(f'lll new did not start:\n{log.read_text()}')

    def stop(proc):
        os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout=30)

    def create(key):
        made = json.loads(ok(key, 'issue', 'create', '-t', f'from {key}', '--json'))
        assert made['key'].startswith(key + '-'), (key, made)
        return made['key']

    boards = {}
    for order in (('VIS', 'APR'), ('APR', 'VIS')):
        first, second = order
        # Both directories name the shared address, as a default would.
        for key in order:
            attach(key, shared, boards.get(key, ''))
        procs = []
        try:
            proc, out = boot(first)
            procs.append(proc)
            assert 'WARNING' not in out, out
            proc, out = boot(second)
            procs.append(proc)
            # The second board moved, said so, and rewrote its own .lll.toml.
            assert f'WARNING port {shared.rsplit(":", 1)[1]} is taken' in out, out
            assert value(toml(first), 'url') == shared, toml(first)
            assert value(toml(second), 'url') != shared, toml(second)
            for key in order:
                board = value(toml(key), 'board')
                assert board.startswith('b-'), (key, toml(key))
                assert boards.setdefault(key, board) == board, (key, boards, board)
            assert boards['VIS'] != boards['APR'], boards

            # Each directory reaches its own board.
            for key in order:
                create(key)
                listed = ok(key, 'issue', 'list')
                other = 'APR' if key == 'VIS' else 'VIS'
                assert f'{key}-' in listed and f'{other}-' not in listed, (key, listed)

            # The moved board's directory with a stale url: refused, naming
            # both boards, and nothing created on the board that answered.
            attach(second, shared, boards[second])
            refused = lll(second, "issue", "create", "-t", "stray")
            assert refused.returncode == 4, (refused.returncode, refused.stdout, refused.stderr)
            assert boards[first] in refused.stderr and boards[second] in refused.stderr, refused.stderr
            assert 'stray' not in ok(first, 'issue', 'list')

            # Old files: no board in .lll.toml, an unmarked login. The first
            # command learns the board and records it in both.
            text = logins.read_text()
            marked = f'"{shared}#{boards[first]}"'
            assert marked in text, text
            text = re.sub(rf'^"{re.escape(shared)}" = .*\n', '', text, flags=re.M)
            logins.write_text(text.replace(marked, f'"{shared}"'))
            attach(first, shared)
            create(first)
            assert value(toml(first), 'board') == boards[first], toml(first)
            home_text = home.read_text()
            if value(home_text, 'url') == shared and value(home_text, 'board') == boards[first]:
                pass  # the home config's login for this board was the one sent
            else:
                assert marked in logins.read_text(), logins.read_text()
        finally:
            for proc in procs:
                stop(proc)

    # A board that did not issue the login never receives it.
    seen = []

    class Imposter(BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append(self.headers.get('Authorization'))
            self.send_response(200)
            self.send_header('Lll-Board', 'b-imposter')
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"items":[],"page":1,"perPage":30,"totalItems":0,"totalPages":0}')

        def log_message(self, *args):
            pass

    server = LocalHTTPServer(('127.0.0.1', 0), Imposter)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    fake = f'http://127.0.0.1:{server.server_address[1]}'
    try:
        with logins.open('a') as handle:
            handle.write(f'"{fake}#{boards["VIS"]}" = "vis-token"\n')
        # .lll.toml names VIS's board at the fake address.
        attach('VIS', fake, boards['VIS'])
        refused = lll('VIS', 'issue', 'list')
        assert refused.returncode == 4, (refused.returncode, refused.stdout, refused.stderr)
        assert 'b-imposter' in refused.stderr and boards['VIS'] in refused.stderr, refused.stderr
        # No board in .lll.toml: the only login is VIS's, so it is not sent.
        attach('VIS', fake)
        refused = lll('VIS', 'issue', 'list')
        assert refused.returncode == 4, (refused.returncode, refused.stdout, refused.stderr)
        assert 'b-imposter' in refused.stderr and boards['VIS'] in refused.stderr, refused.stderr
        assert seen and all(a is None for a in seen), seen
    finally:
        server.shutdown()
    print('two local boards, either order: ok')
