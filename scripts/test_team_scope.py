#!/usr/bin/env python3
"""A member invited with --team sees only that team: over the API (collection
rules and the custom /api/lll routes) and on the board (the scoped link)."""
from allowed_login import confirm_admin
import json
import os
from pathlib import Path
import re
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from board_startup import wait_for_endpoints

binary = str(Path(sys.argv[1]).resolve())


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


raw = urllib.request.build_opener(NoRedirect)


def call(base, path, body=None, token='', method=None, headers=None):
    """(status, parsed-or-text body, response headers). Never raises on HTTP errors."""
    hdrs = {'Content-Type': 'application/json', **(headers or {})}
    if token:
        hdrs['Authorization'] = 'Bearer ' + token
    req = urllib.request.Request(base + path, method=method, headers=hdrs,
                                 data=None if body is None else json.dumps(body).encode())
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


def member_names_su(api, su):
    return {m['name'] for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']}


with tempfile.TemporaryDirectory(prefix='lll-team-scope-') as directory:
    root = Path(directory)
    home = root / 'home'
    home.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(home), LLL_URL=f'http://127.0.0.1:{port()}', LLL_TEAM='ALPHA',
               LLL_BIND='127.0.0.1', USER='scope-owner', LLL_ADMIN_EMAIL='scope@example.invalid',
               LLL_ADMIN_PASSWORD='local-team-scope-password', LLL_BOARD_TOKEN='local-team-scope-board')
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
        _, ia, _ = call(api, '/api/collections/issues/records',
                        {'team': alpha['id'], 'title': 'alpha work', 'state': 'todo'}, su)
        _, ib, _ = call(api, '/api/collections/issues/records',
                        {'team': beta['id'], 'title': 'beta secret', 'state': 'todo'}, su,
                        headers={'Idempotency-Key': 'beta-once'})
        call(api, '/api/collections/comments/records', {'issue': ib['id'], 'body': 'beta comment'}, su)

        # The invite: one command, scoped to ALPHA, printing a scoped board link.
        cli = dict(env, LLL_URL=api, LLL_WEB_URL=board, LC_ALL='C')
        out = subprocess.run([binary, 'member', 'invite', 'guest', '--email', 'guest@example.test', '--team', 'alpha'],
                             cwd=root, env=cli, text=True, capture_output=True, timeout=30)
        assert out.returncode == 0, out.stdout + out.stderr
        # Status on stderr, the handoff alone on stdout (fleet case 11), so
        # '> handoff.txt' captures exactly what to send.
        assert ': read-write, team ALPHA' in out.stderr, out.stderr
        assert 'invited' not in out.stdout and 'temporary password' in out.stdout, out.stdout
        password = re.search(r'temporary password: (\S+)', out.stdout).group(1)
        link = re.search(r'view-only web board for ALPHA \(.*?\): (\S+)', out.stdout).group(1)
        assert link.startswith(board + '/t/ALPHA/?board_token=ALPHA.'), link
        assert env['LLL_BOARD_TOKEN'] not in link, 'scoped link leaked the full board token'

        _, auth, _ = call(api, '/api/collections/members/auth-with-password',
                          {'identity': 'guest@example.test', 'password': password})
        tok, me = auth['token'], auth['record']['id']
        assert auth['record']['teams'] == [alpha['id']], auth['record']
        assert (auth['record']['scope'], auth['record']['mode']) == ('teams', 'rw'), auth['record']

        def status(path, body=None, method=None, headers=None):
            return call(api, path, body, tok, method, headers)[0]

        def items(path):
            return call(api, path, token=tok)[1]['items']

        # Reads stay inside ALPHA.
        assert [t['key'] for t in items('/api/collections/teams/records')] == ['ALPHA']
        assert [i['title'] for i in items('/api/collections/issues/records')] == ['alpha work']
        assert items('/api/collections/comments/records') == []
        assert status(f"/api/collections/issues/records/{ib['id']}") == 404
        # Writes cannot reach or move into BETA.
        assert status('/api/collections/issues/records', {'team': beta['id'], 'title': 'x', 'state': 'todo'}) == 400
        assert status('/api/collections/issues/records', {'team': alpha['id'], 'title': 'ok', 'state': 'todo'}) == 200
        assert status(f"/api/collections/issues/records/{ia['id']}", {'team': beta['id']}, 'PATCH') == 404
        assert status(f"/api/collections/issues/records/{ia['id']}", {'title': 'alpha edited'}, 'PATCH') == 200
        assert status('/api/collections/comments/records', {'issue': ib['id'], 'body': 'x'}) == 400
        # A replayed Idempotency-Key must not hand back BETA's issue.
        replay = call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'beta secret', 'state': 'todo'},
                      tok, headers={'Idempotency-Key': 'beta-once'})
        assert replay[0] == 400 and 'beta secret' not in json.dumps(replay[1]), replay
        # No widening its own scope, no minting members or teams.
        assert status(f'/api/collections/members/records/{me}', {'teams': []}, 'PATCH') == 404
        assert status(f'/api/collections/members/records/{me}', {'scope': 'all'}, 'PATCH') == 404
        assert status(f'/api/collections/members/records/{me}', {'mode': 'rw'}, 'PATCH') == 404
        assert status(f'/api/collections/members/records/{me}', {'name': 'guest2'}, 'PATCH') == 200
        assert status('/api/collections/members/records', {'name': 'evil', 'email': 'e@example.test', 'password': 'pw12345678',
                                                           'passwordConfirm': 'pw12345678', 'kind': 'person'}) == 400
        # LLL-800: team management answers with a 403 that names the reason,
        # not the rule's bare 400 or 404, and identically for a visible team,
        # a hidden one and an id that does not exist.
        for path, body, method in [
            ('/api/collections/teams/records', {'key': 'ZETA', 'name': 'z'}, None),
            (f"/api/collections/teams/records/{alpha['id']}", {'name': 'renamed'}, 'PATCH'),
            (f"/api/collections/teams/records/{alpha['id']}", {'archived': True}, 'PATCH'),
            (f"/api/collections/teams/records/{beta['id']}", {'name': 'renamed'}, 'PATCH'),
            ('/api/collections/teams/records/nosuchteam00000', {'name': 'renamed'}, 'PATCH'),
            (f"/api/collections/teams/records/{alpha['id']}", None, 'DELETE'),
            (f"/api/collections/teams/records/{beta['id']}", None, 'DELETE'),
        ]:
            refused = call(api, path, body, tok, method)
            assert refused[0] == 403 and 'Team management refused' in refused[1]['message'] \
                and 'workspace Admin' in refused[1]['message'], (path, method, refused[:2])
        after = {t['key']: (t['name'], t.get('archived')) for t in call(api, '/api/collections/teams/records', token=su)[1]['items']}
        assert after == {'ALPHA': (alpha['name'], alpha.get('archived')), 'BETA': ('Beta', beta.get('archived'))}, after
        refused_cli = subprocess.run([binary, 'team', 'archive', 'ALPHA'], cwd=root, text=True, capture_output=True, timeout=30,
                                     env=dict({k: v for k, v in cli.items() if not k.startswith('LLL_ADMIN')}, LLL_TOKEN=tok))
        assert refused_cli.returncode == 4 and 'Team management refused' in refused_cli.stderr, \
            (refused_cli.returncode, refused_cli.stderr)
        # The custom routes read through the app, past the rules; they check too.
        assert status(f"/api/lll/issues/{ib['id']}/claim", {}) == 404
        # LLL-521: an agent label is coordination, not a way past scope.
        assert status(f"/api/lll/issues/{ib['id']}/claim", {'agent': 'wt-a'}) == 404, 'a labelled claim skips the scope check'
        assert status(f"/api/lll/issues/{ib['id']}/refs", {'ref': 'https://example.test/pr/1'}) == 404
        assert status(f"/api/lll/issues/{ia['id']}/claim", {}) == 200
        assert status(f"/api/lll/issues/{ib['id']}/renew", {'claim_id': 'x'}) == 404, 'renew skips the scope check'
        assert status(f"/api/lll/issues/{ib['id']}/renew", {'claim_id': 'x', 'agent': 'wt-a'}) == 404, \
            'a labelled renew skips the scope check'
        # Claims leave only through /release (LLL-512): this migration runs
        # after claim_delete_admin and must not reopen direct DELETE.
        _, held, _ = call(api, '/api/collections/claims/records', token=tok)
        assert held['items'], held
        claim_path = f"/api/collections/claims/records/{held['items'][0]['id']}"
        assert status(claim_path, method='DELETE') == 403
        assert status(claim_path) == 200, 'the refused DELETE removed the claim'

        def member_login(name):
            _, a, _ = call(api, '/api/collections/members/auth-with-password',
                           {'identity': f'{name}@example.test', 'password': 'pw12345678'})
            return a['record'], a['token']

        def member(name, **access):
            body = {'name': name, 'email': f'{name}@example.test', 'password': 'pw12345678',
                    'passwordConfirm': 'pw12345678', 'kind': 'person', **access}
            code, rec, _ = call(api, '/api/collections/members/records', body, su)
            assert code == 200, rec
            _, a, _ = call(api, '/api/collections/members/auth-with-password',
                           {'identity': body['email'], 'password': body['password']})
            return rec, a['token']

        # Created with no scope or mode: the creator's, never blank.
        plain, _ = member('plain')
        assert (plain['scope'], plain['mode']) == ('all', 'rw'), plain
        # A bot must not mint an ownerless person to escape its owner's cap.
        person_owner, person_owner_token = member('person-owner')
        for actor_name, kind, owner in [('bot-owned-actor', 'bot', person_owner['id']),
                                         ('bot-ownerless-actor', 'bot', ''),
                                         ('owned-person-actor', 'person', person_owner['id'])]:
            code, actor, _ = call(api, '/api/collections/members/records', {
                'name': actor_name, 'kind': kind, 'owner': owner,
                'email': actor_name + '@example.test', 'password': 'pw12345678',
                'passwordConfirm': 'pw12345678', 'scope': 'all', 'mode': 'rw'}, su)
            assert code == 200, actor
            code, minted, _ = call(api, '/api/collections/members/impersonate/' + actor['id'], {'duration': 3600}, su)
            assert code == 200, minted
            actor_token = minted['token']
            for index, new_owner in enumerate(('', person_owner['id'])):
                escaped = call(api, '/api/collections/members/records', {
                    'name': f'escape-{actor_name}-{index}', 'kind': 'person',
                    'email': f'escape-{actor_name}-{index}@example.test',
                    'password': 'pw12345678', 'passwordConfirm': 'pw12345678',
                    'owner': new_owner, 'scope': 'all', 'mode': 'rw'}, actor_token)
                assert escaped[0] == 400, ('bot created a person outside its lifetime', escaped[:2])
        # A person retains the ordinary person-provisioning path.
        allowed = call(api, '/api/collections/members/records', {
            'name': 'human-created-person', 'kind': 'person',
            'email': 'human-created-person@example.test',
            'password': 'pw12345678', 'passwordConfirm': 'pw12345678'}, person_owner_token)
        assert allowed[0] == 200, allowed[:2]
        # Read-only: sees ALPHA, writes nothing, custom routes included.
        ro_rec, ro = member('reader', scope='teams', teams=[alpha['id']], mode='ro')
        assert {i['title'] for i in call(api, '/api/collections/issues/records', token=ro)[1]['items']} == \
            {'alpha edited', 'ok'}, 'ro member cannot read its team'
        # Refusals name the reason (fleet case 02). The answer is the same for
        # a BETA row and for an id that does not exist, so it reveals nothing.
        for code_body in [call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'n', 'state': 'todo'}, ro),
                          call(api, f"/api/collections/issues/records/{ia['id']}", {'title': 'n'}, ro, 'PATCH'),
                          call(api, f"/api/collections/issues/records/{ia['id']}", token=ro, method='DELETE'),
                          call(api, '/api/collections/comments/records', {'issue': ia['id'], 'body': 'n'}, ro)]:
            assert code_body[0] == 403 and 'read-only access: reader' in code_body[1]['message'].lower(), code_body[:2]
        for target in [ib['id'], 'nosuchrecord123']:
            assert call(api, f"/api/collections/issues/records/{target}", {'title': 'n'}, ro, 'PATCH')[0] == 403
            assert call(api, f"/api/collections/issues/records/{target}", token=ro, method='DELETE')[0] == 403
        assert call(api, f"/api/collections/members/records/{ro_rec['id']}", {'name': 'reader2'}, ro, 'PATCH')[0] == 200, \
            'ro may still edit its own profile'
        # LLL-661: a webhook secret is write-only. The rw guest sets one; no
        # read, expansion, filter or sort returns or tests it, and the guest
        # cannot repoint the URL to have the secret delivered to itself.
        code, hook, _ = call(api, '/api/collections/webhooks/records',
                             {'team': alpha['id'], 'url': 'https://example.test/w', 'secret': 'wh-secret-661',
                              'creator': ro_rec['id']}, tok)
        assert code == 200 and hook['creator'] == me and hook['secret_set'] is True and 'secret' not in hook, hook
        for path in ['/api/collections/webhooks/records', f"/api/collections/webhooks/records/{hook['id']}",
                     '/api/collections/teams/records?expand=webhooks_via_team']:
            for viewer in (ro, su):
                code, body, _ = call(api, path, token=viewer)
                assert code == 200 and 'wh-secret-661' not in json.dumps(body) and '"secret"' not in json.dumps(body), body
        for path in ['/api/collections/webhooks/records?filter=' + urllib.parse.quote('secret ~ "wh%"'),
                     '/api/collections/webhooks/records?sort=secret',
                     '/api/collections/teams/records?filter=' + urllib.parse.quote('webhooks_via_team.secret ~ "wh%"')]:
            # 400: PocketBase refuses a hidden field. 403: the LLL-634 probe
            # guard refuses a back-relation first. Either way, no rows.
            assert call(api, path, token=ro)[0] in (400, 403), path
        assert call(api, f"/api/collections/webhooks/records/{hook['id']}", {'url': 'https://evil.test/'}, tok, 'PATCH')[0] == 403
        assert call(api, f"/api/collections/webhooks/records/{hook['id']}", token=tok, method='DELETE')[0] == 204
        cli_ro = {k: v for k, v in cli.items() if not k.startswith('LLL_ADMIN_')}
        cli_ro.update(LLL_URL=api, LLL_TOKEN=ro, LLL_TEAM='ALPHA')
        who = subprocess.run([binary, 'whoami'], cwd=root, env=cli_ro, text=True, capture_output=True, timeout=30)
        assert 'access  read-only, team ALPHA' in who.stdout, who.stdout + who.stderr
        who = subprocess.run([binary, 'whoami'], cwd=root, env=dict(cli_ro, LLL_TOKEN=tok), text=True, capture_output=True, timeout=30)
        assert 'access  read-write, team ALPHA' in who.stdout, who.stdout + who.stderr
        # Fleet case 03: member list shows access by team key; a scoped
        # caller asking for another team is told it is not one of its own.
        guest_env = dict(cli_ro, LLL_TOKEN=tok)
        listed = subprocess.run([binary, 'member', 'list'], cwd=root, env=guest_env, text=True, capture_output=True, timeout=30)
        assert 'guest2\tguest@example.test\trw ALPHA' in listed.stdout, listed.stdout + listed.stderr
        assert 'ro ALPHA' in listed.stdout and 'rw every team (server-wide)' in listed.stdout, listed.stdout
        assert 'BETA' not in listed.stdout, 'member list named a team the caller cannot see'
        js = json.loads(subprocess.run([binary, 'member', 'list', '--json'], cwd=root, env=guest_env, text=True,
                                       capture_output=True, timeout=30).stdout)
        g = next(m for m in js['items'] if m['name'] == 'guest2')
        assert g['team_keys'] == ['ALPHA'], g
        (root / 'attach-dir').mkdir(exist_ok=True)
        att = subprocess.run([binary, 'attach'], cwd=root / 'attach-dir', env=guest_env, text=True,
                             capture_output=True, timeout=30)
        assert 'you can see one team, ALPHA' in att.stdout + att.stderr, att.stdout + att.stderr
        added = subprocess.run([binary, 'member', 'add', 'sneaky', '--confirm-admin'], cwd=root, env=guest_env, text=True, capture_output=True, timeout=30)
        assert added.returncode != 0 and 'your token cannot add members' in added.stderr, added.stderr
        team_help = subprocess.run([binary, 'team', '--help'], cwd=root, env=guest_env, text=True, capture_output=True, timeout=30)
        assert 'answers\nexactly like a team that does not exist' in team_help.stdout, team_help.stdout
        other = subprocess.run([binary, 'issue', 'list', '--team', 'BETA'], cwd=root, env=guest_env, text=True,
                               capture_output=True, timeout=30)
        assert other.returncode != 0 and "no team 'BETA' among the teams you can see (ALPHA)" in other.stderr, other.stderr
        assert 'team create' not in other.stderr, other.stderr

        # Fleet cases 04, 06-08: invite read-only, then narrow, widen, revoke
        # with 'lll member access', as a full member (not the superuser).
        plain_rec, plain_tok = member_login('plain')
        full_env = dict(cli_ro, LLL_TOKEN=plain_tok)
        admin_env = dict(full_env, LLL_ADMIN_EMAIL=env['LLL_ADMIN_EMAIL'], LLL_ADMIN_PASSWORD=env['LLL_ADMIN_PASSWORD'])
        # D7 (LLL-646): with a member token configured, only the flags act as
        # the administrator; the LLL_ADMIN_* pair in admin_env does not.
        admin_args = ['--admin-email', env['LLL_ADMIN_EMAIL'], '--admin-password', env['LLL_ADMIN_PASSWORD']]

        def lll(*argv, env=full_env):
            argv = confirm_admin(argv)  # LLL-910: these cases test the server's rules
            return subprocess.run([binary, *confirm_admin(argv)], cwd=root, env=env, text=True, capture_output=True, timeout=30)

        out = lll('member', 'invite', 'viewer', '--email', 'viewer@example.test', '--team', 'ALPHA', '--read-only',
                  env=cli)
        assert out.returncode == 0 and 'invited viewer <viewer@example.test>: read-only, team ALPHA' in out.stderr, \
            out.stdout + out.stderr
        assert 'view-only web board for ALPHA (separate from their CLI access' in out.stdout, out.stdout
        # 'lll invite' is its own noun now (LLL-544); its help still points
        # at the login handoff fleet case 11 was looking for.
        out = lll('invite')
        assert "'lll member invite NAME --email EMAIL'" in out.stdout, out.stdout + out.stderr
        out = lll('member', 'invite', 'nope', '--email', 'nope@example.test', '--team', 'NOPE', env=cli)
        assert out.returncode != 0 and "no team with key 'NOPE' on this server; teams: ALPHA, BETA" in out.stderr, out.stderr
        steps = [
            ([], 'viewer: read-only, team ALPHA'),
            (['--add-team', 'BETA'], 'viewer: read-only, teams ALPHA, BETA (was read-only, team ALPHA)'),
            (['--remove-team', 'beta', '--read-write'], 'viewer: read-write, team ALPHA (was read-only, teams ALPHA, BETA)'),
            (['--no-teams'], 'viewer: read-write, no teams (was read-write, team ALPHA)'),
            (['--team', 'ALPHA', '--team', 'BETA'], 'viewer: read-write, teams ALPHA, BETA (was read-write, no teams)'),
            (['--all-teams', '--read-only'], 'viewer: read-only, every team (server-wide) (was read-write, teams ALPHA, BETA)'),
            (['--read-only'], 'viewer: read-only, every team (server-wide) (unchanged)'),
        ]
        for flags_, want in steps:
            out = lll('member', 'access', 'viewer', *flags_, *admin_args, env=admin_env)
            assert out.returncode == 0 and want in out.stdout, (flags_, out.stdout, out.stderr)
            if flags_ == ['--add-team', 'BETA']:
                ignored = lll('member', 'access', 'viewer', '--remove-team', 'BETA', env=admin_env)
                assert ignored.returncode != 0 and '--admin-email' in ignored.stderr, ignored.stdout + ignored.stderr
        for bad in [['--team', 'ALPHA', '--all-teams'], ['--read-only', '--read-write'], ['--add-team', 'ALPHA']]:
            out = lll('member', 'access', 'viewer', *bad, *admin_args, env=admin_env)
            assert out.returncode != 0, (bad, out.stdout)
        out = lll('member', 'access', 'viewer', '--read-write', env=guest_env)
        assert out.returncode != 0, 'a scoped member changed someone else\'s access'
        out = lll('member', 'access', 'guest2', '--all-teams', env=guest_env)
        assert out.returncode != 0, 'a scoped member widened itself'
        # Only administrator credentials change access: a full member's (or
        # bot's) token alone cannot, through the CLI or the API.
        out = lll('member', 'access', 'viewer', '--team', 'ALPHA')
        assert out.returncode != 0 and 'admin' in (out.stdout + out.stderr).lower(), out.stdout + out.stderr
        viewer_id = next(m for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
                         if m['name'] == 'viewer')['id']
        for body in [{'mode': 'rw'}, {'scope': 'teams', 'teams': [alpha['id']]}, {'teams+': [beta['id']]}]:
            assert call(api, f'/api/collections/members/records/{viewer_id}', body, plain_tok, 'PATCH')[0] == 404, body
            assert call(api, f"/api/collections/members/records/{plain_rec['id']}", body, plain_tok, 'PATCH')[0] == 404, body
        assert call(api, f'/api/collections/members/records/{viewer_id}', {'name': 'viewer'}, plain_tok, 'PATCH')[0] == 200, \
            'control: a full member still edits other fields'
        assert call(api, f"/api/lll/issues/{ia['id']}/refs", {'ref': 'https://example.test/pr/2'}, ro)[0] == 403
        assert call(api, '/api/collections/favorites/records', {'issue': ia['id'], 'member': ro_rec['id']}, ro)[0] == 200, \
            'ro keeps favorites'
        # A bot minted while its owner was "all" stays "all"; narrowing the
        # owner must stop the owner minting fresh tokens for it.
        owner, owner_tok = member('owner')
        code, rot, _ = call(api, '/api/collections/members/records',
                            {'name': 'bot-owned', 'email': 'bot-owned@example.test', 'password': 'pw12345678',
                             'passwordConfirm': 'pw12345678', 'kind': 'bot', 'owner': owner['id']}, su)
        assert code == 200, rot
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-owned'}, owner_tok)[0] == 200
        call(api, f"/api/collections/members/records/{owner['id']}", {'scope': 'teams', 'teams': [alpha['id']]}, su, 'PATCH')
        _, owner_tok = member_login('owner')
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-owned'}, owner_tok)[0] == 403
        _, rotated, _ = call(api, '/api/lll/bots/rotate', {'name': 'bot-owned'}, su)
        bot_tok, bot_id = rotated['token'], rotated['record']['id']
        # LLL-616: owner and kind change only with superuser credentials. A
        # full member could otherwise re-own any bot and rotate its token;
        # a bot could re-own itself.
        thief, thief_tok = member('thief')
        assert call(api, f'/api/collections/members/records/{bot_id}', {'owner': thief['id']}, thief_tok, 'PATCH')[0] == 404
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-owned'}, thief_tok)[0] == 403
        assert call(api, f'/api/collections/members/records/{bot_id}', {'owner': bot_id}, bot_tok, 'PATCH')[0] == 404
        assert call(api, f"/api/collections/members/records/{thief['id']}", {'kind': 'bot'}, thief_tok, 'PATCH')[0] == 404
        assert call(api, f"/api/collections/members/records/{thief['id']}", {'name': 'thief2'}, thief_tok, 'PATCH')[0] == 200, \
            'control: a member still edits its own name'
        assert call(api, f'/api/collections/members/records/{bot_id}', {'owner': thief['id']}, su, 'PATCH')[0] == 200, \
            'control: a superuser can still re-own a bot'
        # Saved views and favorites are a narrower member's own (review of #172).
        _, other_view, _ = call(api, '/api/collections/views/records',
                                {'name': 'secret', 'query': 'team=BETA&q=beta+secret', 'member': plain['id']}, su)
        _, mine, _ = call(api, '/api/collections/views/records', {'name': 'mine', 'query': 'team=ALPHA', 'member': me}, tok)
        assert mine.get('id'), mine
        assert [v['name'] for v in items('/api/collections/views/records')] == ['mine']
        assert call(api, f"/api/collections/views/records/{other_view['id']}", {'query': 'x'}, ro, 'PATCH')[0] == 404
        assert call(api, f"/api/collections/views/records/{other_view['id']}", token=ro, method='DELETE')[0] == 404
        assert status('/api/collections/views/records', {'name': 'n', 'query': 'q', 'member': plain['id']}) == 400
        assert status(f"/api/collections/views/records/{mine['id']}", {'member': plain['id']}, 'PATCH') == 404
        _, their_fav, _ = call(api, '/api/collections/favorites/records', {'issue': ia['id'], 'member': plain['id']}, su)
        assert status(f"/api/collections/favorites/records/{their_fav['id']}", method='DELETE') == 404
        assert status('/api/collections/favorites/records', {'issue': ia['id'], 'member': plain['id']}) == 400
        assert their_fav['id'] not in [f['id'] for f in items('/api/collections/favorites/records')]
        assert len(call(api, '/api/collections/views/records', token=su)[1]['items']) == 2, 'control: both views exist'

        # No pointing an ALPHA row at BETA's project, labels or issues, even
        # with the ids in hand: the board would render BETA's names.
        _, bproj, _ = call(api, '/api/collections/projects/records', {'team': beta['id'], 'name': 'beta-proj', 'status': 'planned'}, su)
        _, blabel, _ = call(api, '/api/collections/labels/records', {'team': beta['id'], 'name': 'beta-label'}, su)
        _, aproj, _ = call(api, '/api/collections/projects/records', {'team': alpha['id'], 'name': 'alpha-proj', 'status': 'planned'}, su)
        assert status('/api/collections/issues/records',
                      {'team': alpha['id'], 'title': 'x', 'state': 'todo', 'project': bproj['id']}) == 400
        assert status(f"/api/collections/issues/records/{ia['id']}", {'labels+': [blabel['id']]}, 'PATCH') == 400
        assert status(f"/api/collections/issues/records/{ia['id']}", {'blocked_by+': [ib['id']]}, 'PATCH') == 400
        assert status('/api/collections/docs/records', {'team': alpha['id'], 'slug': 's1', 'title': 't',
                                                        'kind': 'note', 'body': 'b', 'issues': [ib['id']]}) == 400
        assert status('/api/collections/webhooks/records', {'team': alpha['id'], 'project': bproj['id'],
                                                            'url': 'https://example.test/h'}) == 400
        assert status(f"/api/lll/issues/{ia['id']}/assignment",
                      {'claim_id': '', 'fields': {'assignee': '', 'labels': [blabel['id']]}}) == 400
        assert status(f"/api/collections/issues/records/{ia['id']}", {'project': aproj['id']}, 'PATCH') == 200, \
            'control: same-team project accepted'
        # LLL-631: a superuser is refused too; references stay inside one team.
        code, body, _ = call(api, f"/api/collections/issues/records/{ia['id']}", {'blocked_by+': [ib['id']]}, su, 'PATCH')
        assert code == 400 and 'reference stays inside one team' in json.dumps(body), (code, body)
        assert status(f"/api/collections/issues/records/{ia['id']}", {'title': 'alpha edited'}, 'PATCH') == 200

        # LLL-670: an issue's assignee can see its team, whoever assigns and
        # by whichever route.
        beta_only, _ = member('beta-only', scope='teams', teams=[beta['id']])
        _, a670, _ = call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'assign probe', 'state': 'todo'}, su)
        _, b670, _ = call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'assign probe', 'state': 'todo'}, su)
        for code, body, _ in [
            call(api, f"/api/collections/issues/records/{a670['id']}", {'assignee': beta_only['id']}, su, 'PATCH'),
            call(api, f"/api/collections/issues/records/{a670['id']}", {'assignee': beta_only['id']}, tok, 'PATCH'),
            call(api, '/api/collections/issues/records',
                 {'team': alpha['id'], 'title': 'assign probe 2', 'state': 'todo', 'assignee': beta_only['id']}, su),
            call(api, f"/api/lll/issues/{a670['id']}/assignment", {'claim_id': '', 'fields': {'assignee': beta_only['id']}}, su),
            call(api, f"/api/lll/issues/{a670['id']}/claim", {'member': beta_only['id']}, su),
        ]:
            assert code == 400 and 'cannot see team' in json.dumps(body) and 'beta-only' not in json.dumps(body), (code, body)
        assert call(api, f"/api/collections/issues/records/{a670['id']}", token=su)[1]['assignee'] == ''
        assert call(api, f"/api/collections/issues/records/{b670['id']}", {'assignee': beta_only['id']}, su, 'PATCH')[0] == 200, \
            'control: assigning inside the member\'s team'

        # Scope "teams" with no teams sees nothing: empty never means every team.
        _, none = member('nobody', scope='teams', teams=[])
        assert call(api, '/api/collections/issues/records', token=none)[1]['items'] == []
        assert call(api, '/api/collections/teams/records', token=none)[1]['items'] == []

        # The board: the link logs in, then only ALPHA's read-only pages answer.
        # LLL-545: a link sets a cookie only when the browser says it was
        # opened directly; otherwise it shows a confirm page and sets nothing.
        code, body, headers = call(board, link[len(board):])
        assert code == 200 and 'Set-Cookie' not in headers and "action='/login'" in body, (code, dict(headers))
        code, _, headers = call(board, link[len(board):], headers={'Sec-Fetch-Site': 'cross-site'})
        assert code == 200 and 'Set-Cookie' not in headers, 'a cross-site team link set a cookie'
        code, _, headers = call(board, link[len(board):], headers={'Sec-Fetch-Site': 'none'})
        assert code == 303, code
        cookie = headers['Set-Cookie'].split(';')[0]
        assert cookie.startswith('lll_board=ALPHA.'), cookie

        def page(path, method=None):
            return call(board, path, {} if method == 'POST' else None, method=method, headers={'Cookie': cookie})

        code, body, _ = page('/t/ALPHA/')
        assert code == 200 and 'alpha edited' in body and 'beta secret' not in body
        assert 'BETA' not in body, 'rail still lists the other team'
        assert page('/')[0] == 303
        # LLL-545: another team, or its issue, answers 404 like a missing one;
        # routes scoped viewers do not get at all stay 403.
        for path in ['/t/BETA/', '/t/ALPHA/issue/BETA-1', '/issue/BETA-1', '/events?team=BETA']:
            assert page(path)[0] == 404, path
        for path in ['/t/ALPHA/settings/identity', '/search?q=beta']:
            assert page(path)[0] == 403, path
        assert page('/t/ALPHA/issue/ALPHA-1')[0] == 200
        assert page('/state', 'POST')[0] == 403
        # Fleet case 05: 'lll board --team KEY' gives the same view-only link
        # without creating a member.
        out = subprocess.run([binary, 'board', '--team', 'alpha'], cwd=root, env=dict(cli, LLL_TOKEN=su), text=True, capture_output=True, timeout=30)
        assert out.returncode == 0 and out.stdout.strip() == link, (out.stdout, out.stderr, link)
        out = subprocess.run([binary, 'board', '--team', 'NOPE'], cwd=root, env=dict(cli, LLL_TOKEN=su), text=True, capture_output=True, timeout=30)
        assert out.returncode != 0 and 'NOPE' in out.stderr, out.stderr
        no_tok = {k: v for k, v in cli.items() if k != 'LLL_BOARD_TOKEN'}
        no_tok['LLL_TOKEN'] = su
        no_tok['LLL_CONFIG_HOME'] = str(root / 'empty-config')
        no_tok['HOME'] = str(root / 'empty-home')
        out = subprocess.run([binary, 'board', '--team', 'ALPHA'], cwd=root, env=no_tok, text=True, capture_output=True, timeout=30)
        assert out.returncode != 0 and 'board token' in out.stderr, out.stdout + out.stderr

        # The full board token still opens everything.
        full = {'Cookie': 'lll_board=' + env['LLL_BOARD_TOKEN']}
        assert call(board, '/t/BETA/', headers=full)[0] == 200
        # A doc on ALPHA linking BETA's issue: the board renders links as its own
        # member, so a scoped viewer must not get BETA's key or title from it.
        # LLL-631 refuses the link from every writer, so the legacy link is
        # written straight to the database.
        _, doc, _ = call(api, '/api/collections/docs/records', {'team': alpha['id'], 'slug': 'cross', 'title': 'cross',
                                                                'kind': 'note', 'body': 'b', 'issues': [ia['id']]}, su)
        assert doc.get('id'), doc
        with sqlite3.connect(root / 'data' / 'data.db', timeout=30) as conn:
            conn.execute('UPDATE docs SET issues = ? WHERE id = ?', (json.dumps([ia['id'], ib['id']]), doc['id']))
        code, body, _ = page('/t/ALPHA/doc/cross?raw')
        assert code == 200 and 'ALPHA-1' in body and 'BETA-1' not in body, body
        assert 'BETA-1' in call(board, '/t/ALPHA/doc/cross?raw', headers=full)[1]
        # Deleting a scoped member's only team leaves it seeing nothing, not
        # everything: scope is explicit, so no delete guard is needed.
        _, gamma, _ = call(api, '/api/collections/teams/records', {'key': 'GAMMA', 'name': 'g'}, su)
        _, solo = member('solo', scope='teams', teams=[gamma['id']])
        assert [t['key'] for t in call(api, '/api/collections/teams/records', token=solo)[1]['items']] == ['GAMMA']
        assert call(api, f"/api/collections/teams/records/{gamma['id']}", token=su, method='DELETE')[0] == 204
        assert call(api, '/api/collections/teams/records', token=solo)[1]['items'] == []
        assert call(api, '/api/collections/issues/records', token=solo)[1]['items'] == []
        assert [t['key'] for t in items('/api/collections/teams/records')] == ['ALPHA']
        # Controls: the negatives above would pass vacuously if these did not hold.
        assert 'BETA' in call(board, '/t/ALPHA/', headers=full)[1], 'rail check proves nothing'
        su_replay = call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'beta secret', 'state': 'todo'},
                         su, headers={'Idempotency-Key': 'beta-once'})
        assert su_replay[1].get('reused') is True, su_replay
        assert len(call(api, '/api/collections/teams/records', token=su)[1]['items']) == 2
        # LLL-543: a bot holds its own access within its owner's current
        # access, everywhere access is enforced.
        _, a2, _ = call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'alpha bot work', 'state': 'todo'}, su)
        _, b2, _ = call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'beta bot work', 'state': 'todo'}, su)
        boss, boss_tok = member('boss', scope='teams', teams=[alpha['id'], beta['id']], mode='rw')
        boss_env = dict(cli_ro, LLL_TOKEN=boss_tok)
        # A scoped human sets up its own bot (fleet case 09), which starts
        # with the creator's access rather than every team read-write.
        out = lll('bot', 'bot-boss', env=boss_env)
        assert out.returncode == 0 and 'owned by boss' in out.stdout, out.stdout + out.stderr
        assert "true 'You are joining lll team ALPHA at " + api + ".'\n" in out.stdout, out.stdout
        assert "\nlll attach --key ALPHA\ntrue 'Read the workflow:'\nlll skill get software-factory\n" in out.stdout, out.stdout
        bot_tok = next(l for l in out.stdout.splitlines() if l.startswith('export LLL_TOKEN='))[len('export LLL_TOKEN='):]

        def bot_record():
            return next(m for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
                        if m['name'] == 'bot-boss')

        made = bot_record()
        assert (made['scope'], sorted(made['teams']), made['mode'], made['owner']) == \
            ('teams', sorted([alpha['id'], beta['id']]), 'rw', boss['id']), made

        def bot_titles():
            return {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200', token=bot_tok)[1]['items']}

        assert {'alpha bot work', 'beta bot work'} <= bot_titles(), 'control: the bot sees both of its owner\'s teams'
        # A bot never exceeds its owner, and a scoped human mints bots only for itself.
        bot_body = {'email': 'b@example.test', 'password': 'pw12345678', 'passwordConfirm': 'pw12345678', 'kind': 'bot'}
        wide = call(api, '/api/collections/members/records', dict(bot_body, name='bot-wide', owner=boss['id'], scope='all'), boss_tok)
        assert wide[0] == 400 and 'bot never exceeds its owner' in wide[1]['message'], wide[:2]
        assert wide[1]['data'].get('code') == 'bot_exceeds_owner', wide[:2]
        assert call(api, '/api/collections/members/records', dict(bot_body, name='bot-theirs', owner=plain['id']), boss_tok)[0] == 400
        sub = call(api, '/api/collections/members/records', dict(bot_body, name='bot-sub', owner=made['id']), su)
        assert sub[0] == 400 and 'bot cannot own a bot' in sub[1]['message'], sub[:2]
        # LLL-709: a read-write bot with a human owner creates a bot for that
        # owner. Ownership stays one hop; the server records the creating bot.
        bot_env = dict(cli_ro, LLL_TOKEN=bot_tok)
        out = lll('bot', 'bot-boss-w1', '--team', 'ALPHA', '--team', 'BETA', env=bot_env)
        assert out.returncode == 0 and 'owned by boss, created by bot-boss' in out.stdout, out.stdout + out.stderr
        w1_tok = next(l for l in out.stdout.splitlines() if l.startswith('export LLL_TOKEN='))[len('export LLL_TOKEN='):]

        def record(name):
            return next(m for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']
                        if m['name'] == name)

        w1 = record('bot-boss-w1')
        # LLL-875: --team limits the new bot in the create request itself.
        assert (w1['owner'], w1['created_by'], w1['scope'], sorted(w1['teams']), w1['mode']) == \
            (boss['id'], made['id'], 'teams', sorted([alpha['id'], beta['id']]), 'rw'), w1
        assert 'teams ALPHA, BETA only' in out.stdout, out.stdout
        # Several teams, read-only, and --env: the record is narrowed before
        # the token exists, and the prompt attaches to the first team.
        out = lll('bot', 'create', 'bot-boss-scoped', '--team', 'BETA', '--team', 'alpha', '--read-only', env=boss_env)
        assert out.returncode == 0 and 'teams BETA, ALPHA only, read-only' in out.stdout, out.stdout + out.stderr
        assert '\nlll attach --key BETA\n' in out.stdout, out.stdout
        ro_rec = record('bot-boss-scoped')
        assert (ro_rec['scope'], sorted(ro_rec['teams']), ro_rec['mode']) == \
            ('teams', sorted([alpha['id'], beta['id']]), 'ro'), ro_rec
        ro_bot_tok = next(l for l in out.stdout.splitlines() if l.startswith('export LLL_TOKEN='))[len('export LLL_TOKEN='):]
        assert call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'x', 'state': 'todo'}, ro_bot_tok)[0] in (400, 403), \
            'a --read-only bot wrote an issue'
        # LLL-1003: one --team adds LLL_TEAM after the url and token lines.
        out = lll('bot', 'create', 'bot-boss-envscope', '--team', 'ALPHA', '--env', env=boss_env)
        env_lines = out.stdout.splitlines()
        assert out.returncode == 0 and len(env_lines) == 3 and out.stderr == '', out.stdout + out.stderr
        assert env_lines[2] == 'export LLL_TEAM=ALPHA', out.stdout
        assert record('bot-boss-envscope')['teams'] == [alpha['id']]
        out = lll('bot', 'create', 'bot-boss-json', '--team', 'ALPHA', '--json', env=boss_env)
        assert out.returncode == 0 and json.loads(out.stdout)['team'] == 'ALPHA', out.stdout + out.stderr
        # A team the creator cannot see is refused before anything exists.
        out = lll('bot', 'create', 'bot-boss-nope', '--team', 'ALPHA', '--team', 'NOPE', env=boss_env)
        assert out.returncode != 0 and "no team 'NOPE'" in out.stderr and 'nothing was created' in out.stderr, \
            out.stdout + out.stderr
        assert 'LLL_TOKEN' not in out.stdout
        assert not any(m['name'] == 'bot-boss-nope' for m in
                       call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items'])
        assert call(api, '/api/collections/issues/records?perPage=1', token=w1_tok)[0] == 200, 'the worker token works'
        out = lll('member', 'list', env=boss_env)
        assert 'bot-boss-w1' in out.stdout and '(created by bot-boss)' in out.stdout, out.stdout + out.stderr
        out = lll('member', 'access', 'bot-boss-w1', env=boss_env)
        assert 'created by: bot-boss' in out.stdout, out.stdout + out.stderr
        # Never wider than the creator, never another person's, never a
        # forged creator, never a person.
        by_bot = call(api, '/api/collections/members/records',
                      dict(bot_body, name='bot-w-wide', owner=boss['id'], scope='all'), bot_tok)
        assert by_bot[0] == 400 and by_bot[1]['data'].get('code') == 'bot_exceeds_owner', by_bot[:2]
        assert call(api, '/api/collections/members/records',
                    dict(bot_body, name='bot-w-theirs', owner=plain['id']), bot_tok)[0] == 400
        assert call(api, '/api/collections/members/records',
                    dict(bot_body, name='bot-w-forged', owner=boss['id'], created_by=plain['id']), bot_tok)[0] == 400
        assert call(api, '/api/collections/members/records',
                    dict(bot_body, name='w-person', kind='person', owner=''), bot_tok)[0] == 400
        assert call(api, '/api/collections/members/records',
                    dict(bot_body, name='bot-human-forged', owner=boss['id'], created_by=made['id']), boss_tok)[0] == 400, \
            'a person named a bot as the creator of its own bot'
        assert call(api, f"/api/collections/members/records/{w1['id']}", {'created_by': ''}, boss_tok, 'PATCH')[0] in (400, 404)
        assert call(api, f"/api/collections/members/records/{w1['id']}", {'teams': [alpha['id']]}, bot_tok, 'PATCH')[0] in (400, 404)
        assert not {'bot-w-wide', 'bot-w-theirs', 'bot-w-forged', 'w-person', 'bot-human-forged'} & {
            m['name'] for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']}
        # The creating bot rotates what it created, and nothing else of its owner's.
        rotated_w1 = call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-w1'}, bot_tok)
        assert rotated_w1[0] == 200, rotated_w1[:2]
        assert call(api, '/api/collections/issues/records?perPage=1', token=w1_tok)[0] == 401, 'rotation kept the old token'
        w1_tok = rotated_w1[1]['token']
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-boss'}, w1_tok)[0] == 403, 'a worker rotated its creator'
        sibling = call(api, '/api/collections/members/records', dict(bot_body, name='bot-boss-sib', email='sib@example.test', owner=boss['id']), boss_tok)
        assert sibling[0] == 200, sibling[:2]
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-sib'}, bot_tok)[0] == 403, 'a bot rotated its owner\'s other bot'
        # A read-only bot, and a bot with no owner, are refused.
        ro_bot = call(api, '/api/collections/members/records',
                      dict(bot_body, name='bot-boss-ro', email='ro@example.test', owner=boss['id'], mode='ro'), boss_tok)
        assert ro_bot[0] == 200, ro_bot[:2]
        ro_tok = call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-ro'}, boss_tok)[1]['token']
        out = lll('bot', 'bot-ro-w', '--team', 'ALPHA', env=dict(cli_ro, LLL_TOKEN=ro_tok))
        assert out.returncode != 0 and 'bot-ro-w' not in member_names_su(api, su), out.stdout + out.stderr
        ro_raw = call(api, '/api/collections/members/records',
                      dict(bot_body, name='bot-ro-raw', email='ro-raw@example.test', owner=boss['id']), ro_tok)
        assert ro_raw[0] == 403 and 'Read-only access' in ro_raw[1]['message'] and 'bot-ro-raw' not in member_names_su(api, su), \
            ('the server let a read-only bot create a bot', ro_raw[:2])
        orphan = call(api, '/api/collections/members/records', dict(bot_body, name='bot-orphan', email='orphan@example.test'), su)
        assert orphan[0] == 200 and orphan[1]['owner'] == '', orphan[:2]
        orphan_tok = call(api, '/api/lll/bots/rotate', {'name': 'bot-orphan'}, su)[1]['token']
        out = lll('bot', 'bot-orphan-w', '--team', 'ALPHA', env=dict(cli_ro, LLL_TOKEN=orphan_tok))
        assert out.returncode != 0 and "bot cannot own a bot: bot-orphan is a bot. Create bot-orphan-w with its human " \
            "owner's token, or with administrator credentials for a bot with no owner" in out.stderr, out.stdout + out.stderr
        # Narrowing a creator narrows what it created, down the chain: the
        # coordinator holds those tokens.
        w2 = call(api, '/api/collections/members/records', dict(bot_body, name='bot-boss-w2', email='w2@example.test', owner=boss['id']), w1_tok)
        assert w2[0] == 200 and w2[1]['created_by'] == w1['id'], w2[:2]
        w2_tok = call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-w2'}, w1_tok)[1]['token']
        assert 'beta bot work' in {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200', token=w2_tok)[1]['items']}
        call(api, f"/api/collections/members/records/{w1['id']}", {'teams': [alpha['id']]}, su, 'PATCH')
        assert record('bot-boss-w2')['teams'] == [alpha['id']], record('bot-boss-w2')
        w2_titles = {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200', token=w2_tok)[1]['items']}
        assert 'alpha bot work' in w2_titles and 'beta bot work' not in w2_titles, w2_titles
        assert record('bot-boss')['teams'] == made['teams'], 'narrowing a worker narrowed its creator'
        # Revoking the creator (its owner cleared) succeeds, detaches and
        # narrows what it created, and its old token rotates none of them.
        w2_tok = call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-w2'}, w1_tok)[1]['token']
        assert call(api, '/api/collections/issues/records?perPage=1', token=w2_tok)[0] == 200, 'control: the minted token works'
        revoke = call(api, f"/api/collections/members/records/{w1['id']}", {'owner': ''}, su, 'PATCH')
        assert revoke[0] == 200, revoke[:2]
        assert record('bot-boss-w2')['created_by'] == '' and record('bot-boss-w2')['teams'] == [alpha['id']], record('bot-boss-w2')
        # bot-boss-w1 was itself created by bot-boss, so losing its owner
        # detaches it too and strands its own token: 401 rather than 403.
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-w2'}, w1_tok)[0] == 401, \
            'a creator with no owner rotated its old worker'
        assert call(api, '/api/collections/issues/records?perPage=1', token=w2_tok)[0] == 401, \
            'the revoked creator still acts as its worker with the token it minted'
        assert call(api, '/api/lll/bots/rotate', {'name': 'bot-boss-w2'}, boss_tok)[0] == 200, 'the owner re-mints it'
        # LLL-713 / review F5: a bot's own PATCH loads its row before the write;
        # racing self-PATCHes must not write back a narrowing or a rotation
        # they never saw. Both sides are counted so a pass is not vacuous.
        def spam_self(tok, member_id, ok, stop):
            while not stop.is_set():
                if call(api, f'/api/collections/members/records/{member_id}', {'emailVisibility': False}, tok, 'PATCH')[0] == 200:
                    ok.append(1)

        def racing(tok, member_id, act):
            ok, stop = [], threading.Event()
            threads = [threading.Thread(target=spam_self, args=(tok, member_id, ok, stop)) for _ in range(8)]
            for th in threads:
                th.start()
            result = act()
            stop.set()
            for th in threads:
                th.join()
            return result, len(ok)

        lost = survived = patched = 0
        for n in range(6):
            c = call(api, '/api/collections/members/records',
                     dict(bot_body, name=f'bot-race-c{n}', email=f'race-c{n}@example.test', owner=boss['id']), boss_tok)[1]
            c_tok = call(api, '/api/lll/bots/rotate', {'name': c['name']}, boss_tok)[1]['token']
            w = call(api, '/api/collections/members/records',
                     dict(bot_body, name=f'bot-race-w{n}', email=f'race-w{n}@example.test', owner=boss['id']), c_tok)[1]
            w_tok = call(api, '/api/lll/bots/rotate', {'name': w['name']}, c_tok)[1]['token']
            code, count = racing(w_tok, w['id'], lambda: call(
                api, f"/api/collections/members/records/{c['id']}", {'teams': [alpha['id']]}, su, 'PATCH')[0])
            assert code == 200
            patched += count
            lost += len(record(w['name'])['teams']) != 1
            rotated, count = racing(w_tok, w['id'], lambda: call(api, '/api/lll/bots/rotate', {'name': w['name']}, boss_tok)[0])
            assert rotated == 200
            patched += count
            survived += call(api, '/api/collections/issues/records?perPage=1', token=w_tok)[0] == 200
        assert patched > 0, 'control: no racing self-PATCH succeeded'
        assert (lost, survived) == (0, 0), f'{lost} narrowings lost and {survived} rotated tokens survived over {patched} self-PATCHes'
        # Review F6: renames, bot creates and other writes share one lock
        # order (the name lock, then the write transaction), so a mix of them
        # never waits out the name lock's 5s timeout.
        _, plain_tok = member_login('plain')
        stats = {'rename': [], 'bot': [], 'issue': []}
        bad = []
        mix_stop = threading.Event()

        def timed(kind, fn):
            n = 0
            while not mix_stop.is_set():
                n += 1
                started = time.monotonic()
                code = fn(n)
                stats[kind].append(time.monotonic() - started)
                if code != 200:
                    bad.append((kind, code))

        mix_issue = call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'mix', 'state': 'todo'}, su)[1]

        def mix_bot(n):
            # Create a bot as its owner, then delete it (superuser only), so
            # the member listings later in this script stay one page.
            code, made_bot, _ = call(api, '/api/collections/members/records',
                                     dict(bot_body, name=f'bot-mix-{n}', email=f'mix-{n}@example.test', owner=boss['id']),
                                     boss_tok)
            if code == 200:
                call(api, f"/api/collections/members/records/{made_bot['id']}", token=su, method='DELETE')
            return code

        actors = [
            ('rename', lambda n: call(api, f"/api/collections/members/records/{plain['id']}",
                                      {'name': f'plain{n % 2}'}, plain_tok, 'PATCH')[0]),
            ('bot', mix_bot),
            # The bystander edits one issue, so later listings see no new rows.
            ('issue', lambda n: call(api, f"/api/collections/issues/records/{mix_issue['id']}",
                                     {'title': f'mix {n}'}, boss_tok, 'PATCH')[0]),
        ]
        mix = [threading.Thread(target=timed, args=a) for a in actors]
        for th in mix:
            th.start()
        time.sleep(6)
        mix_stop.set()
        for th in mix:
            th.join()
        call(api, f"/api/collections/members/records/{plain['id']}", {'name': 'plain'}, plain_tok, 'PATCH')
        slowest = {k: round(max(v), 2) for k, v in stats.items()}
        assert all(stats.values()) and not bad and max(slowest.values()) < 1, \
            ('writes waited on each other', {k: len(v) for k, v in stats.items()}, slowest, bad[:5])
        out = lll('member', 'access', 'bot-boss', '--all-teams', *admin_args, env=admin_env)
        assert out.returncode != 0 and "lll member access boss" in out.stderr, out.stdout + out.stderr
        # Narrowing the owner narrows the bot at once; the bot record is untouched.
        call(api, f"/api/collections/members/records/{boss['id']}", {'teams': [alpha['id']]}, su, 'PATCH')
        assert bot_record() == made, 'narrowing the owner rewrote the bot'
        assert 'alpha bot work' in bot_titles() and not {'beta bot work', 'beta secret'} & bot_titles(), bot_titles()
        assert [t['key'] for t in call(api, '/api/collections/teams/records', token=bot_tok)[1]['items']] == ['ALPHA']
        assert call(api, f"/api/collections/issues/records/{b2['id']}", token=bot_tok)[0] == 404
        assert call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'x', 'state': 'todo'}, bot_tok)[0] == 400
        assert call(api, f"/api/collections/issues/records/{b2['id']}", {'title': 'x'}, bot_tok, 'PATCH')[0] == 404
        assert call(api, f"/api/collections/issues/records/{a2['id']}", {'project': bproj['id']}, bot_tok, 'PATCH')[0] == 400, \
            'the bot hung its own team BETA\'s project on ALPHA past its owner'
        assert call(api, f"/api/collections/issues/records/{a2['id']}", {'title': 'alpha bot edited'}, bot_tok, 'PATCH')[0] == 200
        # LLL-546: the CLI handoff for the now ALPHA-only owner. A prompt for a
        # team the owner cannot see is refused before any bot exists.
        def member_names():
            return {m['name'] for m in call(api, '/api/collections/members/records?perPage=200', token=su)[1]['items']}

        out = lll('bot', 'bot-boss-beta', '--team', 'BETA', env=boss_env)
        assert out.returncode != 0 and "no team 'BETA' among the teams this credential can see" in out.stderr, \
            out.stdout + out.stderr
        assert 'bot-boss-beta' not in member_names() and 'LLL_TOKEN' not in out.stdout + out.stderr
        # --env: stdout is the two export lines and nothing else; sourced into
        # a fresh shell with an empty HOME, the bot lists ALPHA's issues only.
        out = lll('bot', 'bot-boss-env', '--env', env=boss_env)
        assert out.returncode == 0, out.stdout + out.stderr
        lines = out.stdout.splitlines()
        assert len(lines) == 2 and lines[0] == 'export LLL_URL=' + api and lines[1].startswith('export LLL_TOKEN='), out.stdout
        assert out.stderr == '', out.stderr
        fresh = Path(root) / 'fresh-agent-home'
        fresh.mkdir()
        (fresh / 'agent.env').write_text(out.stdout)
        listed = subprocess.run(['/bin/sh', '-c', '. ./agent.env && "$0" issue list --team ALPHA && "$0" issue list --team BETA',
                                 binary], cwd=fresh, env={'HOME': str(fresh), 'PATH': os.environ['PATH']},
                                text=True, capture_output=True, timeout=30)
        assert 'alpha bot edited' in listed.stdout and 'beta' not in listed.stdout, listed.stdout + listed.stderr
        assert "no team 'BETA'" in listed.stderr, listed.stderr
        # A bot- name through 'member add' names the command that makes one.
        out = lll('member', 'add', 'bot-boss-add', env=boss_env)
        assert out.returncode != 0 and "creates it with 'lll bot create bot-boss-add'" in out.stderr, out.stdout + out.stderr
        # Docs carry both the owner cap and LLL-618's author clause: this
        # migration rewrites the docs rules after 1791600000_doc_author.js.
        doc = {'slug': 'bot-doc', 'title': 't', 'kind': 'note', 'body': 'b'}
        assert call(api, '/api/collections/docs/records', dict(doc, team=beta['id']), bot_tok)[0] == 400, \
            'a narrowed bot wrote a doc into its owner\'s hidden team'
        for forger in [bot_tok, plain_tok]:
            assert call(api, '/api/collections/docs/records', dict(doc, team=alpha['id'], author=plain['id']), forger)[0] == 400, \
                'doc author forgery accepted'
        _, bot_doc, _ = call(api, '/api/collections/docs/records', dict(doc, team=alpha['id']), bot_tok)
        assert bot_doc.get('id'), bot_doc
        assert call(api, f"/api/collections/docs/records/{bot_doc['id']}", {'author': plain['id']}, plain_tok, 'PATCH')[0] == 404, \
            'doc author re-attribution accepted'
        for route, body in [('claim', {}), ('release', {'claim_id': 'x'}), ('renew', {'claim_id': 'x'}),
                            ('refs', {'ref': 'https://example.test/pr/9'}),
                            ('assignment', {'claim_id': '', 'fields': {'assignee': ''}})]:
            assert call(api, f"/api/lll/issues/{b2['id']}/{route}", body, bot_tok)[0] == 404, route
        assert call(api, f"/api/lll/issues/{a2['id']}/assignment",
                    {'claim_id': '', 'fields': {'assignee': '', 'labels': [blabel['id']]}}, bot_tok)[0] == 400
        assert call(api, f"/api/lll/issues/{a2['id']}/claim", {}, bot_tok)[0] == 200
        bot_env = dict(cli_ro, LLL_TOKEN=bot_tok)
        who = lll('whoami', env=bot_env)
        assert 'access  read-write, team ALPHA (capped by its owner, boss)' in who.stdout, who.stdout + who.stderr
        listed = lll('member', 'list', env=admin_env)
        assert 'rw ALPHA, BETA (capped by its owner, boss)' not in listed.stdout and \
            re.search(r'bot-boss\t\S+\trw ALPHA \(capped by its owner, boss\)', listed.stdout), listed.stdout
        shown = lll('member', 'access', 'bot-boss', env=admin_env)
        assert 'bot-boss: read-write, teams ALPHA, BETA' in shown.stdout and \
            'effective: read-write, team ALPHA (capped by its owner, boss)' in shown.stdout, shown.stdout + shown.stderr
        # A read-only owner makes its bots read-only, custom routes included.
        call(api, f"/api/collections/members/records/{boss['id']}", {'mode': 'ro'}, su, 'PATCH')
        assert bot_record() == made
        refused = call(api, '/api/collections/issues/records', {'team': alpha['id'], 'title': 'n', 'state': 'todo'}, bot_tok)
        assert refused[0] == 403 and 'read-only access: bot-boss' in refused[1]['message'].lower(), refused[:2]
        assert call(api, f"/api/lll/issues/{a2['id']}/refs", {'ref': 'https://example.test/pr/10'}, bot_tok)[0] == 403
        assert call(api, f"/api/lll/issues/{a2['id']}/release", {'claim_id': 'x'}, bot_tok)[0] == 403
        assert 'alpha bot edited' in bot_titles(), 'a read-only bot still reads'
        who = lll('whoami', env=bot_env)
        assert 'access  read-only, team ALPHA (capped by its owner, boss)' in who.stdout, who.stdout + who.stderr
        # An unowned bot (minted by a superuser) keeps exactly its own access.
        code, free, _ = call(api, '/api/collections/members/records', dict(bot_body, name='bot-free', email='free@example.test'), su)
        assert code == 200 and (free['scope'], free['mode'], free['owner']) == ('all', 'rw', ''), free
        _, freed, _ = call(api, '/api/lll/bots/rotate', {'name': 'bot-free'}, su)
        assert 'beta bot work' in {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200',
                                                            token=freed['token'])[1]['items']}
        assert call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'free', 'state': 'todo'},
                    freed['token'])[0] == 200
        who = lll('whoami', env=dict(cli_ro, LLL_TOKEN=freed['token']))
        assert 'access  read-write, every team (server-wide)\n' in who.stdout, who.stdout + who.stderr

        # Losing the owner fails closed: a bot capped by a narrower owner does
        # not widen back to its own (all + rw) fields.
        def capped_bot(name):
            human, _ = member(name)
            code, bot, _ = call(api, '/api/collections/members/records',
                                dict(bot_body, name=f'bot-{name}', email=f'bot-{name}@example.test', owner=human['id']), su)
            assert code == 200 and (bot['scope'], bot['mode']) == ('all', 'rw'), bot
            call(api, f"/api/collections/members/records/{human['id']}", {'scope': 'teams', 'teams': [alpha['id']]}, su, 'PATCH')
            _, minted, _ = call(api, '/api/lll/bots/rotate', {'name': f'bot-{name}'}, su)
            titles = {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200', token=minted['token'])[1]['items']}
            assert 'alpha bot edited' in titles and 'beta bot work' not in titles, titles
            return human, bot, minted['token']

        gone, gone_bot, gone_tok = capped_bot('gone')
        assert call(api, f"/api/collections/members/records/{gone['id']}", token=su, method='DELETE')[0] == 204
        orphan = call(api, f"/api/collections/members/records/{gone_bot['id']}", token=su)[1]
        assert (orphan['owner'], orphan['scope'], orphan['teams'], orphan['mode']) == ('', 'teams', [], 'ro'), orphan
        assert call(api, '/api/collections/issues/records?perPage=200', token=gone_tok)[1]['items'] == [], \
            'deleting the owner widened its bot'
        assert call(api, '/api/collections/issues/records', {'team': beta['id'], 'title': 'n', 'state': 'todo'}, gone_tok)[0] == 403
        cleared, cleared_bot, cleared_tok = capped_bot('cleared')
        assert call(api, f"/api/collections/members/records/{cleared_bot['id']}", {'owner': ''}, su, 'PATCH')[0] == 200
        kept = call(api, f"/api/collections/members/records/{cleared_bot['id']}", token=su)[1]
        assert (kept['owner'], kept['scope'], kept['teams'], kept['mode']) == ('', 'teams', [alpha['id']], 'rw'), kept
        titles = {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200', token=cleared_tok)[1]['items']}
        assert 'alpha bot edited' in titles and 'beta bot work' not in titles, 'clearing the owner widened its bot'
        # The same, when one PATCH also turns the bot into a person: the cap
        # follows the lost owner, not the new kind.
        flipped, flipped_bot, flipped_tok = capped_bot('flipped')
        assert call(api, f"/api/collections/members/records/{flipped_bot['id']}", {'kind': 'person', 'owner': ''}, su, 'PATCH')[0] == 200
        kept = call(api, f"/api/collections/members/records/{flipped_bot['id']}", token=su)[1]
        assert (kept['kind'], kept['scope'], kept['teams']) == ('person', 'teams', [alpha['id']]), kept
        assert 'beta bot work' not in {i['title'] for i in call(api, '/api/collections/issues/records?perPage=200',
                                                                token=flipped_tok)[1]['items']}, 'kind+owner PATCH widened'
        # Ownership stays one hop: the rules read only the direct owner.
        hub, _ = member('hub')
        lead, _ = member('lead')
        code, hub_bot, _ = call(api, '/api/collections/members/records',
                                dict(bot_body, name='bot-hub', email='bot-hub@example.test', owner=hub['id']), su)
        assert code == 200, hub_bot
        hop = call(api, f"/api/collections/members/records/{hub['id']}", {'owner': lead['id']}, su, 'PATCH')
        assert hop[0] == 400 and 'owner is one hop' in hop[1]['message'], hop[:2]
        assert call(api, f"/api/collections/members/records/{hub['id']}", {'kind': 'bot'}, su, 'PATCH')[0] == 400
        code, ward, _ = call(api, '/api/collections/members/records',
                             {'name': 'ward', 'email': 'ward@example.test', 'password': 'pw12345678',
                              'passwordConfirm': 'pw12345678', 'kind': 'person', 'owner': lead['id']}, su)
        assert code == 200, ward
        hop = call(api, '/api/collections/members/records',
                   dict(bot_body, name='bot-ward', email='bot-ward@example.test', owner=ward['id']), su)
        assert hop[0] == 400 and 'owner is one hop' in hop[1]['message'], hop[:2]
        # LLL-798: a team-scoped owner still sees a bot they own after
        # disabling it. A disabled bot has no teams, so the shared-team clause
        # of the roster rule no longer shows it; ownership does.
        keeper, keeper_tok = member('keeper', scope='teams', teams=[alpha['id']], mode='rw')
        keeper_env = dict(cli_ro, LLL_TOKEN=keeper_tok, LLL_CONFIG_HOME=str(root / 'keeper-config'))

        def as_keeper(*args):
            return subprocess.run([binary, *confirm_admin(args)], cwd=root, env=keeper_env, text=True, capture_output=True, timeout=30)

        made = as_keeper('bot', 'create', 'bot-kept', '--json')
        assert made.returncode == 0, made.stderr
        kept_id = call(api, '/api/collections/members/records?filter=' + urllib.parse.quote('name = "bot-kept"'), token=su)[1]['items'][0]['id']
        assert 'bot-kept: read-write, team ALPHA' in as_keeper('member', 'access', 'bot-kept').stdout
        assert as_keeper('bot', 'disable', 'bot-kept').returncode == 0
        seen = as_keeper('member', 'access', 'bot-kept')
        assert seen.returncode == 0 and 'bot-kept: read-only, no teams' in seen.stdout, (seen.returncode, seen.stdout, seen.stderr)
        assert 'bot-kept' in as_keeper('member', 'list').stdout
        assert call(api, f'/api/collections/members/records/{kept_id}', token=keeper_tok)[0] == 200
        # Ownership shows nothing to anyone else: another ALPHA-only member
        # still cannot see the disabled bot.
        _, peer_tok = member('keeper-peer', scope='teams', teams=[alpha['id']], mode='rw')
        assert call(api, f'/api/collections/members/records/{kept_id}', token=peer_tok)[0] == 404
        assert 'bot-kept' not in {m['name'] for m in call(api, '/api/collections/members/records?perPage=200', token=peer_tok)[1]['items']}
        print('team scope: ok')
    finally:
        child.terminate()
        child.wait(timeout=10)
