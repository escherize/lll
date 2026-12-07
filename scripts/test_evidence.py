#!/usr/bin/env python3
"""Evidence on an issue, through the CLI (LLL-437).

Runs against the isolated e2e service in a team of its own. An evidence
entry is one command that was run for an issue: the command, its exit code
and optionally one file it produced. Covers: recording one separately and at
close, the artifact round trip, the list, the view in every form, the audit
log, who it is attributed to, and that nothing rewrites an entry.
"""
from allowed_login import confirm_admin  # LLL-910: scripted admin commands are confirmed
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

binary, api = sys.argv[1:]
env = dict(os.environ, LLL_URL=api, LLL_TEAM='EVID')
env.pop('LLL_AGENT', None)


def invoke(*args, stdin=None, timeout=30, text=True):
    return subprocess.run([binary, *confirm_admin(args)], env=env, capture_output=True,
                          text=text, timeout=timeout, input=stdin,
                          stdin=None if stdin is not None else subprocess.DEVNULL)


def run(*args):
    result = invoke(*args)
    assert result.returncode == 0, (args, result.stdout, result.stderr)
    return result.stdout


def refused(code, *args):
    result = invoke(*args)
    assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
    return result


def create(title, *extra):
    return f"EVID-{json.loads(run('issue', 'create', title, '--json', *extra))['number']}"


def entries(key):
    listed = json.loads(run('issue', 'evidence', key, '--json'))
    assert listed['totalItems'] == len(listed['items']), listed
    return listed['items']


def api_call(method, path, body=None):
    args = ['api', method, path] + (['--body', json.dumps(body)] if body is not None else [])
    result = invoke(*args)
    assert result.returncode == 0, result
    return result.stderr.split()[0], json.loads(result.stdout or 'null')


def superuser(method, path, body):
    """A request as the e2e service's superuser: (status, decoded body)."""
    def send(url, payload, token=''):
        headers = {'Content-Type': 'application/json'}
        if token:
            headers['Authorization'] = token
        request = urllib.request.Request(url, data=json.dumps(payload).encode(), headers=headers, method=method if token else 'POST')
        try:
            with urllib.request.urlopen(request, timeout=15) as response:
                return response.status, json.loads(response.read() or 'null')
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or 'null')
    status, login = send(api + '/api/collections/_superusers/auth-with-password',
                         {'identity': 'admin@local.dev', 'password': 'admin-local-123'})
    assert status == 200, login
    return send(api + path, body, login['token'])


run('team', 'create', '--key', 'EVID', '-n', 'Evidence')
bare, proven, closing = create('Nothing was run'), create('Proven separately'), create('Proven at close')
me = json.loads(run('issue', 'view', bare, '--json'))['creator']

# --- nothing recorded: the list is empty and says so off stdout ---
assert entries(bare) == []
plain = invoke('issue', 'evidence', bare)
assert plain.returncode == 0 and plain.stdout == '' and 'no evidence' in plain.stderr, plain
assert json.loads(run('issue', 'view', bare, '--json'))['evidence'] == []
assert 'Evidence' not in run('issue', 'view', bare)

# --- an entry is the command and its exit code; neither is assumed ---
for args, said in (
    (('--command', 'mise run test'), '--exit-code N'),
    (('--exit-code', '0'), 'name the command that ran with --command'),
    (('--command', 'mise run test', '--exit-code', 'passed'), 'must be an integer'),
    (('--command', '  ', '--exit-code', '0'), 'needs the command'),
    (('--command', 'true', '--exit-code', '0', '--artifact', '/nonexistent/lll-437.log'), 'opening artifact'),
):
    result = invoke('issue', 'evidence', proven, *args)
    assert result.returncode != 0 and said in result.stderr and result.stdout == '', (args, result)
assert entries(proven) == [], 'a refused entry was recorded'

# --- record one, with the file it produced; --json is the entry ---
with tempfile.TemporaryDirectory(prefix='lll-437-') as directory:
    log = os.path.join(directory, 'test.log')
    payload = b'ok  \tgopb\t91.2s\n\x00\xff binary too\n'
    with open(log, 'wb') as f:
        f.write(payload)
    first = json.loads(run('issue', 'evidence', proven, '--command', 'mise run test', '--exit-code', '0',
                           '--artifact', log, '--agent', 'wt-a', '--json'))
assert first['command'] == 'mise run test' and first['exit_code'] == 0 and first['agent'] == 'wt-a', first
assert first['member'] == me and first['member_name'] and first['created'].endswith('Z') and 'T' in first['created'], first
assert first['artifact'].startswith('test') and first['artifact'].endswith('.log'), first
# The artifact comes back byte for byte.
got = invoke('issue', 'evidence', proven, '--download', first['id'], text=False)
assert got.returncode == 0 and got.stdout == payload, got
# A failing run is evidence too: recorded, not refused.
out = run('issue', 'evidence', proven, '--command', 'mise run gate', '--exit-code', '2')
assert 'Recorded evidence' in out and f'on {proven}' in out and 'exit 2: mise run gate' in out, out
second = entries(proven)[1]
assert second['exit_code'] == 2 and second['artifact'] == '' and second['agent'] == '', second
assert 'has no artifact' in refused(3, 'issue', 'evidence', proven, '--download', second['id']).stderr
assert 'no evidence nope' in refused(3, 'issue', 'evidence', proven, '--download', 'nope').stderr

