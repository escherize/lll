#!/usr/bin/env python3
"""LLL-1066: `lll up --trust-tailscale NAME` signs a person in by the identity
header `tailscale serve` adds, and nothing else can use that header.

Off (the default), a forged header does nothing. A listen address beyond
loopback is refused, since whoever reaches the port can write the header. On,
a page load through Serve signs in the one person with that email; forgeries,
embeds, Funnel requests and bots get nothing. Requests here are written as
Serve forwards them (https://tailscale.com/kb/1312/serve): its login header,
the browser's Host. Tailscale itself is never contacted."""
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import urllib.parse
from board_startup import wait_for_endpoints

binary = str(Path(sys.argv[1]).resolve())
NAME = 'box.tail1234.ts.net'


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def call(base, path, body=None, token='', method=None, form=False, **headers):
    """One request, no redirects followed: (status, text, Set-Cookie)."""
    hdrs = {k.replace('_', '-'): v for k, v in headers.items()}
    data = None
    if body is not None:
        hdrs['Content-Type'] = 'application/x-www-form-urlencoded' if form else 'application/json'
        data = urllib.parse.urlencode(body) if form else json.dumps(body)
    if token:
        hdrs['Authorization'] = 'Bearer ' + token
    conn = http.client.HTTPConnection(urllib.parse.urlsplit(base).netloc, timeout=15)
    conn.request(method or ('GET' if body is None else 'POST'), path, data, hdrs)
    resp = conn.getresponse()
    text = resp.read().decode()
    conn.close()
    return resp.status, text, resp.getheader('Set-Cookie') or ''


def served(login, **changes):
    """The headers of a page load by `login`, as Serve passes them on."""
    return {'Host': NAME, 'Tailscale_User_Login': login, 'Sec_Fetch_Site': 'none',
            'Sec_Fetch_Mode': 'navigate', 'Sec_Fetch_Dest': 'document', **changes}


