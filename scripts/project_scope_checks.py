"""Project-level grants (LLL-547): what a project-only member reaches.

A member granted one project (members.projects) and no team sees and writes
exactly that project's issues, and their comments, claims, asks, evidence and
attachments. Of the rest of the team it sees only the team record (key, name)
and the team's labels. This module plants a team with a granted project, a
sibling project, an issue with no project and a second team, then checks every
path the grantee could use, as the grantee:

  allow   - what the grant must make work
  refuse  - what must be refused or invisible (another project's data)
  control - a full member reaching the hidden rows, so a refusal is not vacuous

`run(api, board, su, binary, workdir)` returns the rows; a row is
(kind, name, ok, detail). It is shared by scripts/test_project_scope.py (the
gate) and target/verify/LLL-547/verify.py (a scratch board).

A server without members.projects cannot express the grant. There the module
grants the project's whole team instead, which is the only way to share a
project today, and reports `baseline` so the refusal rows show what that
workaround leaks.
"""
import json
from pathlib import Path
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

# Text only rows outside the granted project carry. None may reach the grantee.
SECRETS = ['q-secret', 'noproj-secret', 'beta-secret', 'Other Project Q', 'BetaProj', 'beta-label',
           'alpha doc secret', 'qsecret.txt', 'q-child-secret']


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


_open = urllib.request.build_opener(NoRedirect).open


def call(base, path, body=None, token='', method=None, headers=None, raw=None, content_type='application/json'):
    """(status, parsed-or-text body). Never raises on an HTTP error."""
    hdrs = {'Content-Type': content_type, **(headers or {})}
    if token:
        hdrs['Authorization'] = 'Bearer ' + token
    data = raw if raw is not None else (None if body is None else json.dumps(body).encode())
    req = urllib.request.Request(base + path, method=method, headers=hdrs, data=data)
    try:
        resp = _open(req, timeout=20)
    except urllib.error.HTTPError as e:
        resp = e
    text = resp.read().decode(errors='replace')
    try:
        text = json.loads(text)
    except ValueError:
        pass
    return resp.status, text


def multipart(fields, files):
    boundary = 'lll547' + uuid.uuid4().hex
    out = b''
    for name, value in fields.items():
        out += f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
    for name, (filename, data) in files.items():
        out += (f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"; filename="{filename}"\r\n'
                f'Content-Type: text/plain\r\n\r\n').encode() + data + b'\r\n'
    return out + f'--{boundary}--\r\n'.encode(), f'multipart/form-data; boundary={boundary}'


def leaked(text):
    text = text if isinstance(text, str) else json.dumps(text)
    return [s for s in SECRETS if s in text]