# --- the read side: the list, and the view in every form ---
assert [e['id'] for e in entries(proven)] == [first['id'], second['id']], 'oldest first'
listed = run('issue', 'evidence', proven)
assert f"{first['id']} exit 0: mise run test [artifact {first['artifact']}]" in listed and '(agent wt-a)' in listed, listed
assert f"{second['id']} exit 2: mise run gate" in listed, listed
view = run('issue', 'view', proven)
assert 'Evidence:' in view and f"{first['id']} exit 0: mise run test" in view and f"{second['id']} exit 2: mise run gate" in view, view
raw = run('issue', 'view', proven, '--raw')
assert f"- **Evidence:** {first['id']} exit 0: mise run test" in raw and f"- **Evidence:** {second['id']} exit 2" in raw, raw
shown = json.loads(run('issue', 'view', proven, '--json'))
assert [e['id'] for e in shown['evidence']] == [first['id'], second['id']], shown['evidence']
assert shown['evidence'][0] == first, (shown['evidence'][0], first)
assert entries(bare) == [], 'evidence leaked to another issue'

# --- the server's rule can read it: a filter through the back-relation ---
team_filter = "team.key='EVID'"
status, passing = api_call('GET', f"/api/collections/issues/records?filter=({team_filter}%26%26evidence_via_issue.exit_code?=0)&fields=id")
assert status == '200' and [i['id'] for i in passing['items']] == [shown['id']], (status, passing)

# --- it is attributed to the credential, not the request ---
status, forged = api_call('POST', f"/api/lll/issues/{shown['id']}/evidence",
                          {'command': 'curl -f /health', 'exit_code': 0, 'member': 'someoneelse00000', 'member_name': 'Forged', 'agent': 'wt-b'})
assert status == '200' and forged['member'] == me and forged['member_name'] == first['member_name'] and forged['agent'] == 'wt-b', (status, forged)
# The JSON route refuses an entry that leaves the exit code or command out.
for body in ({'command': 'true'}, {'exit_code': 0}, {'command': '  ', 'exit_code': 0}, {'command': 'true', 'exit_code': 'zero'},
             {'command': 'true', 'exit_code': 0, 'agent': 'not a label'}):
    status, answer = api_call('POST', f"/api/lll/issues/{shown['id']}/evidence", body)
    assert status == '400', (body, status, answer)
assert len(entries(proven)) == 3, 'a refused request recorded evidence'

# --- nothing rewrites an entry: not a member, not a superuser ---
path = f"/api/collections/evidence/records/{first['id']}"
status, _ = api_call('POST', '/api/collections/evidence/records', {'issue': shown['id'], 'command': 'forged', 'exit_code': 0})
assert status in ('400', '403'), status
status, _ = api_call('PATCH', path, {'exit_code': 1, 'command': 'forged'})
assert status in ('403', '404'), status
status, _ = api_call('DELETE', path)
assert status in ('403', '404'), status
status, answer = superuser('PATCH', path, {'exit_code': 1, 'command': 'forged'})
assert status == 403 and 'immutable' in answer['message'], (status, answer)
# Nor create one around the route, where it could name any member.
status, answer = superuser('POST', '/api/collections/evidence/records', {'issue': shown['id'], 'command': 'forged', 'member': me})
assert status == 403, (status, answer)
assert len(entries(proven)) == 3, 'a superuser created evidence around the route'
assert entries(proven)[0] == first, 'an entry changed after it was written'

# --- every entry is in the audit log, with actor and label ---
log = [e for e in json.loads(run('activity', '--json', '--limit', '500'))['items'] if e['collection'] == 'evidence']
assert [(e['action'], e['record'], e['agent']) for e in log] == [
    ('create', first['id'], 'wt-a'), ('create', second['id'], ''), ('create', forged['id'], 'wt-b')], log
assert all(e['actor'] == me and e['issue'] == shown['id'] for e in log), log
assert log[0]['changes']['command']['to'] == 'mise run test' and log[0]['changes']['artifact']['to']['name'] == first['artifact'], log[0]
assert log[1]['changes']['exit_code']['to'] == 2, log[1]
narrated = run('activity', '--limit', '500')
assert 'recorded evidence: exit 0: mise run test' in narrated and 'recorded evidence: exit 2: mise run gate' in narrated, narrated

