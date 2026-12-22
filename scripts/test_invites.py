#!/usr/bin/env python3
"""Single-use invite links (LLL-544): 'lll invite create' prints <board>/join/<code>;
redeeming it once creates a person member with exactly the invite's grants and sets
the board cookie; every other redemption is refused with the fix named."""
from allowed_login import confirm_admin  # LLL-910: scripted admin commands are confirmed
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from board_startup import wait_for_endpoints
from local_http import LocalHTTPServer

binary = str(Path(sys.argv[1]).resolve())
FIX = 'ask whoever invited you for a new link'


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


raw = urllib.request.build_opener(NoRedirect)


def call(base, path, body=None, token='', method=None, headers=None, form=False):
    """(status, parsed-or-text body, response headers). Never raises on HTTP errors."""
    hdrs = dict(headers or {})
    if body is not None:
        hdrs['Content-Type'] = 'application/x-www-form-urlencoded' if form else 'application/json'
    if token:
        hdrs['Authorization'] = 'Bearer ' + token
    data = None if body is None else (urllib.parse.urlencode(body) if form else json.dumps(body)).encode()
    req = urllib.request.Request(base + path, method=method, headers=hdrs, data=data)
    try:
        resp = raw.open(req, timeout=15)
    except urllib.error.HTTPError as e:
        resp = e
    text = resp.read().decode()
    try:
        text = json.loads(text)
    except ValueError:
        pass
    return resp.status, text, resp.headers


