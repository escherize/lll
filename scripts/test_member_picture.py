#!/usr/bin/env python3
"""A member's profile picture on a live board: set, replaced and removed on
/me, refused with a reason, and shown only to people who may see the member."""
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import zlib
from board_startup import wait_for_endpoints

binary = str(Path(sys.argv[1]).resolve())
ADMIN = ('picture@example.invalid', 'local-picture-password')


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


opener = urllib.request.build_opener(NoRedirect)


def request(url, data=None, headers=None, method=None):
    try:
        response = opener.open(urllib.request.Request(url, data=data, headers=headers or {}, method=method), timeout=30)
    except urllib.error.HTTPError as error:
        response = error
    return response.status, response.headers, response.read()


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))


def png(width, height, color, extra=b'', pixels=True):
    rows = (b'\0' + bytes(color) * width) * height if pixels else b''
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)) + extra
            + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


with tempfile.TemporaryDirectory(prefix='lll-picture-') as directory:
    root = Path(directory)
    (root / 'home').mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(root / 'home'), LLL_URL=f'http://127.0.0.1:{port()}', LLL_TEAM='ALPHA', LLL_BIND='127.0.0.1',
               USER='boss', LLL_ADMIN_EMAIL=ADMIN[0], LLL_ADMIN_PASSWORD=ADMIN[1], LLL_BOARD_TOKEN='picture-board')
    log = root / 'up.log'
    board = f'http://127.0.0.1:{port()}'
    with log.open('w') as output:
        child = subprocess.Popen([binary, 'up', '--no-open', '--port', board.rsplit(':', 1)[1], '--pb-dir', str(root / 'data')],
                                 cwd=root, env=env, stdout=output, stderr=subprocess.STDOUT)
    try:
        api = wait_for_endpoints(log)['db_url']

        def call(method, path, body=None, token=''):
            status, _, raw = request(api + path, None if body is None else json.dumps(body).encode(),
                                     {'Content-Type': 'application/json', 'Authorization': token}, method)
            assert status < 300, (method, path, status, raw)
            return json.loads(raw)

        admin = call('POST', '/api/collections/_superusers/auth-with-password',
                     {'identity': ADMIN[0], 'password': ADMIN[1]})['token']
        records = '/api/collections/%s/records'
        alpha = call('GET', records % 'teams', token=admin)['items'][0]['id']
        beta = call('POST', records % 'teams', {'key': 'BETA', 'name': 'Beta'}, admin)['id']

        def member(name, team, mode):
            made = call('POST', records % 'members', {
                'name': name, 'email': name + '@example.invalid', 'password': 'pw12345678', 'passwordConfirm': 'pw12345678',
                'kind': 'person', 'scope': 'teams', 'teams': [team], 'mode': mode}, admin)
            return made['id'], call('POST', f"/api/collections/members/impersonate/{made['id']}", {'duration': 600}, admin)['token']

        ada, ada_token = member('ada', alpha, 'ro')
        _, mate_token = member('mate', alpha, 'rw')
        _, outsider_token = member('outsider', beta, 'rw')

        def cookie(token):
            return {'Cookie': 'lll_board=' + token} if token else {}

        def post(data=None, token=ada_token, remove=False):
            part = 'name="remove"\r\n\r\n1' if remove else 'name="avatar"; filename="me.png"\r\nContent-Type: image/png\r\n\r\n'
            body = b'--XX\r\nContent-Disposition: form-data; ' + part.encode() + (data or b'') + b'\r\n--XX--\r\n'
            status, _, page = request(board + '/me/avatar', body, dict(
                cookie(token), Origin=board, **{'Content-Type': 'multipart/form-data; boundary=XX'}))
            return status, page.decode()

        def stored():
            return call('GET', f'{records % "members"}/{ada}', token=admin)['avatar']

        def view(name, token):
            query = urllib.parse.urlencode({'member': ada, 'file': name})
            return request(f'{board}/avatar?{query}', headers=cookie(token))

        # Set by a read-only member, seen by a teammate as a small still image.
        status, page = post(png(300, 200, (200, 30, 30)))
        assert status == 303, (status, page)
        first = stored()
        status, headers, data = view(first, mate_token)
        assert status == 200 and headers['Content-Type'] == 'image/png', status
        assert struct.unpack('>II', data[16:24]) == (64, 64), 'not the thumbnail'
        assert headers['Cache-Control'].startswith('private'), headers['Cache-Control']
        assert view(first, outsider_token)[0] == 404, 'another team saw the picture'
        assert view(first, '')[0] == 401, 'a visitor saw the picture'
        assert view('other.png', mate_token)[0] == 404

        # Replaced: a new address, and the old file is gone.
        assert post(png(64, 64, (30, 30, 200)))[0] == 303
        second = stored()
        assert second and second != first
        assert view(first, mate_token)[0] == 404
        assert f'file={second}' in request(board + '/me', headers=cookie(ada_token))[2].decode()

        # Refused, on /me, with the reason, and the picture stays.
        for data, reason in [
            (png(40000, 40000, (0, 0, 0), pixels=False), 'too many pixels'),
            (png(64, 64, (0, 0, 0))[:40], 'could not be read'),
            (png(64, 64, (0, 0, 0), extra=chunk(b'acTL', struct.pack('>II', 1, 0))), 'animated PNG'),
            (b"<svg xmlns='http://www.w3.org/2000/svg'/>", 'must be a PNG'),
            (b'\x89PNG\r\n\x1a\n' + b'0' * (1024 * 1024), 'larger than 1 MB'),
        ]:
            status, page = post(data)
            shown = re.search(r"role='alert'>(.*?)</p>", page)
            assert status == 400 and shown and reason in shown.group(1), (reason, status, page[-900:])
            assert 'Save picture' in page and stored() == second
        assert post(png(8, 8, (1, 2, 3)), token='picture-board')[0] == 403, 'the board token names no member'

        # Removed: twice is harmless.
        assert post(remove=True)[0] == 303 and stored() == ''
        assert post(remove=True)[0] == 303
    finally:
        child.terminate()
        child.wait(timeout=10)
print('Member picture: set, replace, remove, refusals with reasons, and visibility by team passed')