# --- the multipart form of the route keeps the same rules ---
def multipart(issue_id, fields, files=(), query='', content_type='multipart/form-data'):
    boundary = 'lll437boundary'
    parts = [f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
             for name, value in fields.items()]
    parts += [f'--{boundary}\r\nContent-Disposition: form-data; name="artifact"; filename="{name}"\r\n'
              f'Content-Type: application/octet-stream\r\n\r\n'.encode() + data + b'\r\n' for name, data in files]
    parts.append(f'--{boundary}--\r\n'.encode())
    request = urllib.request.Request(f'{api}/api/lll/issues/{issue_id}/evidence{query}', data=b''.join(parts), method='POST',
                                     headers={'Content-Type': f'{content_type}; boundary={boundary}', 'Authorization': env['LLL_TOKEN']})
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            return response.status, json.loads(response.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or 'null')


form = create('Recorded through a raw form')
form_id = json.loads(run('issue', 'view', form, '--json'))['id']
for fields, files, query in (
    ({'command': 'true'}, (), ''),
    # The exit code is the body's: one in the URL does not count.
    ({'command': 'true'}, (), '?exit_code=0'),
    ({'exit_code': '0'}, (), '?command=true'),
    ({'command': 'true', 'exit_code': 'zero'}, (), ''),
    ({'command': 'true', 'exit_code': '0'}, (('a.log', b'a'), ('b.log', b'b')), ''),
):
    status, answer = multipart(form_id, fields, files, query)
    assert status == 400, (fields, query, status, answer)
assert entries(form) == [], 'a refused form recorded evidence'
# A command that reads as a boolean or a number stays text, and the media
# type is matched without case.
status, stored = multipart(form_id, {'command': 'true', 'exit_code': '0', 'member': 'someoneelse00000'}, (('a.log', b'a'),),
                           content_type='Multipart/Form-Data')
assert status == 200 and stored['command'] == 'true' and stored['exit_code'] == 0 and stored['member'] == me, (status, stored)
assert stored['artifact'].startswith('a') and len(entries(form)) == 1, stored

# --- close with evidence: the entry, then the close ---
for args, said in ((('--evidence', 'mise run gate'), '--exit-code N'), (('--exit-code', '0'), 'with --evidence')):
    result = refused(2, 'issue', 'close', closing, *args)
    assert said in result.stderr and result.stdout == '', result
assert json.loads(run('issue', 'view', closing, '--json'))['state'] == 'todo', 'a refused close closed the issue'
cursor = json.loads(run('activity', '--json', '--limit', '500'))['items'][-1]['seq']
out = run('issue', 'close', closing, '--evidence', 'mise run gate', '--exit-code', '0', '--agent', 'wt-a')
assert f'Closed {closing}' in out and 'Recorded evidence' in out and 'exit 0: mise run gate' in out, out
closed = json.loads(run('issue', 'view', closing, '--json'))
assert closed['state'] == 'done' and [(e['command'], e['exit_code'], e['agent']) for e in closed['evidence']] == [('mise run gate', 0, 'wt-a')], closed
trail = [(e['collection'], e['action']) for e in json.loads(run('activity', '--json', '--since', str(cursor)))['items']]
assert trail == [('evidence', 'create'), ('issues', 'update')], trail
# A done issue still takes evidence: a check after the merge.
run('issue', 'evidence', closing, '--command', 'curl -f https://example.test/health', '--exit-code', '0')
assert len(entries(closing)) == 2

# A close with no flags is what it was: done, with no evidence.
run('issue', 'close', bare)
plainly = json.loads(run('issue', 'view', bare, '--json'))
assert plainly['state'] == 'done' and plainly['evidence'] == [], plainly

# When the close is refused, the entry stays and the refusal says so.
asked = create('Evidence, then a refused close')
run('issue', 'ask', asked, 'Ship it?')
result = refused(4, 'issue', 'close', asked, '--evidence', 'mise run test', '--exit-code', '0')
kept = entries(asked)
assert len(kept) == 1 and f"evidence {kept[0]['id']} was recorded on {asked} and stays" in result.stderr, (kept, result.stderr)
assert 'lll issue answer' in result.stderr and result.stdout == '', result
assert json.loads(run('issue', 'view', asked, '--json'))['state'] == 'todo'

# --- `lll watch --activity` carries an entry as it is recorded ---
watched = subprocess.Popen([binary, 'watch', '--activity'], env=env, text=True, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
time.sleep(2)
run('issue', 'evidence', asked, '--command', 'true', '--exit-code', '0', '--agent', 'wt-b')
time.sleep(2)
watched.terminate()
stream = watched.communicate(timeout=10)[0]
assert f'{asked} evidence recorded by' in stream and '(agent wt-b)' in stream, stream

# --- evidence goes with its issue ---
doomed = create('Recorded, then deleted')
gone = json.loads(run('issue', 'evidence', doomed, '--command', 'true', '--exit-code', '0', '--json'))
run('issue', 'delete', doomed, '--yes')
status, _ = api_call('GET', f"/api/collections/evidence/records/{gone['id']}")
assert status == '404', status

print('evidence: record with an artifact, download, list, view, back-relation filter, attribution, immutability, audit, close with evidence, a refused close and watch passed')
