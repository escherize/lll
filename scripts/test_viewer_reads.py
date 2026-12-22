#!/usr/bin/env python3
"""LLL-658: the board reads as its viewer.

- A KEY.MAC team link reads as its team's link viewer: its pages, search and
  live stream carry ALPHA and never BETA, though the board's own member sees
  both. The reader's token stays on the server.
- /api/lll/link-token answers only a caller that sees every team.
- One page load asks /api/lll/access once (PocketBase's request log).
- A member viewer's live issue fragment names the viewer as claim actor."""
import hashlib
import hmac
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from board_startup import wait_for_endpoints

binary = str(Path(sys.argv[1]).resolve())
BOARD_TOKEN = 'local-viewer-reads-board'
HIDDEN = ['BETA', 'Bravo Hidden Team', 'zebra']


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


raw = urllib.request.build_opener(NoRedirect)


def call(base, path, body=None, token='', method=None, headers=None):
    hdrs = dict(headers or {})
    data = None
    if body is not None:
        hdrs['Content-Type'] = 'application/json'
        data = json.dumps(body).encode()
    if token:
        hdrs['Authorization'] = 'Bearer ' + token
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


with tempfile.TemporaryDirectory(prefix='lll-658-') as directory:
    root = Path(directory)
    (root / 'home').mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(root / 'home'), LLL_URL=f'http://127.0.0.1:{port()}', LLL_TEAM='ALPHA',
               LLL_BIND='127.0.0.1', USER='board-owner', LLL_ADMIN_EMAIL='reads@example.invalid',
               LLL_ADMIN_PASSWORD='local-viewer-reads-password', LLL_BOARD_TOKEN=BOARD_TOKEN)
    log = root / 'up.log'
    streams = []
    with log.open('w') as output:
        child = subprocess.Popen([binary, 'up', '--no-open', '--port', str(port()), '--pb-dir', str(root / 'data')],
                                 cwd=root, env=env, stdout=output, stderr=subprocess.STDOUT)
    try:
        endpoint = wait_for_endpoints(log)
        api, board = endpoint['db_url'], endpoint['board_url']
        su = call(api, '/api/collections/_superusers/auth-with-password',
                  {'identity': env['LLL_ADMIN_EMAIL'], 'password': env['LLL_ADMIN_PASSWORD']})[1]['token']
        alpha = next(t for t in call(api, '/api/collections/teams/records', token=su)[1]['items'] if t['key'] == 'ALPHA')
        beta = call(api, '/api/collections/teams/records', {'key': 'BETA', 'name': 'Bravo Hidden Team'}, su)[1]
        ia = call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'alpha work', 'state': 'todo'}, su)[1]
        ib = call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'zebra hidden plan', 'state': 'todo'}, su)[1]

        def member(name, **access):
            body = {'name': name, 'email': f'{name}@example.test', 'password': 'pw12345678',
                    'passwordConfirm': 'pw12345678', 'kind': 'person', **access}
            code, rec, _ = call(api, '/api/collections/members/records', body, su)
            assert code == 200, rec
            return rec, call(api, f"/api/collections/members/impersonate/{rec['id']}", {'duration': 3600}, su)[1]['token']

        guest, guest_tok = member('alpha-guest', scope='teams', teams=[alpha['id']], mode='rw')
        _, readonly_tok = member('alpha-reader', scope='teams', teams=[alpha['id']], mode='ro')
        link = 'ALPHA.' + hmac.new(BOARD_TOKEN.encode(), b'ALPHA', hashlib.sha256).hexdigest()
        # LLL-837: an open ask on ALPHA-1, for the answer-form checks below.
        code, ask, _ = call(api, f"/api/lll/issues/{ia['id']}/asks", {'question': 'who may answer this'}, su)
        assert code == 200, ask

        def page(path, tok):
            return call(board, path, headers={'Cookie': 'lll_board=' + tok})

        # --- a team link reads as its team's link viewer ---
        for path in ['/t/ALPHA/', '/t/ALPHA/?raw', '/t/ALPHA/attention', '/t/ALPHA/attention?raw',
                     '/t/ALPHA/issues', '/t/ALPHA/issue/ALPHA-1',
                     '/t/ALPHA/issue/ALPHA-1?raw', '/t/ALPHA/search?q=alpha&raw', '/t/ALPHA/docs?raw']:
            code, body, headers = page(path, link)
            assert code == 200 and ('alpha work' in body or path.endswith('docs?raw')), (path, code)
            for marker in HIDDEN:
                assert marker not in body, f'link {path} leaked {marker!r}'
            # The link viewer's PocketBase token never reaches the browser.
            assert 'eyJ' not in body and 'eyJ' not in str(headers), f'link {path} carries a token'
        for path in ['/t/BETA/', '/t/BETA', '/t/BETA/attention', '/t/ALPHA/issue/BETA-1', '/issue/BETA-1',
                     '/events?team=BETA', '/events?page=attention&team=BETA', '/events?page=attention&team=beta',
                     '/events?page=issue&key=BETA-1', '/events?team=beta', '/t/BETA/search?q=zebra']:
            assert page(path, link)[0] == 404, path
        assert 'zebra' in page('/t/BETA/', BOARD_TOKEN)[1], 'control: the board token sees BETA'

        # --- the link's live stream: ALPHA arrives, BETA never does ---
        out = root / 'link.sse'
        streams.append(subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={link}', board + '/events?team=ALPHA'],
                                        stdout=out.open('w'), stderr=subprocess.DEVNULL, start_new_session=True))
        # LLL-741: URL spelling must not change initial or live delivery.
        case_streams = []
        for label, credential, spelling in [('full-upper', BOARD_TOKEN, 'ALPHA'),
                                             ('full-mixed', BOARD_TOKEN, 'aLpHa'),
                                             ('link-mixed', link, 'aLpHa')]:
            capture = root / (label + '.sse')
            case_streams.append(capture)
            streams.append(subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={credential}',
                                             board + '/events?team=' + spelling],
                                            stdout=capture.open('w'), stderr=subprocess.DEVNULL, start_new_session=True))
        gout = root / 'guest-issue.sse'
        streams.append(subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={guest_tok}',
                                         board + '/events?page=issue&key=ALPHA-1'],
                                        stdout=gout.open('w'), stderr=subprocess.DEVNULL, start_new_session=True))

        rout = root / 'readonly-issue.sse'
        streams.append(subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={readonly_tok}',
                                         board + '/events?page=issue&key=ALPHA-1'],
                                        stdout=rout.open('w'), stderr=subprocess.DEVNULL, start_new_session=True))
        gatt = root / 'guest-attention.sse'
        streams.append(subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={guest_tok}',
                                         board + '/events?page=attention&team=ALPHA'],
                                        stdout=gatt.open('w'), stderr=subprocess.DEVNULL, start_new_session=True))
        ratt = root / 'readonly-attention.sse'
        streams.append(subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={readonly_tok}',
                                         board + '/events?page=attention&team=ALPHA'],
                                        stdout=ratt.open('w'), stderr=subprocess.DEVNULL, start_new_session=True))

        def wait_for(path, needle):
            deadline = time.monotonic() + 15
            while needle not in path.read_text() and time.monotonic() < deadline:
                time.sleep(.1)
            assert needle in path.read_text(), f'{path.name}: never saw {needle!r}'

        wait_for(out, 'alpha work')
        for capture in case_streams:
            wait_for(capture, 'alpha work')
        wait_for(gout, 'alpha work')
        wait_for(rout, 'alpha work')
        wait_for(gatt, 'alpha work')
        wait_for(ratt, 'alpha work')
        call(api, f"/api/collections/issues/records/{ib['id']}", {'title': 'zebra moved'}, su, 'PATCH')
        call(api, f"/api/collections/issues/records/{ia['id']}", {'title': 'alpha moved'}, su, 'PATCH')
        wait_for(out, 'alpha moved')
        for capture in case_streams:
            wait_for(capture, 'alpha moved')
        wait_for(gout, 'alpha moved')
        wait_for(rout, 'alpha moved')
        wait_for(gatt, 'alpha moved')
        wait_for(ratt, 'alpha moved')
        time.sleep(.5)
        for capture in (out, gatt, ratt):
            text = capture.read_text()
            for marker in HIDDEN:
                assert marker not in text, f'{capture.name} leaked {marker!r}'
        # Read as the guest, the live detail offers the guest's own claim.
        live_detail = gout.read_text().rsplit('id="issue-detail"', 1)[-1]
        assert 'alpha moved' in live_detail, 'latest detail did not contain the update'
        assert 'Claim as alpha-guest' in live_detail, 'live issue fragment does not name the viewer'

        # LLL-627: read-only viewers must stay read-only after a live update.
        readonly_fragments = rout.read_text()
        assert 'id="claim-form"' not in readonly_fragments, 'live update restored a read-only claim form'
        assert 'Claim as ' not in readonly_fragments, 'live update offered a read-only claim'

        # LLL-837: everyone who reads the issue sees the open ask; only a
        # viewer who can write the team gets the form that answers it, on the
        # page and in a live update, and the read-only POST is refused.
        for who, tok in [('read-only member', readonly_tok), ('team link', link)]:
            for path in ['/t/ALPHA/issue/ALPHA-1', '/t/ALPHA/attention']:
                code, body, _ = page(path, tok)
                assert code == 200 and 'who may answer this' in body, f'{who} does not see the ask on {path}'
                assert 'answer-form-' not in body and 'name="answer"' not in body, f'{who} is shown the answer form on {path}'
        for path in ['/t/ALPHA/issue/ALPHA-1', '/t/ALPHA/attention']:
            code, body, _ = page(path, guest_tok)
            assert 'who may answer this' in body and f'id="answer-form-{ask["id"]}"' in body, f'a writer has no answer form on {path}'
        assert 'who may answer this' in readonly_fragments, 'the read-only live update lost the ask'
        assert 'answer-form-' not in readonly_fragments, 'live update offered a read-only answer form'
        assert f'id="answer-form-{ask["id"]}"' in live_detail, 'live update lost the writer\'s answer form'
        live_att_guest = gatt.read_text().rsplit('id="attention-content"', 1)[-1]
        live_att_ro = ratt.read_text().rsplit('id="attention-content"', 1)[-1]
        assert 'who may answer this' in live_att_ro and 'answer-form-' not in live_att_ro, 'attention stream offered read-only answer form'
        assert f'id="answer-form-{ask["id"]}"' in live_att_guest, 'attention stream lost writer answer form'
        def answer_as(tok, text):
            post = urllib.request.Request(board + '/answer', data=f"key=ALPHA-1&ask={ask['id']}&answer={text}".encode(), method='POST',
                                          headers={'Cookie': 'lll_board=' + tok, 'Origin': board,
                                                   'Content-Type': 'application/x-www-form-urlencoded'})
            try:
                return urllib.request.urlopen(post, timeout=15).read().decode()
            except urllib.error.HTTPError as e:
                return e.read().decode()

        assert 'read-only' in answer_as(readonly_tok, 'no'), 'a read-only answer was not refused as read-only'
        assert call(api, f"/api/collections/asks/records/{ask['id']}", token=su)[1]['status'] == 'open', 'a read-only viewer answered'
        # The form a team-scoped writer is shown works for it.
        answer_as(guest_tok, 'guest-answer')
        stored = call(api, f"/api/collections/asks/records/{ask['id']}", token=su)[1]
        assert stored['status'] == 'answered' and stored['answer'] == 'guest-answer' and stored['answered_by'] == guest['id'], stored

        # LLL-437: evidence follows the issue's team. A team writer records it
        # and is the member stored, whatever the body says; a read-only member
        # reads it and cannot write; a member outside the team does neither.
        code, entry, _ = call(api, f"/api/lll/issues/{ia['id']}/evidence",
                              {'command': 'make test', 'exit_code': 0, 'member': 'forged000000000'}, guest_tok)
        assert code == 200 and entry['member'] == guest['id'], (code, entry)
        code, answer, _ = call(api, f"/api/lll/issues/{ia['id']}/evidence", {'command': 'make test', 'exit_code': 0}, readonly_tok)
        assert code == 403, ('a read-only member recorded evidence', code, answer)
        code, hidden_entry, _ = call(api, f"/api/lll/issues/{ib['id']}/evidence", {'command': 'true', 'exit_code': 0}, su)
        assert code == 200 and hidden_entry['member'] == '', (code, hidden_entry)
        code, answer, _ = call(api, f"/api/lll/issues/{ib['id']}/evidence", {'command': 'true', 'exit_code': 0}, guest_tok)
        assert code == 404, ('a member outside the team recorded evidence', code, answer)
        for who, tok in [('team writer', guest_tok), ('read-only member', readonly_tok)]:
            seen = [e['id'] for e in call(api, '/api/collections/evidence/records', token=tok)[1]['items']]
            assert seen == [entry['id']], f'{who} reads evidence {seen}'
        assert call(api, f"/api/collections/evidence/records/{hidden_entry['id']}", token=guest_tok)[0] == 404, 'evidence leaked across teams'

        # An artifact is read under the same rule as its record: the file
        # token of a member outside the team does not open it.
        def with_artifact(issue_id):
            body = ('--b437\r\nContent-Disposition: form-data; name="command"\r\n\r\nmake test\r\n'
                    '--b437\r\nContent-Disposition: form-data; name="exit_code"\r\n\r\n0\r\n'
                    '--b437\r\nContent-Disposition: form-data; name="artifact"; filename="out.log"\r\n'
                    'Content-Type: text/plain\r\n\r\nsecret-output\r\n--b437--\r\n').encode()
            post = urllib.request.Request(f'{api}/api/lll/issues/{issue_id}/evidence', data=body, method='POST',
                                          headers={'Content-Type': 'multipart/form-data; boundary=b437', 'Authorization': 'Bearer ' + su})
            return json.loads(urllib.request.urlopen(post, timeout=15).read())

        def artifact(entry, tok):
            file_token = call(api, '/api/files/token', {}, tok)[1]['token']
            code, body, _ = call(api, f"/api/files/evidence/{entry['id']}/{entry['artifact']}?token={file_token}")
            return code, body

        seen_file, hidden_file = with_artifact(ia['id']), with_artifact(ib['id'])
        assert seen_file['artifact'] and hidden_file['artifact'], (seen_file, hidden_file)
        for who, tok in [('team writer', guest_tok), ('read-only member', readonly_tok)]:
            assert artifact(seen_file, tok) == (200, 'secret-output'), f'{who} cannot read its team\'s artifact'
            code, body = artifact(hidden_file, tok)
            assert code == 404 and 'secret-output' not in str(body), f'{who} read another team\'s artifact: {code}'
        assert call(api, f"/api/files/evidence/{seen_file['id']}/{seen_file['artifact']}")[0] == 404, 'an artifact is readable without a token'

        # --- only a caller that sees every team gets a link reader ---
        assert call(api, '/api/lll/link-token', {'team': 'ALPHA'}, guest_tok)[0] == 403, 'a scoped member got a link token'
        assert call(api, '/api/lll/link-token', {'team': 'ALPHA'})[0] in (401, 403), 'anonymous got a link token'
        code, minted, _ = call(api, '/api/lll/link-token', {'team': 'ALPHA'}, su)
        assert code == 200 and minted['token'], minted
        assert call(api, '/api/lll/link-token', {'team': 'NOPE'}, su)[0] == 404
        # The reader reads ALPHA and nothing of BETA, and writes nothing.
        reader = minted['token']
        teams = call(api, '/api/collections/teams/records', token=reader)[1]['items']
        assert [t['key'] for t in teams] == ['ALPHA'], teams
        assert call(api, f"/api/collections/issues/records/{ib['id']}", token=reader)[0] == 404
        assert call(api, f"/api/collections/issues/records/{ia['id']}", {'title': 'x'}, reader, 'PATCH')[0] in (403, 404)
        # The roster guards hold it like a read-only guest (review F1): no
        # hidden team id on a visible member, and no relation probe.
        both, _ = member('both-teams', scope='teams', teams=[alpha['id'], beta['id']], mode='rw')
        seen = call(api, '/api/collections/members/records?perPage=200', token=reader)[1]['items']
        assert next(m for m in seen if m['id'] == both['id'])['teams'] == [alpha['id']], 'link reader saw a hidden team id'
        probe = urllib.parse.quote("teams.key ~ 'BE%'")
        assert call(api, f'/api/collections/members/records?filter={probe}', token=reader)[0] == 403, 'link reader may probe'
        assert call(api, '/api/collections/link_viewers/auth-with-password',
                    {'identity': f"{alpha['id']}@links.invalid", 'password': 'x'})[0] >= 400

        # A member who takes a team's id for a bot cannot break the team's
        # links (review N1): the reader's id is its own.
        gamma = call(api, '/api/collections/teams/records', {'key': 'GAMMA', 'name': 'Gamma'}, su)[1]
        gamma_rec, gamma_tok = member('gamma-writer', scope='teams', teams=[gamma['id']], mode='rw')
        squat = {'id': gamma['id'], 'name': 'bot-squat', 'email': 'bot-squat@example.test', 'password': 'pw12345678',
                 'passwordConfirm': 'pw12345678', 'kind': 'bot', 'owner': gamma_rec['id']}
        assert call(api, '/api/collections/members/records', squat, gamma_tok)[0] == 200, 'control: the bot took the team id'
        code, minted, _ = call(api, '/api/lll/link-token', {'team': 'GAMMA'}, su)
        assert code == 200 and minted['token'], (code, minted)

        # --- one access check per page load ---
        # Other pages and SSE viewers are outside this measurement. Use a
        # fresh identity for this one page and enable its id in this fixture's
        # request logs, rather than attributing every board request to it.
        settings = call(api, '/api/settings', token=su)[1]['logs']
        settings['logAuthId'] = True
        assert call(api, '/api/settings', {'logs': settings}, su, 'PATCH')[0] == 200
        probe, probe_tok = member('access-count-probe', scope='teams', teams=[alpha['id']], mode='rw')

        def access_calls(member_id):
            q = urllib.parse.quote(f"data.url='/api/lll/access' && data.authId='{member_id}'")
            code, body, _ = call(api, f'/api/logs?perPage=1&filter={q}', token=su)
            assert code == 200, body
            return body['totalItems']

        assert access_calls(probe['id']) == 0
        assert page('/t/GAMMA/', gamma_tok)[0] == 200  # unrelated viewer activity
        assert page('/t/ALPHA/issue/ALPHA-1', probe_tok)[0] == 200
        deadline = time.monotonic() + 12
        while (access_calls(probe['id']) == 0 or access_calls(gamma_rec['id']) == 0) and time.monotonic() < deadline:
            time.sleep(.2)
        # PocketBase flushes request logs every three seconds. Include a full
        # further flush to observe a second access queued after the first
        # one's batch; no other page or stream uses this identity.
        time.sleep(3.2)
        count = access_calls(probe['id'])
        assert count == 1, f'one issue page asked /api/lll/access {count} times'
        assert access_calls(gamma_rec['id']) == 1, 'unrelated viewer activity was not observed'
    finally:
        for proc in streams:
            proc.terminate()
        child.terminate()
        try:
            child.wait(timeout=20)
        except subprocess.TimeoutExpired:
            child.kill()
print('viewer reads: ok')