def run(api, board, su, binary, workdir, cli_env=None, evidence=None):
    """evidence: a directory for transcripts of what the grantee saw."""
    rows = []

    def keep(name, text):
        if evidence:
            (Path(evidence) / name).write_text(text if isinstance(text, str) else json.dumps(text, indent=2))

    def check(kind, name, ok, detail=''):
        rows.append((kind, name, bool(ok), detail if not ok else ''))

    def su_call(path, body=None, method=None):
        code, out = call(api, path, body, su, method)
        assert code == 200, (path, code, out)
        return out

    def create(collection, body):
        return su_call(f'/api/collections/{collection}/records', body)

    # --- the board: two teams, two projects in one, rows in every collection ---
    tag = uuid.uuid4().hex[:4].upper()
    ka, kb = 'PA' + tag, 'PB' + tag
    alpha = create('teams', {'key': ka, 'name': 'Project Scope Alpha'})
    beta = create('teams', {'key': kb, 'name': 'beta-secret team'})
    granted = create('projects', {'team': alpha['id'], 'name': 'Granted Project', 'status': 'started'})
    other = create('projects', {'team': alpha['id'], 'name': 'Other Project Q', 'status': 'started'})
    beta_project = create('projects', {'team': beta['id'], 'name': 'BetaProj', 'status': 'started'})
    alpha_label = create('labels', {'team': alpha['id'], 'name': 'alpha-label'})
    create('labels', {'team': beta['id'], 'name': 'beta-label'})
    q1 = create('issues', {'team': alpha['id'], 'project': other['id'], 'title': 'q-secret work', 'state': 'todo'})
    p1 = create('issues', {'team': alpha['id'], 'project': granted['id'], 'title': 'granted work', 'state': 'todo',
                           'labels': [alpha_label['id']], 'blocked_by': [q1['id']]})
    n1 = create('issues', {'team': alpha['id'], 'title': 'noproj-secret work', 'state': 'todo', 'blocked_by': [p1['id']]})
    b1 = create('issues', {'team': beta['id'], 'project': beta_project['id'], 'title': 'beta-secret work', 'state': 'todo'})
    for issue, body in [(p1, 'granted comment'), (q1, 'q-secret comment'), (n1, 'noproj-secret comment'),
                        (b1, 'beta-secret comment')]:
        create('comments', {'issue': issue['id'], 'body': body})
    create('webhooks', {'team': alpha['id'], 'url': 'http://127.0.0.1:9/q-secret-hook'})
    create('docs', {'team': alpha['id'], 'slug': 'alpha-doc-' + tag.lower(), 'title': 'alpha doc secret', 'kind': 'wiki',
                    'body': 'alpha doc secret body'})
    raw, ctype = multipart({}, {'attachments+': ('qsecret.txt', b'q-secret file')})
    code, out = call(api, f"/api/collections/issues/records/{q1['id']}", token=su, method='PATCH', raw=raw, content_type=ctype)
    assert code == 200, out
    q_file = out['attachments'][-1]

    def person(name, **access):
        body = {'name': name, 'email': f'{name}@example.test', 'password': 'pw12345678', 'passwordConfirm': 'pw12345678',
                'kind': 'person', **access}
        rec = create('members', body)
        code, auth = call(api, '/api/collections/members/auth-with-password',
                          {'identity': body['email'], 'password': body['password']})
        assert code == 200, auth
        return rec, auth['token']

    def bot_token(rec):
        return su_call(f"/api/collections/members/impersonate/{rec['id']}", {'duration': 3600})['token']

    # A full member of ALPHA: the control, and the one who claims, asks and
    # records evidence on the hidden issue.
    mate, mate_tok = person('mate-' + tag.lower(), scope='teams', teams=[alpha['id']], mode='rw')
    for path, body in [(f"/api/lll/issues/{q1['id']}/claim", {}),
                       (f"/api/lll/issues/{q1['id']}/asks", {'question': 'q-secret question?'}),
                       (f"/api/lll/issues/{q1['id']}/evidence", {'command': 'q-secret check', 'exit_code': 0})]:
        code, out = call(api, path, body, mate_tok)
        assert code == 200, (path, out)

    beta_mate, beta_tok = person('betamate-' + tag.lower(), scope='teams', teams=[beta['id']], mode='rw')
    # The grantee: no team, one project.
    guest, tok = person('pguest-' + tag.lower(), scope='teams', teams=[], mode='rw')
    code, after = call(api, f"/api/collections/members/records/{guest['id']}", {'projects': [granted['id']]}, su, 'PATCH')
    mode = 'project-grant'
    if code != 200 or after.get('projects') != [granted['id']]:
        # No members.projects: share the project the only way there is.
        mode = 'baseline'
        su_call(f"/api/collections/members/records/{guest['id']}", {'teams': [alpha['id']]}, 'PATCH')
    # Its bot, created by the server administrator with the same grant.
    bot_body = {'name': 'bot-pguest-' + tag.lower(), 'email': f'bot-pguest-{tag.lower()}@example.test',
                'password': 'pw12345678', 'passwordConfirm': 'pw12345678', 'kind': 'bot', 'owner': guest['id'],
                'scope': 'teams', 'mode': 'rw', 'teams': [alpha['id']] if mode == 'baseline' else []}
    if mode != 'baseline':
        bot_body['projects'] = [granted['id']]
    bot = create('members', bot_body)
    btok = bot_token(bot)

    def as_guest(path, body=None, method=None, token=None):
        return call(api, path, body, token or tok, method)

    def ids(path, token=None):
        code, out = as_guest(path, token=token)
        if code != 200:
            return code, None
        return code, [i['id'] for i in out['items']]

    def q(filter_):
        return '?' + urllib.parse.urlencode({'filter': filter_, 'perPage': 200})

    # --- control: the hidden rows exist and a full member reads them ---
    check('control', 'a full ALPHA member lists q-secret and noproj-secret issues',
          {q1['id'], n1['id']} <= set(i['id'] for i in call(api, '/api/collections/issues/records', token=mate_tok)[1]['items']))
    check('control', 'a full ALPHA member reads the ALPHA doc',
          call(api, '/api/collections/docs/records', token=mate_tok)[1].get('totalItems', 0) >= 1)

    # --- allow: everything the grant must make work ---
    code, listed = ids('/api/collections/issues/records')
    check('allow', 'issues list shows the granted project issue', listed is not None and p1['id'] in listed, f'{code} {listed}')
    check('allow', 'view the granted issue', as_guest(f"/api/collections/issues/records/{p1['id']}")[0] == 200)
    code, out = as_guest(f"/api/collections/issues/records/{p1['id']}?expand=project,labels,team")
    check('allow', 'expand project, labels and team on the granted issue',
          code == 200 and out.get('expand', {}).get('project', {}).get('name') == 'Granted Project'
          and out['expand'].get('team', {}).get('key') == ka and out['expand'].get('labels'), f'{code} {out}')
    code, made = as_guest('/api/collections/issues/records',
                          {'team': alpha['id'], 'project': granted['id'], 'title': 'guest made', 'state': 'todo'})
    check('allow', 'create an issue in the granted project', code == 200, f'{code} {made}')
    code, out = as_guest(f"/api/collections/issues/records/{p1['id']}", {'title': 'granted edited'}, 'PATCH')
    check('allow', 'edit the granted issue', code == 200, f'{code} {out}')
    code, out = as_guest(f"/api/collections/issues/records/{p1['id']}", {'labels': [alpha_label['id']]}, 'PATCH')
    check('allow', "set the team's label on the granted issue", code == 200, f'{code} {out}')
    code, out = as_guest('/api/collections/comments/records', {'issue': p1['id'], 'body': 'guest comment'})
    check('allow', 'comment on the granted issue', code == 200, f'{code} {out}')
    code, out = ids('/api/collections/comments/records')
    check('allow', "list the granted issue's comments", code == 200 and out, f'{code} {out}')
    code, out = as_guest(f"/api/lll/issues/{p1['id']}/claim", {})
    check('allow', 'claim the granted issue', code == 200, f'{code} {out}')
    held = out.get('claim_id', 'none') if isinstance(out, dict) else 'none'
    code, out = ids('/api/collections/claims/records')
    check('allow', 'list its own claim', code == 200 and out, f'{code} {out}')
    code, out = as_guest(f"/api/lll/issues/{p1['id']}/release", {'claim_id': held})
    check('allow', 'release the granted issue', code == 200, f'{code} {out}')
    code, out = as_guest(f"/api/lll/issues/{p1['id']}/asks", {'question': 'guest question?'})
    check('allow', 'ask on the granted issue', code == 200, f'{code} {out}')
    code, out = ids('/api/collections/asks/records')
    check('allow', "list the granted issue's asks", code == 200 and out, f'{code} {out}')
    code, out = as_guest(f"/api/lll/issues/{p1['id']}/evidence", {'command': 'guest check', 'exit_code': 0})
    check('allow', 'record evidence on the granted issue', code == 200, f'{code} {out}')
    code, out = ids('/api/collections/evidence/records')
    check('allow', "list the granted issue's evidence", code == 200 and out, f'{code} {out}')
    code, out = as_guest(f"/api/lll/issues/{p1['id']}/refs", {'ref': 'https://example.test/pr/547'})
    check('allow', 'add a reference to the granted issue', code == 200, f'{code} {out}')
    raw, ctype = multipart({}, {'attachments+': ('guest.txt', b'guest file')})
    code, out = call(api, f"/api/collections/issues/records/{p1['id']}", token=tok, method='PATCH', raw=raw, content_type=ctype)
    check('allow', 'attach a file to the granted issue', code == 200 and out.get('attachments'), f'{code} {out}')
    p_file = out['attachments'][-1] if code == 200 and out.get('attachments') else 'none'
    file_token = as_guest('/api/files/token', {}, 'POST')[1].get('token', '')
    code, _ = call(api, f"/api/files/issues/{p1['id']}/{p_file}?token={file_token}", content_type='text/plain')
    check('allow', "download the granted issue's attachment", code == 200, str(code))
    code, out = as_guest('/api/collections/teams/records')
    check('allow', 'the team record: key and name',
          code == 200 and [(t['key'], t['name']) for t in out['items']] == [(ka, 'Project Scope Alpha')], f'{code} {out}')
    code, out = as_guest('/api/collections/labels/records')
    check('allow', "the team's labels", code == 200 and [l['name'] for l in out['items']] == ['alpha-label'], f'{code} {out}')
    code, out = as_guest('/api/collections/projects/records')
    check('allow', 'exactly the granted project', code == 200 and [p['name'] for p in out['items']] == ['Granted Project'],
          f'{code} {out}')
    code, out = as_guest('/api/collections/audit_events/records?perPage=200')
    check('allow', "the granted issue's activity", code == 200 and any(e['issue'] == p1['id'] for e in out['items']),
          f'{code} {out}')
    code, out = ids('/api/collections/issues/records', token=btok)
    check('allow', "the grantee's bot reads the granted issue", out is not None and p1['id'] in out, f'{code} {out}')
    code, out = as_guest(f"/api/lll/issues/{p1['id']}/claim", {}, token=btok)
    check('allow', "the grantee's bot claims the granted issue", code == 200, f'{code} {out}')
    held = out.get('claim_id', 'none') if isinstance(out, dict) else 'none'
    as_guest(f"/api/lll/issues/{p1['id']}/release", {'claim_id': held}, token=btok)
    code, out = call(api, f"/api/collections/issues/records/{p1['id']}", {'assignee': guest['id']}, mate_tok, 'PATCH')
    check('allow', 'a teammate assigns the granted issue to the grantee', code == 200, f'{code} {out}')
    call(api, f"/api/collections/issues/records/{p1['id']}", {'assignee': ''}, mate_tok, 'PATCH')
    code, out = as_guest('/api/lll/access')
    teams = out.get('teams', []) if isinstance(out, dict) else []
    projects = out.get('projects', []) if isinstance(out, dict) else []
    check('allow', '/api/lll/access names the granted project and its team',
          code == 200 and [p.get('name') for p in projects] == ['Granted Project'] and [t['key'] for t in teams] == [ka],
          f'{code} {out}')

    # The permissions API (an operator's) shows the grant and keeps it
    # across a team-role change.
    code, snap = call(api, f"/api/lll/permissions/{guest['id']}", token=su)
    check('allow', 'the permissions snapshot names the project grant',
          code == 200 and [p.get('name') for p in snap.get('projects', [])] == ['Granted Project'], f'{code} {snap}')
    if code == 200:
        code, plan = call(api, f"/api/lll/permissions/{guest['id']}", {'revision': snap['revision'], 'team': beta['id'],
                                                                         'role': 'viewer'}, su)
        check('refuse', 'a Viewer team role that would make the project grant read-only',
              code == 400 and 'project grants' in str(plan), f'{code} {plan}')
        code, plan = call(api, f"/api/lll/permissions/{guest['id']}", {'revision': snap['revision'], 'team': beta['id'],
                                                                         'role': 'editor'}, su)
        code2, plan2 = call(api, f"/api/lll/permissions/{guest['id']}", {'revision': plan.get('after', {}).get('revision', ''),
                                                                           'team': beta['id'], 'role': 'none'}, su)
        stored = su_call(f"/api/collections/members/records/{guest['id']}")
        check('allow', 'a team-role change keeps the project grant',
              code == 200 and code2 == 200 and stored.get('projects') == [granted['id']] and stored.get('teams') == [],
              f'{code} {code2} {plan2} {stored.get("projects")} {stored.get("teams")}')

    # --- refuse: the rest of the team, and the other team ---
    for name, issue in [('another project', q1), ('no project', n1), ('another team', b1)]:
        check('refuse', f'view an issue in {name}: 404',
              as_guest(f"/api/collections/issues/records/{issue['id']}")[0] == 404)
        # The same title: a 200 still shows the write, and on the baseline
        # the hidden title must survive for the checks below.
        check('refuse', f'edit an issue in {name}: 404',
              as_guest(f"/api/collections/issues/records/{issue['id']}", {'title': issue['title']}, 'PATCH')[0] == 404)
        for route, body in [('claim', {}), ('release', {'claim_id': 'x'}), ('renew', {'claim_id': 'x'}),
                            ('close', {'claim_id': ''}), ('asks', {'question': 'x?'}),
                            ('evidence', {'command': 'x', 'exit_code': 0}), ('refs', {'ref': 'https://example.test/x'}),
                            ('assignment', {'claim_id': '', 'fields': {'assignee': ''}})]:
            code, out = as_guest(f"/api/lll/issues/{issue['id']}/{route}", body)
            check('refuse', f'/api/lll/.../{route} on an issue in {name}: 404', code == 404 and not leaked(out),
                  f'{code} {out}')
        code, out = as_guest('/api/collections/comments/records', {'issue': issue['id'], 'body': 'x'})
        check('refuse', f'comment on an issue in {name}', code in (400, 403, 404) and not leaked(out), f'{code} {out}')
        code, _ = call(api, f"/api/files/issues/{issue['id']}/{q_file}?token={file_token}", content_type='text/plain')
        check('refuse', f"download an attachment of an issue in {name}", code == 404, str(code))
    hidden = {q1['id'], n1['id'], b1['id'], other['id'], beta['id'], beta_project['id']}
    for collection in ['issues', 'comments', 'claims', 'asks', 'evidence', 'audit_events', 'projects', 'labels', 'teams',
                       'docs', 'webhooks', 'favorites', 'views']:
        code, out = as_guest(f'/api/collections/{collection}/records?perPage=200')
        items = out.get('items', []) if isinstance(out, dict) else []
        # The row itself, or the issue, team or project it belongs to. A
        # visible issue's stored relation ids (blocked_by) are not a leak.
        owners = {i.get(k) for i in items for k in ('id', 'issue', 'team', 'project') if isinstance(i.get(k), str)}
        check('refuse', f'{collection} list carries no other project or team',
              code in (200, 403) and not leaked(out) and not (owners & hidden), f'{code} {leaked(out)} {owners & hidden}')
    for f in [f'project = "{other["id"]}"', 'title ~ "secret"', 'project.name ~ "Other"', 'blocked_by.title ?~ "q-secret"',
              'issues_via_blocked_by.title ?~ "noproj"', f'team = "{beta["id"]}"', 'comments_via_issue.body ?~ "secret"',
              'labels.name ?~ "beta"']:
        code, out = as_guest('/api/collections/issues/records' + q(f))
        n = out.get('totalItems') if isinstance(out, dict) else None
        check('refuse', f'filter {f}: nothing or refused', code == 403 or (code == 200 and n == 0), f'{code} {n}')
    code, out = as_guest(f"/api/collections/issues/records/{p1['id']}?expand=blocked_by,issues_via_blocked_by")
    check('refuse', 'expand from the granted issue into hidden issues', code == 200 and not leaked(out), f'{code} {leaked(out)}')
    code, out = as_guest('/api/collections/comments/records' + q(f'issue = "{q1["id"]}"'))
    check('refuse', 'filter comments by a hidden issue id', code == 200 and out.get('totalItems') == 0, f'{code} {out}')
    for name, record in [('project', other), ('team', beta)]:
        path = 'projects' if name == 'project' else 'teams'
        check('refuse', f'view the other {name}: 404', as_guest(f"/api/collections/{path}/records/{record['id']}")[0] == 404)
    check('refuse', 'view the doc list: nothing', as_guest('/api/collections/docs/records')[1].get('totalItems') == 0)
    # Writes outside the grant.
    for what, body in [('no project', {}), ('another project', {'project': other['id']}),
                       ('another team', {'team': beta['id'], 'project': beta_project['id']})]:
        code, out = as_guest('/api/collections/issues/records', {'team': alpha['id'], 'title': 'x', 'state': 'todo', **body})
        check('refuse', f'create an issue in {what}', code in (400, 403, 404), f'{code} {out}')
    for what, body in [('another project', {'project': other['id']}), ('no project', {'project': ''}),
                       ('another team', {'team': beta['id'], 'project': beta_project['id']})]:
        code, out = as_guest(f"/api/collections/issues/records/{p1['id']}", body, 'PATCH')
        check('refuse', f'move the granted issue to {what}', code in (400, 403, 404) and not leaked(out), f'{code} {out}')
    for what, project in [('another project', other['id']), ('no project', '')]:
        code, out = as_guest(f"/api/lll/issues/{p1['id']}/assignment", {'claim_id': '', 'fields': {'assignee': '', 'project': project}})
        check('refuse', f'move the granted issue to {what} through /assignment', code in (400, 403, 404) and not leaked(out),
              f'{code} {out}')
    code, out = as_guest(f"/api/collections/members/records/{guest['id']}", {'projects+': [other['id']]}, 'PATCH')
    check('refuse', 'widen its own projects with projects+', code in (400, 403, 404), f'{code} {out}')
    # Empty values: a member with no project grant, on an issue with no
    # project, must not match "no grant = no project".
    code, out = ids('/api/collections/issues/records', token=beta_tok)
    check('refuse', 'a BETA-only member with no project grant reads no ALPHA issue',
          out is not None and not ({p1['id'], q1['id'], n1['id']} & set(out)), f'{code} {out}')
    code, out = call(api, '/api/collections/audit_events/records?perPage=200', token=beta_tok)
    check('refuse', 'a BETA-only member reads no ALPHA activity', code == 200 and not any(
        e.get('team') == alpha['id'] for e in out.get('items', [])), str(out)[:300])
    code, out = call(api, '/api/collections/members/records?perPage=200', token=beta_tok)
    check('refuse', 'a BETA-only member does not see the project grantee', code == 200 and guest['name'] not in str(out), str(out)[:300])
    # A keyed create the grantee made, moved out of its project by a
    # teammate: replaying the key must not hand the moved issue back.
    keyed = {'team': alpha['id'], 'project': granted['id'], 'title': 'keyed then moved', 'state': 'todo'}
    code, made = call(api, '/api/collections/issues/records', keyed, tok, headers={'Idempotency-Key': 'k547-' + tag})
    if code == 200:
        call(api, f"/api/collections/issues/records/{made['id']}", {'project': other['id'], 'title': 'q-secret moved'}, mate_tok, 'PATCH')
    code, out = call(api, '/api/collections/issues/records', keyed, tok, headers={'Idempotency-Key': 'k547-' + tag})
    check('refuse', 'replaying a create key of an issue moved out of the project', code != 200 and not leaked(out),
          f'{code} {out}')
    code, out = as_guest(f"/api/collections/issues/records/{p1['id']}", {'blocked_by+': [n1['id']]}, 'PATCH')
    check('refuse', 'link the granted issue to a hidden issue', code in (400, 404) and not leaked(out), f'{code} {out}')
    code, out = as_guest('/api/collections/issues/records',
                         {'team': alpha['id'], 'project': granted['id'], 'title': 'x', 'state': 'todo', 'parent': n1['id']})
    check('refuse', 'create a child of a hidden issue', code in (400, 404) and not leaked(out), f'{code} {out}')
    for collection, body in [('projects', {'team': alpha['id'], 'name': 'guest project', 'status': 'started'}),
                             ('labels', {'team': alpha['id'], 'name': 'guest-label'}),
                             ('docs', {'team': alpha['id'], 'slug': 'g', 'title': 'g', 'kind': 'wiki', 'body': 'g'}),
                             ('webhooks', {'team': alpha['id'], 'url': 'http://127.0.0.1:9/x'})]:
        code, out = as_guest(f'/api/collections/{collection}/records', body)
        check('refuse', f'create {collection} in the team', code in (400, 403, 404), f'{code} {out}')
    code, out = as_guest(f"/api/collections/projects/records/{granted['id']}", {'name': 'renamed'}, 'PATCH')
    check('refuse', 'rename the granted project (team-level write)', code in (400, 403, 404), f'{code} {out}')
    code, out = as_guest(f"/api/collections/members/records/{guest['id']}", {'projects': [granted['id'], other['id']]}, 'PATCH')
    check('refuse', 'widen its own projects', code in (400, 403, 404), f'{code} {out}')
    code, out = as_guest('/api/collections/members/records', {
        'name': 'bot-wider-' + tag.lower(), 'email': f'bot-wider-{tag.lower()}@example.test', 'password': 'pw12345678',
        'passwordConfirm': 'pw12345678', 'kind': 'bot', 'owner': guest['id'], 'scope': 'teams', 'mode': 'rw',
        'teams': [], 'projects': [other['id']]})
    check('refuse', 'create a bot granted another project', code in (400, 403, 404), f'{code} {out}')
    code, out = call(api, f"/api/collections/issues/records/{n1['id']}", {'assignee': guest['id']}, mate_tok, 'PATCH')
    check('refuse', 'a teammate assigns a hidden issue to the grantee', code in (400, 403), f'{code} {out}')
    # LLL-551 for a project grant: members who can read a granted project
    # are on its roster; a member of another team is not.
    code, out = call(api, '/api/collections/members/records?perPage=200', token=tok)
    names = [m['name'] for m in out.get('items', [])] if code == 200 else []
    check('allow', 'roster: itself, its bot and a teammate who reads the project',
          {guest['name'], bot['name'], mate['name']} <= set(names), f'{code} {names}')
    check('refuse', 'roster: a member of another team is hidden', code == 200 and beta_mate['name'] not in names, f'{names}')
    check('refuse', 'roster: no email but its own', code == 200 and all(
        m.get('email', '') in ('', guest['email']) for m in out.get('items', [])), str(out)[:300])
    code, out = ids('/api/collections/issues/records', token=btok)
    check('refuse', "the grantee's bot reads no hidden issue", out is not None and not ({q1['id'], n1['id'], b1['id']} & set(out)),
          f'{code} {out}')

    # --- realtime: hidden writes never arrive ---
    events, ready = [], threading.Event()

    def listen():
        try:
            resp = urllib.request.urlopen(urllib.request.Request(api + '/api/realtime'), timeout=12)
            client = None
            while client is None:
                line = resp.readline().decode()
                if line.startswith('data:'):
                    client = json.loads(line[5:])['clientId']
            call(api, '/api/realtime', {'clientId': client, 'subscriptions': ['issues/*', 'comments/*', 'claims/*']}, tok)
            ready.set()
            end = time.monotonic() + 6
            while time.monotonic() < end:
                line = resp.readline().decode()
                if line.startswith('data:'):
                    events.append(line[5:])
        except Exception as e:  # the read times out once the writes stop
            events.append(f'listener: {e}')
        finally:
            ready.set()

    thread = threading.Thread(target=listen, daemon=True)
    thread.start()
    ready.wait(10)
    time.sleep(.5)
    # Plain calls: on the baseline the grantee's refused-delete checks
    # really deleted some of these.
    call(api, f"/api/collections/issues/records/{q1['id']}", {'title': 'q-secret renamed'}, su, 'PATCH')
    call(api, f"/api/collections/issues/records/{n1['id']}", {'title': 'noproj-secret renamed'}, su, 'PATCH')
    call(api, '/api/collections/comments/records', {'issue': q1['id'], 'body': 'q-secret live comment'}, su)
    su_call(f"/api/collections/issues/records/{p1['id']}", {'title': 'granted live'}, 'PATCH')
    thread.join(15)
    stream = '\n'.join(events)
    check('allow', 'realtime delivers the granted issue', 'granted live' in stream, stream[:300])
    check('refuse', 'realtime delivers nothing of other projects', not leaked(stream), str(leaked(stream)))

    # The board's own live stream, as the grantee's member cookie.
    if board:
        out_path = Path(workdir) / f'events-{tag}.log'
        with out_path.open('w') as handle:
            proc = subprocess.Popen(['curl', '-sN', '-H', f'Cookie: lll_board={tok}', f'{board}/events?team={ka}'],
                                    stdout=handle, stderr=subprocess.DEVNULL, start_new_session=True)
            try:
                time.sleep(1.5)
                call(api, f"/api/collections/issues/records/{q1['id']}", {'title': 'q-secret board live'}, su, 'PATCH')
                call(api, '/api/collections/comments/records', {'issue': q1['id'], 'body': 'q-secret board comment'}, su)
                su_call(f"/api/collections/issues/records/{p1['id']}", {'title': 'granted board live'}, 'PATCH')
                deadline = time.monotonic() + 10
                while 'granted board live' not in out_path.read_text(errors='replace') and time.monotonic() < deadline:
                    time.sleep(.2)
                time.sleep(1)
            finally:
                proc.terminate()
        live = out_path.read_text(errors='replace')
        keep('board-events-stream.txt', live)
        check('allow', 'board live stream delivers the granted issue', 'granted board live' in live, live[-300:])
        check('refuse', 'board live stream carries no other project', not leaked(live), str(leaked(live)))

    # LLL-915 (owner decision 2026-12-07): closing a parent with open
    # descendants stays refused, but the refusal counts only descendants the
    # caller reads and says "and others you cannot see" with no number.
    gp = create('issues', {'team': alpha['id'], 'project': granted['id'], 'title': 'granted parent', 'state': 'todo'})
    seen_child = create('issues', {'team': alpha['id'], 'project': granted['id'], 'title': 'granted child',
                                   'state': 'todo', 'parent': gp['id']})
    for n in range(2):
        create('issues', {'team': alpha['id'], 'project': other['id'], 'parent': gp['id'],
                          'title': f'q-child-secret {n}', 'state': 'todo'})
    def no_hidden_count(text):
        return '3 open' not in text and '2 open' not in text and not leaked(text)
    code, out = as_guest(f"/api/collections/issues/records/{gp['id']}", {'state': 'done'}, 'PATCH')
    text = json.dumps(out)
    check('refuse', 'closing a parent with hidden open children is refused, counting only the visible one',
          code == 409 and '1 open descendant(s) and others you cannot see' in text and no_hidden_count(text),
          f'{code} {text}')
    code, out = as_guest(f"/api/lll/issues/{gp['id']}/close", {'claim_id': ''})
    text = json.dumps(out)
    check('refuse', '/close on a parent with hidden open children gives no hidden count',
          code == 409 and 'others you cannot see' in text and no_hidden_count(text), f'{code} {text}')
    su_call(f"/api/collections/issues/records/{seen_child['id']}", {'state': 'done'}, 'PATCH')
    code, out = as_guest(f"/api/collections/issues/records/{gp['id']}", {'state': 'done'}, 'PATCH')
    text = json.dumps(out)
    check('refuse', 'closing a parent whose only open children are hidden is refused without a number',
          code == 409 and 'open descendants you cannot see' in text and no_hidden_count(text), f'{code} {text}')
    code, out = call(api, f"/api/collections/issues/records/{gp['id']}", {'state': 'done'}, mate_tok, 'PATCH')
    text = json.dumps(out)
    check('control', 'a teammate who reads the children gets the full count', code == 409 and '2 open descendant(s)' in text
          and 'cannot see' not in text, f'{code} {text}')

    # --- the CLI, as the grantee ---
    def lll(*args, token=tok):
        env = dict(cli_env or {}, LLL_URL=api, LLL_TOKEN=token, LLL_TEAM=ka)
        done = subprocess.run([binary, *args], cwd=workdir, env=env, capture_output=True, text=True, timeout=60)
        out = done.stdout + done.stderr
        keep('cli-' + '-'.join(a.strip('-').replace('/', '_') for a in args)[:80] + '.txt',
             f"$ LLL_TEAM={ka} lll {' '.join(args)}   # as {guest['name']}\n{out}exit {done.returncode}\n")
        return done.returncode, out

    for args in [('issue', 'list'), ('issue', 'list', '--json'), ('search', 'secret'), ('search', 'work'),
                 ('activity', '--json'), ('project', 'list'), ('label', 'list'), ('doc', 'list'), ('claim', 'list', '--json'),
                 ('comment', 'list', '--json')]:
        code, out = lll(*args)
        check('refuse', f"cli lll {' '.join(args)}: no other project's data", not leaked(out), f'{code} {leaked(out)}')
    target = Path(workdir) / ('export-' + tag)
    code, out = lll('export', str(target))
    exported = out + ''.join(f.read_text(errors='replace') for f in target.rglob('*') if f.is_file())
    check('refuse', "cli lll export: no other project's data", not leaked(exported), f'{code} {leaked(exported)}')
    check('allow', 'cli lll export writes the granted issue', code == 0 and 'granted' in exported, f'{code} {out[:200]}')
    code, out = lll('issue', 'list')
    check('allow', 'cli lll issue list shows the granted issue', code == 0 and 'granted' in out, f'{code} {out[:300]}')
    code, out = lll('whoami')
    check('allow', 'cli lll whoami names the project grant', code == 0 and 'Granted Project' in out, f'{code} {out}')
    code, out = lll('issue', 'view', f"{ka}-{q1['number']}")
    check('refuse', 'cli lll issue view of a hidden issue fails', code != 0 and not leaked(out), f'{code} {out[:300]}')

    # --- the board, as the grantee's member cookie ---
    if board:
        def page(path):
            code, body = call(board, path, headers={'Cookie': 'lll_board=' + tok}, content_type='text/plain')
            keep('board' + path.replace('/', '_').replace('?', '_').replace('&', '_').replace('=', '-')[:80] + '.txt',
                 f'GET {path}   # cookie of {guest["name"]}\nstatus {code}\n\n{body if isinstance(body, str) else json.dumps(body)}')
            return code, body

        code, body = page(f'/t/{ka}/?raw')
        check('allow', 'board team page lists the granted issue', code == 200 and 'granted' in str(body), f'{code} {str(body)[:200]}')
        for path in [f'/t/{ka}/', f'/t/{ka}/?raw', f'/t/{ka}/issues?raw', f'/t/{ka}/docs?raw', f'/t/{ka}/search?q=secret&raw',
                     f'/t/{ka}/search?q=work&raw', f"/t/{ka}/issue/{ka}-{q1['number']}?raw",
                     f"/t/{ka}/issue/{ka}-{n1['number']}", f'/t/{kb}/?raw', f'/t/{ka}/projects?raw']:
            code, body = page(path)
            check('refuse', f'board {path}: no other project or team', not leaked(str(body)), f'{code} {leaked(str(body))}')

    # Last: on the baseline a refused delete really deletes, and every
    # check above needs the hidden rows in place.
    for name, issue in [('another project', q1), ('no project', n1), ('another team', b1)]:
        check('refuse', f'delete an issue in {name}: 404',
              as_guest(f"/api/collections/issues/records/{issue['id']}", method='DELETE')[0] == 404)
    return mode, rows


def report(mode, rows):
    lines = [f'mode: {mode}', '']
    for kind, name, ok, detail in rows:
        lines.append(f"{'PASS' if ok else 'FAIL'}  {kind:7}  {name}" + (f'  -- {detail[:300]}' if detail else ''))
    failed = [r for r in rows if not r[2]]
    lines += ['', f'{len(rows) - len(failed)} passed, {len(failed)} failed']
    return '\n'.join(lines), failed