with tempfile.TemporaryDirectory(prefix='lll-1066-') as directory:
    root = Path(directory)
    (root / 'home').mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(root / 'home'), LLL_URL=f'http://127.0.0.1:{port()}', LLL_TEAM='ALPHA', USER='board-owner',
               LLL_ADMIN_EMAIL='signin@example.invalid', LLL_ADMIN_PASSWORD='local-signin-password',
               LLL_BOARD_TOKEN='local-signin-board')
    child = None

    def up(*args):
        return [binary, 'up', '--no-open', '--port', str(port()), '--pb-dir', str(root / 'data'), *args]

    def boot(log, *args):
        with log.open('w') as output:
            proc = subprocess.Popen(up(*args), cwd=root, env=env, stdout=output, stderr=subprocess.STDOUT)
        try:
            return proc, wait_for_endpoints(log)
        except BaseException:
            proc.kill()
            raise

    def admin(api):  # per boot: a restart retires the last boot's token
        return json.loads(call(api, '/api/collections/_superusers/auth-with-password', {
            'identity': env['LLL_ADMIN_EMAIL'], 'password': env['LLL_ADMIN_PASSWORD']})[1])['token']

    def stop(proc):
        proc.terminate()
        proc.wait(timeout=15)

    try:
        # Off: the served name is refused as any foreign Host is, and on a
        # loopback Host the header is one nobody reads.
        child, at = boot(root / 'off.log')
        api, board = at['db_url'], at['board_url']
        su = admin(api)

        def make(collection, **fields):
            code, text, _ = call(api, f'/api/collections/{collection}/records', fields, su)
            assert code == 200, text
            return json.loads(text)

        def member(name, email, **fields):
            return make('members', name=name, email=email, password='pw12345678', passwordConfirm='pw12345678',
                        **{'kind': 'person', 'scope': 'all', 'mode': 'rw', **fields})

        alpha = json.loads(call(api, "/api/collections/teams/records?filter=(key='ALPHA')", token=su)[1])['items'][0]['id']
        make('teams', key='BETA', name='Beta')
        ann = member('ann', 'ann@example.com')
        guest = member('guest', 'guest@example.com', scope='teams', teams=[alpha], mode='ro')
        member('bot-ann', 'annbot@example.com', kind='bot', owner=ann['id'])
        make('issues', team=alpha, title='seen through Tailscale', state='todo')
        for host, want in [(NAME, 403), (urllib.parse.urlsplit(board).netloc, 401)]:
            code, _, cookie = call(board, '/t/ALPHA/', **served('ann@example.com', Host=host))
            assert (code, cookie) == (want, ''), ('flag off', host, code, cookie)
        assert 'tailscale' not in (root / 'off.log').read_text().lower()
        stop(child)

        # Refused: exit 2 before anything listens.
        for args, extra in [(['--bind', '192.0.2.7'], {}), ([], {'LLL_BIND': '0.0.0.0'}), ([], {'LLL_BIND': '100.64.0.9'})]:
            out = subprocess.run(up('--trust-tailscale', NAME, *args), cwd=root, env={**env, **extra}, text=True,
                                 capture_output=True, timeout=20)
            assert out.returncode == 2 and 'can forge the Tailscale login' in out.stderr, (args, extra, out)

        child, at = boot(root / 'on.log', '--trust-tailscale', NAME)
        api, board, su = at['db_url'], at['board_url'], admin(at['db_url'])
        banner = (root / 'on.log').read_text()
        assert f'tailscale serve --bg {urllib.parse.urlsplit(board).port}' in banner and 'WARNING any program' in banner

        # A page load signs in, and from then on the cookie is what counts.
        code, text, cookie = call(board, '/t/ALPHA/', **served('Ann@Example.com'))
        assert code == 200 and 'seen through Tailscale' in text, (code, text[:300])
        assert 'HttpOnly' in cookie and 'SameSite=Lax' in cookie and 'Max-Age=604800' in cookie, cookie
        ann_cookie = cookie.split(';')[0]
        assert 'local-signin-board' not in cookie
        assert call(board, '/t/BETA/', Cookie=ann_cookie, Host=NAME)[0] == 200
        write = {'body': {'key': 'ALPHA-1', 'body': 'hello from ann'}, 'form': True}
        assert call(board, '/comment', **write, Cookie=ann_cookie, Host=NAME, Origin='https://' + NAME)[0] == 200
        said = json.loads(call(api, '/api/collections/comments/records', token=su)[1])['items']
        assert [c['author'] for c in said] == [ann['id']], said
        # A browser that is signed in stays who it is.
        code, _, cookie = call(board, '/t/BETA/', Cookie=ann_cookie, **served('guest@example.com'))
        assert (code, cookie) == (200, ''), (code, cookie)
        # A guest gets a guest's board.
        guest_cookie = call(board, '/t/ALPHA/', **served('guest@example.com'))[2].split(';')[0]
        assert guest_cookie and call(board, '/t/BETA/', Cookie=guest_cookie, Host=NAME)[0] == 404

        ann_in = served('ann@example.com')
        for label, want, path, kwargs in [
            ('unknown login', 401, '/t/ALPHA/', served('eve@example.com')),
            ('a bot', 401, '/t/ALPHA/', served('annbot@example.com')),
            ('filter syntax', 401, '/t/ALPHA/', served("x'||id!=''||'a'='a")),
            ('forged on loopback', 401, '/t/ALPHA/', {**ann_in, 'Host': urllib.parse.urlsplit(board).netloc}),
            ('Funnel', 403, '/t/ALPHA/', {**ann_in, 'Tailscale_Funnel_Request': '?1'}),
            ('cross-site iframe', 401, '/t/ALPHA/', {**ann_in, 'Sec_Fetch_Dest': 'iframe', 'Sec_Fetch_Site': 'cross-site'}),
            ('cross-site image', 401, '/t/ALPHA/', {**ann_in, 'Sec_Fetch_Dest': 'image', 'Sec_Fetch_Mode': 'no-cors'}),
            ('event stream', 401, '/events', {**ann_in, 'Sec_Fetch_Dest': 'empty', 'Sec_Fetch_Mode': 'cors'}),
            ('write with no cookie', 401, '/comment', {**ann_in, **write, 'Origin': 'https://' + NAME, 'Sec_Fetch_Site': 'same-origin'}),
        ]:
            code, text, cookie = call(board, path, **kwargs)
            assert (code, cookie) == (want, ''), (label, code, cookie, text[:300])
        assert '<strong>eve@example.com</strong>' in call(board, '/', **served('eve@example.com'))[1]
        text = call(board, '/', **served('<img/src=x>@example.com'))[1]
        assert '&lt;img/src=x&gt;@example.com' in text and '<img/src' not in text
        # The API takes tokens only: the header names nobody there.
        assert json.loads(call(board, '/api/collections/issues/records', **ann_in)[1]).get('totalItems', 0) == 0
        # Nobody but the administrator can move an account to another login: not
        # a member with every right, on its own account or on another's.
        for target in (ann, guest):
            code, text, _ = call(api, f"/api/collections/members/records/{target['id']}", {'email': 'eve@example.com'},
                                 ann_cookie.split('=', 1)[1], 'PATCH')
            assert 400 <= code < 500, (target['name'], code, text)
        assert call(board, '/', **served('eve@example.com'))[0] == 401
        # A deleted member is out at once, cookie and login both.
        assert call(api, f"/api/collections/members/records/{guest['id']}", token=su, method='DELETE')[0] == 204
        assert call(board, '/t/ALPHA/', **{**served('guest@example.com'), 'Cookie': guest_cookie})[0] == 401
        log = (root / 'on.log').read_text()
        assert f"Tailscale signed in Ann@Example.com as member {ann['id']}" in log and ann_cookie.split('=', 1)[1] not in log
        print('tailscale sign-in: ok')
    finally:
        if child and child.poll() is None:
            stop(child)
