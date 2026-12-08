#!/usr/bin/env python3
"""Two local boards on one machine (LLL-925).

Both directories' .lll.toml name the same address, as every local board's
default does. Started in either order, a command from either directory
reaches its own board, or refuses naming both boards. A board that did not
issue a login never receives its token: a fake board that records every
Authorization header must see none.
"""
from allowed_login import confirm_admin  # LLL-910: scripted admin commands are confirmed
import base64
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
            if order == ('APR', 'VIS'):
                # Reopened with the home login VIS's board issued: it is not
                # used here, and the boot says why instead of "not valid".
                assert 'is not valid' not in out, out
                assert 'superuser' not in out or 'saved for another board' in out, out
            else:
                # 'member invite' from a directory with no .lll.toml prints
                # the board url, which the board check proves fronts the API
                # (review 2, item 2).
                web = re.search(r'board  (http\S+)', out).group(1).rstrip('/')
                plain0 = root / 'plain0'
                plain0.mkdir(exist_ok=True)
                r = subprocess.run([binary, *confirm_admin(('member', 'invite', 'bob', '--email', 'bob@example.invalid'))],
                                   cwd=plain0, env=env, text=True, capture_output=True, timeout=30)
                assert r.returncode == 0, r.stdout + r.stderr
                assert f'lll login --url {web} ' in r.stdout, (web, r.stdout, r.stderr)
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

            if order == ('APR', 'VIS'):
                # 'lll login' to a local board records the board it logged
                # in to, so the fresh home login is the one sent there, not
                # an older logins.toml login for the same board.
                saved = re.search(rf'^{re.escape(marked)} = "([^"]+)"', logins.read_text(), re.M)
                token = saved.group(1) if saved else value(home.read_text(), 'token')
                r = subprocess.run([binary, 'login', '--url', shared, '--token', '-'], input=token + '\n',
                                   cwd=dirs[first], env=env, text=True, capture_output=True, timeout=30)
                assert r.returncode == 0, r.stdout + r.stderr
                assert value(home.read_text(), 'board') == boards[first], home.read_text()
                assert value(home.read_text(), 'token') == token, home.read_text()
        finally:
            for proc in procs:
                stop(proc)

    # Review 2, item 1: one board, stopped and reopened, keeps the CLI's
    # token. Its own API passes the board check, so there is no superuser boot.
    env.update(LLL_CONFIG_HOME=str(root / 'config-solo'))
    dirs['SOLO'] = root / 'solo'
    dirs['SOLO'].mkdir()
    proc, out = boot('SOLO')
    stop(proc)
    proc, out = boot('SOLO')
    stop(proc)
    assert 'auth ' not in out and 'cli    unchanged' in out, out

    # A board that did not issue a login never receives it, by any path. A
    # fresh config, so nothing above (the home login) changes the answer.
    env.update(LLL_CONFIG_HOME=str(root / 'config2'))
    logins = root / 'config2/lll/logins.toml'
    home = root / 'config2/lll/lll.toml'
    home.parent.mkdir(parents=True)
    seen = []
    answer = {'board': 'b-imposter'}

    class Imposter(BaseHTTPRequestHandler):
        def reply(self):
            seen.append((self.command, self.path, self.headers.get('Authorization')))
            self.send_response(200)
            if answer['board']:
                self.send_header('Lll-Board', answer['board'])
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"items":[],"page":1,"perPage":30,"totalItems":0,"totalPages":0}')

        do_GET = do_POST = reply

        def log_message(self, *args):
            pass

    server = LocalHTTPServer(('127.0.0.1', 0), Imposter)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    fake = f'http://127.0.0.1:{server.server_address[1]}'
    plain = root / 'plain'  # no .lll.toml: the home config decides
    plain.mkdir()
    vis = boards['VIS']

    def tokens_sent():
        return [s for s in seen if s[2] is not None]

    def refused(*args, cwd=None, names=(vis,)):
        r = lll('VIS', *args, cwd=cwd)
        assert r.returncode == 4, (args, r.returncode, r.stdout, r.stderr)
        for name in names:
            assert name in r.stderr, (args, name, r.stderr)
        assert not tokens_sent(), (args, seen)
        return r

    try:
        logins.write_text(f'"{fake}#{vis}" = "vis-token"\n')
        # .lll.toml names VIS's board at the fake address.
        attach('VIS', fake, vis)
        refused('issue', 'list', names=(vis, 'b-imposter'))
        # Review 1: 'lll api' goes through the same check.
        refused('api', 'GET', '/api/collections/issues/records', names=(vis, 'b-imposter'))
        refused('api', 'POST', '/api/collections/issues/records', '--body', '{}', names=(vis, 'b-imposter'))
        # Review 3: no board in .lll.toml, the only login is VIS's: refused,
        # naming VIS, and the answering board is not recorded.
        attach('VIS', fake)
        refused('issue', 'list', names=(vis, 'b-imposter'))
        assert 'board' not in toml('VIS'), toml('VIS')
        # Review 5: a server with no board id, where one is recorded.
        answer['board'] = ''
        attach('VIS', fake, vis)
        refused('issue', 'list')
        refused('api', 'GET', '/api/collections/issues/records')
        # ... and with only the login's board recorded.
        attach('VIS', fake)
        refused('issue', 'list')
        assert 'board' not in toml('VIS'), toml('VIS')

        # Review 2: a home login due for renewal is not posted to the wrong
        # board's auth-refresh; the refusal ('sent it nothing') is true.
        answer['board'] = 'b-imposter'
        def b64(obj):
            return base64.urlsafe_b64encode(json.dumps(obj).encode()).rstrip(b'=').decode()
        due = '.'.join([b64({'alg': 'HS256'}), b64({'id': 'abc123def456ghi', 'collectionId': 'pbc_members',
                        'exp': int(time.time()) + 600, 'refreshable': True, 'type': 'auth'}), 'sig'])
        logins.write_text('')
        home.write_text(f'url = "{fake}"\ntoken = "{due}"\nboard = "{vis}"\n')
        r = refused('issue', 'list', '--team', 'VIS', cwd=plain, names=(vis, 'b-imposter'))
        assert 'sent it nothing' in r.stderr or 'did not send it' in r.stderr, r.stderr
        assert not any('auth-refresh' in s[1] for s in seen), seen

        # Review 4: a fresh home login recorded for the answering board wins
        # over an older logins.toml login for it.
        answer['board'] = 'b-x'
        home.write_text(f'url = "{fake}"\ntoken = "fresh-home-token"\nboard = "b-x"\n')
        logins.write_text(f'"{fake}#b-x" = "old-token"\n')
        lll('VIS', 'issue', 'list', '--team', 'VIS', cwd=plain)
        sent = {s[2] for s in tokens_sent()}
        assert sent == {'Bearer fresh-home-token'}, seen
    finally:
        server.shutdown()
    print('two local boards, either order: ok')