with tempfile.TemporaryDirectory(prefix='lll-invites-') as directory:
    root = Path(directory)
    home = root / 'home'
    home.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(home), LLL_URL=f'http://127.0.0.1:{port()}', LLL_TEAM='ALPHA',
               LLL_BIND='127.0.0.1', USER='invite-owner', LLL_ADMIN_EMAIL='invites@example.invalid',
               LLL_ADMIN_PASSWORD='local-invites-password', LLL_BOARD_TOKEN='local-invites-board')
    log = root / 'up.log'
    with log.open('w') as output:
        child = subprocess.Popen([binary, 'up', '--no-open', '--port', str(port()), '--pb-dir', str(root / 'data')],
                                 cwd=root, env=env, stdout=output, stderr=subprocess.STDOUT)
    try:
        endpoint = wait_for_endpoints(log)
        api, board = endpoint['db_url'], endpoint['board_url']
        _, su, _ = call(api, '/api/collections/_superusers/auth-with-password',
                        {'identity': env['LLL_ADMIN_EMAIL'], 'password': env['LLL_ADMIN_PASSWORD']})
        su = su['token']
        _, teams, _ = call(api, '/api/collections/teams/records', token=su)
        alpha = next(t for t in teams['items'] if t['key'] == 'ALPHA')
        _, beta, _ = call(api, '/api/collections/teams/records', {'key': 'BETA', 'name': 'Beta'}, su)
        call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'alpha work', 'state': 'todo'}, su)
        call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'beta secret', 'state': 'todo'}, su)

        def member(name, **access):
            body = {'name': name, 'email': f'{name}@example.test', 'password': 'pw12345678',
                    'passwordConfirm': 'pw12345678', 'kind': 'person', **access}
            code, rec, _ = call(api, '/api/collections/members/records', body, su)
            assert code == 200, rec
            _, a, _ = call(api, '/api/collections/members/auth-with-password',
                           {'identity': body['email'], 'password': body['password']})
            return a['token']

        owner = member('owner', scope='all', mode='rw')
        cli = dict(env, LLL_URL=api, LLL_WEB_URL=board, LLL_TOKEN=owner, LC_ALL='C')

        def lll(*argv, token=owner):
            return subprocess.run([binary, *confirm_admin(argv)], cwd=root, env=dict(cli, LLL_TOKEN=token), text=True,
                                  capture_output=True, timeout=30)

        def invite(*argv, token=owner):
            out = lll('invite', 'create', *argv, token=token)
            assert out.returncode == 0, out.stdout + out.stderr
            link = out.stdout.strip()
            assert link.startswith(board + '/join/') and len(link.rsplit('/', 1)[1]) == 43, link
            return link[len(board):]

        def redeem(path, name, headers=None):
            # The board's own form sends its Origin; every board POST needs it (LLL-630).
            return call(board, path, {'name': name}, method='POST', headers=headers or {'Origin': board}, form=True)

        # The form: outside the gate, and nothing about it leaks the code.
        path = invite('--team', 'ALPHA', '--ro')
        code, page, headers = call(board, path)
        assert code == 200 and "<form method='post'" in page, page
        assert headers['Referrer-Policy'] == 'same-origin' and headers['Cache-Control'] == 'no-store', headers
        assert "frame-ancestors 'none'" in headers['Content-Security-Policy'], headers

        # Another site cannot submit the form, and trying does not spend the code.
        code, page, headers = redeem(path, 'csrf', {'Sec-Fetch-Site': 'cross-site', 'Origin': 'https://evil.example'})
        assert code == 403 and 'Set-Cookie' not in headers, (code, headers)
        # A name the redeemer may not take keeps the code alive too.
        for taken in ['owner', 'OWNER', 'bot-me', '<b>x</b>']:
            code, page, headers = redeem(path, taken)
            assert code == 400 and "<form method='post'" in page and 'Set-Cookie' not in headers, (taken, code, page)

        # Redeeming once works: a 303 to the member's own page, never the code.
        code, _, headers = redeem(path, 'Ada Reader')
        assert code == 303 and headers['Location'] == '/me', (code, dict(headers))
        assert path.rsplit('/', 1)[1] not in headers['Location']
        cookie = headers['Set-Cookie']
        for attr in ['lll_board=', 'Path=/', 'Max-Age=31536000', 'HttpOnly', 'SameSite=Lax']:
            assert attr in cookie, cookie
        token = cookie.split('lll_board=', 1)[1].split(';', 1)[0]

        # LLL-648: /me links the member's boards and offers its CLI login. A
        # GET never shows the token; the board's own form POST does.
        ada = {'Cookie': f'lll_board={token}'}
        code, page, headers = call(board, '/me', headers=ada)
        assert code == 200 and 'Ada Reader (read-only, ALPHA)' in page and "href='/t/ALPHA/'" in page, page
        assert token not in page and "action='/me'" in page, page
        assert headers['Cache-Control'] == 'no-store' and "default-src 'none'" in headers['Content-Security-Policy']
        code, page, headers = call(board, '/me', {}, method='POST', headers=dict(ada, Origin=board), form=True)
        assert code == 200 and token in page and f'lll login --url {board} --token -' in page, page
        assert 'lll attach --key ALPHA' in page and headers['Cache-Control'] == 'no-store', page
        # Another page cannot make the board show it, nor can a request with no Origin.
        for hostile in [dict(ada, Origin='https://evil.example'), dict(ada, Origin=board, **{'Sec-Fetch-Site': 'same-site'}), ada]:
            code, page, _ = call(board, '/me', {}, method='POST', headers=hostile, form=True)
            assert code == 403 and token not in str(page), (hostile, code, page)
        # No cookie: the gate's 401. The board token names no member: nothing to show.
        assert call(board, '/me')[0] == 401
        code, page, _ = call(board, '/me', {}, method='POST', form=True,
                             headers={'Cookie': f"lll_board={env['LLL_BOARD_TOKEN']}", 'Origin': board})
        assert code == 403 and 'names no member' in page and 'eyJ' not in page, (code, page)
        # The token it shows logs a fresh machine's CLI in; a read-only member's
        # ready line names a read, not a write.
        ada_home = root / 'ada-home'
        ada_home.mkdir()
        ada_env = {k: v for k, v in env.items() if not k.startswith('LLL_')}
        ada_env.update(HOME=str(ada_home), LC_ALL='C')
        out = subprocess.run([binary, 'login', '--url', board, '--token', '-'], input=token + '\n', cwd=ada_home,
                             env=ada_env, text=True, capture_output=True, timeout=30)
        assert out.returncode == 0 and 'logged in as Ada Reader' in out.stdout, out.stdout + out.stderr
        assert 'ready (read-only): lll issue list' in out.stdout and 'issue create' not in out.stdout, out.stdout
        out = subprocess.run([binary, 'issue', 'list'], cwd=ada_home, env=ada_env, text=True, capture_output=True,
                             timeout=30)
        assert out.returncode == 0 and 'alpha work' in out.stdout and 'beta' not in out.stdout, out.stdout + out.stderr
        out = subprocess.run([binary, 'login', '--url', board, '--token', '-'], input=su + '\n', cwd=ada_home,
                             env=ada_env, text=True, capture_output=True, timeout=30)
        assert out.returncode != 0 and 'not accept that token' in out.stderr, out.stdout + out.stderr

        # LLL-632: a browser already signed in is told, before it joins, that
        # joining replaces that login in this browser.
        warned = invite('--team', 'ALPHA', '--ro')
        code, page, _ = call(board, warned, headers=ada)
        assert code == 200 and 'Accept this invitation as <strong>Ada Reader</strong>' in page, page
        code, page, _ = call(board, warned, headers={'Cookie': f"lll_board={env['LLL_BOARD_TOKEN']}"})
        assert 'Accept this invitation as' not in page, page
        code, page, _ = call(board, warned)
        assert code == 200 and 'signed in to this board' not in page, page

        # The member holds exactly the invite's grants and nothing it chose.
        rec = next(m for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
                   if m['name'] == 'Ada Reader')
        assert (rec['kind'], rec['owner'], rec['scope'], rec['teams'], rec['mode']) == \
            ('person', '', 'teams', [alpha['id']], 'ro'), rec
        # Its token reads ALPHA and nothing of BETA, and cannot write.
        assert [t['key'] for t in call(api, '/api/collections/teams/records', token=token)[1]['items']] == ['ALPHA']
        assert [i['title'] for i in call(api, '/api/collections/issues/records', token=token)[1]['items']] == ['alpha work']
        assert call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'x', 'state': 'todo'},
                    token)[0] == 403

        # A second redemption, an unknown code and an expired code are refused, naming the fix.
        code, page, headers = redeem(path, 'Second Person')
        assert code == 410 and 'already been used' in page and FIX in page.lower(), (code, page)
        assert 'Set-Cookie' not in headers and "<form method='post'" not in page
        code, page, _ = redeem('/join/' + 'A' * 43, 'Nobody')
        assert code == 404 and FIX in page.lower(), (code, page)
        stale = invite('--team', 'ALPHA')
        listed = call(api, '/api/collections/invites/records?sort=-created&perPage=1', token=su)[1]['items'][0]
        assert stale.rsplit('/', 1)[1] not in json.dumps(listed), 'the invite stored its code'
        call(api, f"/api/collections/invites/records/{listed['id']}", {'expires': '2020-01-01 00:00:00.000Z'}, su,
             method='PATCH')
        code, page, _ = redeem(stale, 'Late Person')
        assert code == 410 and 'expired' in page and FIX in page.lower(), (code, page)
        assert not any(m['name'] in ('Second Person', 'Nobody', 'Late Person')
                       for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items'])

        # An administrator, legacy full person or superuser mints (LLL-629): a
        # scoped guest's own invites would outlive its removal.
        WHO = 'only a workspace administrator, a person with read-write access to every team, or a superuser, can create invites'
        guest = member('guest', scope='teams', teams=[alpha['id']], mode='rw')
        reader = member('reader', scope='teams', teams=[alpha['id']], mode='ro')
        for tok in [reader, guest]:
            out = lll('invite', 'create', '--team', 'ALPHA', '--ro', token=tok)
            assert out.returncode != 0 and WHO in out.stderr.lower(), out.stdout + out.stderr
            code, body, _ = call(api, '/api/lll/invites', {'teams': [alpha['id']], 'mode': 'rw'}, tok)
            assert code == 403 and WHO in body['message'].lower(), body
        code, body, _ = call(api, '/api/lll/invites', {'teams': [], 'mode': 'rw'}, owner)
        assert code == 400, body
        code, body, _ = call(api, '/api/lll/invites', {'teams': ['nosuchteam00001'], 'mode': 'rw'}, owner)
        assert code == 400 and 'that you can see' in body['message'], body
        # The name rule holds after joining too: a member renaming itself
        # through the API gets the redeemer's rule. Its other fields stay editable.
        me = rec_id = next(m for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
                           if m['name'] == 'Ada Reader')['id']
        for bad in ['bot-evil', 'Ｓcratch', 'OWNER', 'Owner', '<img src=x onerror=alert(1)>', 'Ada  Reader', 'Ada.']:
            code, body, _ = call(api, f'/api/collections/members/records/{me}', {'name': bad}, token, method='PATCH')
            assert code == 400, (bad, code, body)
        assert call(api, f'/api/collections/members/records/{me}', {'name': 'Ada Reader'}, token, method='PATCH')[0] == 200
        assert call(api, f'/api/collections/members/records/{me}', {'name': 'ada reader'}, token, method='PATCH')[0] == 200
        assert call(api, f'/api/collections/members/records/{me}', {'name': 'Ada R'}, token, method='PATCH')[0] == 200
        # A superuser is not held to it (existing names predate the rule).
        assert call(api, f'/api/collections/members/records/{rec_id}', {'name': 'Ada R.'}, su, method='PATCH')[0] == 200
        assert call(api, f'/api/collections/members/records/{me}', {'emailVisibility': False}, token,
                    method='PATCH')[0] == 200
        # A member with an owner does not invite people, bot or person.
        code, ownedp, _ = call(api, '/api/collections/members/records', {
            'name': 'ownedp', 'email': 'ownedp@example.test', 'password': 'pw12345678', 'passwordConfirm': 'pw12345678',
            'kind': 'person', 'owner': next(m for m in call(api, '/api/collections/members/records?perPage=200',
                                                            token=su)[1]['items'] if m['name'] == 'owner')['id'],
            'scope': 'teams', 'teams': [alpha['id']], 'mode': 'rw'}, su)
        assert code == 200, ownedp
        ownedp_tok = call(api, '/api/collections/members/auth-with-password',
                          {'identity': 'ownedp@example.test', 'password': 'pw12345678'})[1]['token']
        code, body, _ = call(api, '/api/lll/invites', {'teams': [alpha['id']], 'mode': 'rw'}, ownedp_tok)
        assert code == 403 and WHO in body['message'].lower(), body
        # A bot does not invite people, even one owned by a full member.
        out = lll('bot', 'bot-inviter')
        assert out.returncode == 0, out.stdout + out.stderr
        # 'lll bot' prints an agent prompt whose token line is an export (LLL-546).
        bot = next(l for l in out.stdout.splitlines() if l.startswith('export LLL_TOKEN='))[len('export LLL_TOKEN='):]
        code, body, _ = call(api, '/api/lll/invites', {'teams': [alpha['id']], 'mode': 'ro'}, bot)
        assert code == 403 and WHO in body['message'].lower(), body
        rw = invite('--team', 'ALPHA', token=owner)
        code, _, headers = redeem(rw, 'Rae Writer')
        assert code == 303, code
        rae = headers['Set-Cookie'].split('lll_board=', 1)[1].split(';', 1)[0]
        rec = next(m for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
                   if m['name'] == 'Rae Writer')
        assert (rec['scope'], rec['teams'], rec['mode']) == ('teams', [alpha['id']], 'rw'), rec

        # A joined rw member may create a bot it owns, under the same name rule,
        # so it cannot impersonate an existing bot ('bot-inviter') in attribution.
        def own_bot(name, token=rae, owner=rec['id']):
            return call(api, '/api/collections/members/records', {
                'name': name, 'kind': 'bot', 'owner': owner, 'email': f'b{len(name)}{abs(hash(name))}@example.test',
                'password': 'pw12345678', 'passwordConfirm': 'pw12345678'}, token)
        for bad in ['bot-Inviter', 'bot-ｉnviter', 'bot-inviter​', 'bot-<img src=x onerror=alert(1)>',
                    'bot-' + 'a' * 300, 'bot-x\x1b[2J\nsecond line']:
            code, body, _ = own_bot(bad)
            assert code == 400, (bad, code, body)
        code, body, _ = own_bot('bot-rae-helper')
        assert code == 200 and body['owner'] == rec['id'], body
        out = lll('bot', 'bot-rae-cli', token=rae)
        assert out.returncode == 0, out.stdout + out.stderr
        # A superuser is not held to it.
        code, body, _ = own_bot('bot-Rae.', su)
        assert code == 200, body

        # Two members renaming to names that differ only by case at the same
        # moment: the database index, not only the hook's check, lets one win.
        import threading
        writers = [(token, me), (rae, rec['id'])]
        for round_ in range(10):
            barrier, results = threading.Barrier(2), [None, None]

            def rename(i, name):
                tok, member_id = writers[i]
                barrier.wait()
                results[i] = call(api, f'/api/collections/members/records/{member_id}', {'name': name}, tok,
                                  method='PATCH')[0]
            threads = [threading.Thread(target=rename, args=(i, n))
                       for i, n in enumerate([f'Race{round_}', f'race{round_}'])]
            for th in threads:
                th.start()
            for th in threads:
                th.join()
            assert sorted(results) == [200, 400], (round_, results)

        # A batch of checked name writes is refused (sub-request i+1 runs inside
        # sub-request i's save, so a lock held across it would deadlock), and
        # the next rename and redemption still complete promptly.
        import time
        settings = {'batch': {'enabled': True, 'maxRequests': 10, 'timeout': 3, 'maxBodySize': 0}}
        assert call(api, '/api/settings', settings, su, method='PATCH')[0] == 200
        renames = [{'method': 'PATCH', 'url': f'/api/collections/members/records/{me}', 'body': {'name': f'Batch Name {n}'}}
                   for n in range(2)]
        code, body, _ = call(api, '/api/batch', {'requests': renames}, token)
        assert code == 400, (code, body)
        assert 'send each create or rename on its own' in json.dumps(body), body
        started = time.monotonic()
        assert call(api, f'/api/collections/members/records/{me}', {'name': 'After Batch'}, token, method='PATCH')[0] == 200
        assert redeem(invite('--team', 'ALPHA', '--read-only'), 'After Batch Joiner')[0] == 303
        assert time.monotonic() - started < 3, 'a name write waited on a lock a batch left held'
        assert call(api, '/api/settings', {'batch': {'enabled': False}}, su, method='PATCH')[0] == 200

        # The invites collection answers no member token: list, view, filter, create.
        for tok in [owner, guest, token]:
            assert call(api, '/api/collections/invites/records', token=tok)[0] == 403
            assert call(api, f"/api/collections/invites/records/{listed['id']}", token=tok)[0] == 403
            assert call(api, "/api/collections/members/records?filter=@collection.invites.mode='ro'", token=tok)[0] == 403
            # 400 from PocketBase (hidden field); a team-scoped caller is
            # refused earlier, 403, for walking out of members (LLL-551).
            assert call(api, "/api/collections/members/records?filter=invites_via_redeemed_by.mode='ro'",
                        token=tok)[0] in (400, 403)
            assert call(api, '/api/collections/invites/records', {'code_hash': 'a' * 64, 'mode': 'rw'}, tok)[0] == 403
        # Control: a superuser does see them, so the 403s above are the rules.
        assert call(api, '/api/collections/invites/records', token=su)[1]['totalItems'] == 5  # four, plus LLL-632's warned link
        # LLL-730: group output, stale local web_url, and each invited human's
        # actual browser -> token login -> privately owned scoped bot flow.
        count_before = call(api, '/api/collections/invites/records', token=su)[1]['totalItems']
        for labels in [('--for', ''), ('--for', 'Same', '--for', 'same'), ('--for', 'bad\nname'), ('--for', 'bad\x1bname')]:
            result = lll('invite', 'create', '--team', 'ALPHA', *labels)
            assert result.returncode == 2, result.stderr
        assert call(api, '/api/collections/invites/records', token=su)[1]['totalItems'] == count_before
        assert lll('config', 'set', 'web_url', 'http://127.0.0.1:1').returncode == 0
        hosted_env = dict(cli, LLL_URL=board)
        hosted_env.pop('LLL_WEB_URL', None)
        made = subprocess.run([binary, 'invite', 'create', '--team', 'ALPHA', '--for', 'Sloan',
                               '--for', 'Maksym', '--for', 'Timothy', '--json'],
                              cwd=root, env=hosted_env, text=True, capture_output=True, timeout=30)
        assert made.returncode == 0, made.stderr
        group = json.loads(made.stdout)
        assert group['complete'] and group['pending'] == [] and group['teams'] == ['ALPHA'] and group['mode'] == 'rw'
        assert [i['name'] for i in group['invites']] == ['Sloan', 'Maksym', 'Timothy']
        assert len(set(i['code'] for i in group['invites'])) == 3
        for item in group['invites']:
            assert item['url'] == board + '/join/' + item['code']
            path = '/join/' + item['code']
            assert call(board, path)[0] == 200 and call(board, path)[0] == 200
            status, _, hdr = redeem(path, item['name'])
            assert status == 303, status
            personal = hdr['Set-Cookie'].split('lll_board=', 1)[1].split(';', 1)[0]
            cookie_headers = {'Cookie': 'lll_board=' + personal}
            assert personal not in call(board, '/me', headers=cookie_headers)[1]
            page = call(board, '/me', {}, method='POST', form=True, headers=dict(cookie_headers, Origin=board))[1]
            bot_name = 'bot-' + item['name'].lower()
            assert f'lll bot create {bot_name} --team ALPHA' in page
            assert 'already attached' in page and f'lll login --url {board} --token -' in page
            person_home = root / item['name']
            person_home.mkdir()
            person_env = {k: v for k, v in env.items() if not k.startswith('LLL_')}
            person_env.update(HOME=str(person_home), LC_ALL='C')
            signed = subprocess.run([binary, 'login', '--url', board, '--token', '-'], input=personal+'\n',
                                    cwd=person_home, env=person_env, text=True, capture_output=True, timeout=30)
            assert signed.returncode == 0, signed.stderr
            bot = subprocess.run([binary, 'bot', 'create', bot_name, '--team', 'ALPHA'],
                                 cwd=person_home, env=person_env, text=True, capture_output=True, timeout=30)
            assert bot.returncode == 0, bot.stderr
            import shlex
            exports = dict(line.removeprefix('export ').split('=', 1) for line in bot.stdout.splitlines() if line.startswith('export '))
            bot_token = shlex.split(exports['LLL_TOKEN'])[0]
            members = call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
            human = next(m for m in members if m['name'] == item['name'])
            owned_bot = next(m for m in members if m['name'] == bot_name)
            assert owned_bot['owner'] == human['id'] and owned_bot['teams'] == [alpha['id']]
            assert owned_bot['scope'] == 'teams' and owned_bot['mode'] == 'rw'
            limited = lll('issue', 'list', '--team', 'BETA', token=bot_token)
            assert limited.returncode != 0 and 'beta secret' not in limited.stdout
            assert redeem(path, item['name'] + ' Twice')[0] != 303

        reader_invite = lll('invite', 'create', '--team', 'ALPHA', '--read-only', '--for', 'Group Reader', '--json')
        assert reader_invite.returncode == 0
        reader_path = '/join/' + json.loads(reader_invite.stdout)['invites'][0]['code']
        status, _, reader_headers = redeem(reader_path, 'Group Reader')
        assert status == 303
        reader_cookie = reader_headers['Set-Cookie'].split('lll_board=', 1)[1].split(';', 1)[0]
        reader_page = call(board, '/me', {}, method='POST', form=True,
                           headers={'Cookie': 'lll_board='+reader_cookie, 'Origin': board})[1]
        assert 'lll bot create' not in reader_page and 'creating an agent needs a read-write login' in reader_page
        reader_text = lll('invite', 'create', '--team', 'ALPHA', '--read-only', '--for', 'Another Reader')
        assert reader_text.returncode == 0 and '(read-only)' in reader_text.stdout
        assert 'setting up your own agent' not in reader_text.stdout

        # The same existing credential gains only the invited team's role.
        for invited_team, invited_mode in [(beta['id'], 'rw'), (beta['id'], 'ro')]:
            status, issued, _ = call(api, '/api/lll/invites',
                                    {'teams': [invited_team], 'mode': invited_mode}, owner)
            assert status == 200, issued
            status, joined, _ = call(api, '/api/lll/invites/redeem',
                                    {'code': issued['code']}, reader_cookie)
            assert status == 200 and joined['existing'] and joined['token'] == '', joined
            status, access, _ = call(api, '/api/lll/access', token=reader_cookie)
            assert status == 200
            roles = {team['key']: team['role'] for team in access['teams']}
            assert roles == {'ALPHA': 'viewer', 'BETA': 'editor'}, roles
        for team, writable in [(alpha['id'], False), (beta['id'], True)]:
            status, body, _ = call(api, '/api/collections/issues/records',
                                  {'team': team, 'title': 'mixed invite write', 'state': 'todo'}, reader_cookie)
            assert (status == 200) == writable, body

        # A partial server failure must return the first usable link rather
        # than losing every link and encouraging a blind three-person rerun.
        import http.server
        import threading
        class PartialInvites(http.server.BaseHTTPRequestHandler):
            created = 0
            def log_message(self, *args):
                pass
            def do_GET(self):
                status, body, _ = call(api, self.path, token=owner)
                self.answer(status, body)
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                if self.path == '/api/lll/invites':
                    type(self).created += 1
                    if type(self).created == 2:
                        return self.answer(503, {'status': 503, 'message': 'simulated interruption'})
                status, body, _ = call(api, self.path, body, owner)
                self.answer(status, body)
            def answer(self, status, body):
                self.send_response(status)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())
        proxy = LocalHTTPServer(('127.0.0.1', 0), PartialInvites)
        thread = threading.Thread(target=proxy.serve_forever, daemon=True)
        thread.start()
        try:
            no_board = dict(cli, LLL_URL=f'http://127.0.0.1:{proxy.server_port}')
            no_board.pop('LLL_WEB_URL', None)
            refused = subprocess.run([binary, 'invite', 'create', '--team', 'ALPHA', '--for', 'Unsent'],
                                     cwd=root, env=no_board, text=True, capture_output=True, timeout=30)
            assert refused.returncode != 0 and PartialInvites.created == 0
            assert '/join/' not in refused.stdout and 'LLL_WEB_URL' in refused.stderr
            for machine in (True, False):
                PartialInvites.created = 0
                interrupted = subprocess.run([binary, 'invite', 'create', '--team', 'ALPHA', '--for', 'First',
                                              '--for', 'Second', '--for', 'Third', *(['--json'] if machine else [])],
                                             cwd=root, env=dict(cli, LLL_URL=f'http://127.0.0.1:{proxy.server_port}'),
                                             text=True, capture_output=True, timeout=30)
                assert interrupted.returncode != 0 and PartialInvites.created == 2
                if machine:
                    partial = json.loads(interrupted.stdout)
                    assert not partial['complete'] and partial['pending'] == ['Second', 'Third']
                    kept = partial['invites'][0]['url']
                else:
                    assert interrupted.stdout.count(board + '/join/') == 1
                    assert 'No link returned for: Second, Third' in interrupted.stdout
                    import re
                    kept = re.search(r'http://[^ ]+/join/[A-Za-z0-9_-]+', interrupted.stdout)[0]
                assert redeem(kept[len(board):], 'Partial ' + str(machine))[0] == 303
        finally:
            proxy.shutdown()
            proxy.server_close()
            thread.join(timeout=5)
        # Cancellation is authorized like creation, hides the credential, and kills the link.
        before = {row['id'] for row in json.loads(lll('invite', 'list', '--json').stdout)}
        cancel_path = invite('--team', 'ALPHA', '--ro')
        listing = lll('invite', 'list', '--json')
        assert listing.returncode == 0, listing.stderr
        rows = [row for row in json.loads(listing.stdout) if row['id'] not in before]
        assert len(rows) == 1 and rows[0]['creator'] == 'owner' and rows[0]['teams'] == ['ALPHA'], rows
        assert rows[0]['mode'] == 'ro' and rows[0]['expires'] and 'code' not in rows[0]
        cancel_id = rows[0]['id']
        guest = member('cancel-guest', scope='teams', mode='rw', teams=[alpha['id']])
        assert call(api, '/api/lll/invites', token=guest)[0] == 403
        assert call(api, f'/api/lll/invites/{cancel_id}/cancel', {}, guest)[0] == 403
        cancelled = lll('invite', 'cancel', cancel_id)
        assert cancelled.returncode == 0, cancelled.stderr
        repeated = lll('invite', 'cancel', cancel_id, '--json')
        assert repeated.returncode == 0 and json.loads(repeated.stdout) == {'id': cancel_id, 'cancelled': True}, repeated.stderr
        assert cancel_id not in {row['id'] for row in json.loads(lll('invite', 'list', '--json').stdout)}
        status, body, _ = redeem(cancel_path, 'Cancelled Guest')
        assert status == 410 and 'cancelled' in body, (status, body)

        from browser_session import new_session, open_session, require_result, require_browser
        if require_browser('invites browser check'):
            evidence = Path(os.environ.get('LLL_INVITE_EVIDENCE', str(root / 'browser-evidence')))
            evidence.mkdir(parents=True, exist_ok=True)
            path = invite('--team', 'ALPHA')
            session = new_session()
            try:
                open_session(session, board + path)
                driver = (Path(__file__).parent / 'browser_invite_setup.js').read_text()
                driver = driver.replace('__WEB__', board).replace('__EVIDENCE__', str(evidence))
                driver = driver.replace('__EXISTING_INVITE__', invite('--team', 'BETA'))
                driven = subprocess.run(['playwright-cli', '-s=' + session, 'run-code', driver],
                                        text=True, capture_output=True, timeout=90)
                require_result(driven, 'invite setup browser passed', board)
            finally:
                subprocess.run(['playwright-cli', '-s=' + session, 'close'], capture_output=True, timeout=20)
            manager = member('invite-manager', scope='teams', mode='ro', workspace_role='admin')
            before = {row['id'] for row in json.loads(lll('invite', 'list', '--json').stdout)}
            browser_path = invite('--team', 'BETA')
            browser_id, = [row['id'] for row in json.loads(lll('invite', 'list', '--json').stdout) if row['id'] not in before]
            session = new_session()
            try:
                open_session(session, board)
                fixture = json.dumps({'board': board, 'token': manager, 'id': browser_id})
                driver = """async page => {
                  const fixture = FIXTURE;
                  await page.context().addCookies([{name:'lll_board',value:fixture.token,url:fixture.board}]);
                  await page.goto(fixture.board+'/permissions');
                  const form = page.locator('form[action="/permissions/invites/cancel"]').filter({has:page.locator('input[value="'+fixture.id+'"]')});
                  await form.getByRole('button', {name:'Cancel invite'}).click();
                  await form.waitFor({state:'detached'});
                  return 'invite cancelled from Permissions';
                }""".replace('FIXTURE', fixture)
                driven = subprocess.run(['playwright-cli', '-s='+session, 'run-code', driver], text=True, capture_output=True, timeout=90)
                require_result(driven, 'invite cancelled from Permissions', board)
            finally:
                subprocess.run(['playwright-cli', '-s='+session, 'close'], capture_output=True, timeout=20)
            assert redeem(browser_path, 'Browser Cancelled')[0] == 410
        existing = member('ExistingPerson', scope='teams', teams=[alpha['id']], mode='rw')
        old_members = call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
        existing_id = next(m['id'] for m in old_members if m['name'] == 'ExistingPerson')
        add_team = invite('--team', 'BETA')
        code_value = add_team.rsplit('/', 1)[1]
        assert call(api, '/api/lll/invites/redeem', {'code': code_value}, token=ownedp_tok)[0] == 403
        assert call(api, '/api/lll/invites/redeem', {'code': code_value, 'member': existing_id}, token='invalid-token')[0] == 401

        status, page, _ = call(board, add_team, headers={'Cookie': 'lll_board='+existing})
        assert status == 200 and 'Accept this invitation as <strong>ExistingPerson</strong>' in page
        assert "name='name'" not in page
        status, _, headers = redeem(add_team, 'must not rename', {'Cookie': 'lll_board='+existing, 'Origin': board})
        assert status == 303 and headers['Location'] == '/t/BETA/' and 'Set-Cookie' not in headers
        after_members = call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
        assert len(after_members) == len(old_members)
        kept = next(m for m in after_members if m['id'] == existing_id)
        assert kept['name'] == 'ExistingPerson' and set(kept['teams']) == {alpha['id'], beta['id']}
        assert call(board, '/t/BETA/', headers={'Cookie': 'lll_board='+existing})[0] == 200
        assert lll('issue', 'list', '--team', 'BETA', token=existing).returncode == 0
        assert redeem(add_team, '', {'Cookie': 'lll_board='+existing, 'Origin': board})[0] == 410
        print('invites: existing identity gains invited team; old token and teams preserved; no duplicate account')
        print('invites: group output, stale URL, single use, human CLI login and scoped owned agents passed')
    finally:
        child.terminate()
        child.wait(timeout=10)
