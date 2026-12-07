#!/usr/bin/env python3
"""Asks and the derived needs-human flag, through the CLI (LLL-837).

Runs against the isolated e2e service in a team of its own. An ask is a
question on an issue that a person has to answer; the issue needs a human
exactly while it has an open ask. Covers: asking from stdin, the
--needs-human list, the view, answering, the refused finish and its forced
override with the audit log, the refused delete and its forced override,
and the blocking wait.
"""
from allowed_login import confirm_admin  # LLL-910: scripted admin commands are confirmed
import json
import os
import re
import shlex
import subprocess
import sys
import time

binary, api = sys.argv[1:]
env = dict(os.environ, LLL_URL=api, LLL_TEAM='ASK')
env.pop('LLL_AGENT', None)


def invoke(*args, stdin=None, timeout=30):
    return subprocess.run([binary, *confirm_admin(args)], env=env, capture_output=True,
                          text=True, timeout=timeout, input=stdin,
                          stdin=None if stdin is not None else subprocess.DEVNULL)


def run(*args, stdin=None):
    result = invoke(*args, stdin=stdin)
    assert result.returncode == 0, (args, result.stdout, result.stderr)
    return result.stdout


def refused(code, *args, stdin=None):
    result = invoke(*args, stdin=stdin)
    assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
    return result


def create(title, *extra):
    return f"ASK-{json.loads(run('issue', 'create', title, '--json', *extra))['number']}"


def needing_human(*extra):
    listed = json.loads(run('issue', 'list', '--needs-human', '--json', *extra))
    assert listed['totalItems'] == len(listed['items']), listed
    return {item['key']: item for item in listed['items']}


def api_call(method, path, body=None):
    args = ['api', method, path] + (['--body', json.dumps(body)] if body is not None else [])
    result = invoke(*args)
    assert result.returncode == 0, result
    return result.stderr.split()[0], json.loads(result.stdout or 'null')


run('team', 'create', '--key', 'ASK', '-n', 'Asks')
quiet, asked, later = create('No question here'), create('Needs a decision'), create('Asked in review')

# --- nothing needs a human yet: the list is empty, and says so off stdout ---
assert needing_human() == {}
plain = invoke('issue', 'list', '--needs-human')
assert plain.returncode == 0 and plain.stdout == '' and 'no issues' in plain.stderr, plain

# --- an agent opens an ask with the question on stdin; --json is the ask ---
question = 'Ship behind a flag, or wait for the migration?'
ask = json.loads(run('issue', 'ask', asked, '-b', '-', '--json', '--agent', 'wt-a', stdin=question + '\n'))
assert ask['question'] == question and ask['status'] == 'open', ask
assert ask['agent'] == 'wt-a' and ask['asker'] and ask['asker_name'], ask
assert ask['answer'] == '' and ask['closed'] == '' and ask['created'].endswith('Z') and 'T' in ask['created'], ask
# No pipe: refused instead of hanging, and nothing is asked.
assert 'nothing is piped in' in refused(1, 'issue', 'ask', quiet, '-b', '-').stderr

# --- needs-human is derived: exactly the issues with an open ask ---
listed = needing_human()
assert set(listed) == {asked}, listed
item = listed[asked]
assert item['needs_human'] is True and [a['question'] for a in item['open_asks']] == [question], item
assert item['open_asks'][0]['id'] == ask['id'] and item['open_asks'][0]['agent'] == 'wt-a', item
everything = {i['key']: i for i in json.loads(run('issue', 'list', '--json'))['items']}
assert everything[quiet]['needs_human'] is False and everything[quiet]['open_asks'] == [], everything[quiet]
assert asked in run('issue', 'list', '--needs-human') and quiet not in run('issue', 'list', '--needs-human')

# It is orthogonal to progress: the flag holds in todo, in-progress and
# in-review, and composes with the other filters.
for state in ('in-progress', 'in-review'):
    run('issue', 'update', asked, '--state', state)
    assert set(needing_human()) == {asked}, state
    assert set(needing_human('--state', state)) == {asked}, state
    assert needing_human('--state', 'todo') == {}, state
run('issue', 'update', later, '--state', 'in-review')
second = json.loads(run('issue', 'ask', later, 'Which region?', '--json'))
assert set(needing_human()) == {asked, later}

# --- the view shows open asks, in every form ---
view = run('issue', 'view', asked)
assert 'Needs human: 1 open ask' in view and question in view and ask['id'] in view and 'agent wt-a' in view, view
assert f'**Needs human:** {question}' in run('issue', 'view', asked, '--raw')
shown = json.loads(run('issue', 'view', asked, '--json'))
assert shown['needs_human'] is True and shown['open_asks'][0]['question'] == question, shown
assert 'Needs human' not in run('issue', 'view', quiet)
assert json.loads(run('issue', 'ask', asked, '--json'))['items'][0]['id'] == ask['id']
assert f"#1 open {ask['id']}" in run('issue', 'ask', asked)

# --- no member writes an ask around the routes ---
status, _ = api_call('POST', '/api/collections/asks/records', {'issue': shown['id'], 'question': 'forged', 'status': 'open'})
assert status in ('400', '403'), status
status, _ = api_call('PATCH', f"/api/collections/asks/records/{ask['id']}", {'status': 'answered', 'answer': 'forged'})
assert status in ('403', '404'), status
assert json.loads(run('issue', 'ask', asked, '--json'))['items'][0]['status'] == 'open'

# --- finishing over an open ask is refused, and prints the question ---
for verb in (('issue', 'close', asked), ('issue', 'update', asked, '--state', 'cancelled')):
    result = refused(4, *verb)
    assert question in result.stderr and 'lll issue answer' in result.stderr and '--force --reason' in result.stderr, result.stderr
    assert result.stdout == '', result
status, body = api_call('PATCH', f"/api/collections/issues/records/{shown['id']}", {'state': 'done'})
assert status == '409' and body['data']['code'] == 'open_asks', (status, body)
assert json.loads(run('issue', 'view', asked, '--json'))['state'] == 'in-review'
diagnostic = invoke('--json-errors', 'issue', 'close', asked)
reason = json.loads(diagnostic.stderr.strip().splitlines()[-1])['error']
assert diagnostic.returncode == 4 and reason['reason'] == 'open_asks' and reason['server_code'] == 'open_asks', diagnostic

# --- the session that asked cannot answer: someone else has to ---
own = refused(4, 'issue', 'answer', asked, 'I say ship it.', '--agent', 'wt-a')
assert 'ou opened this ask' in own.stderr and 'someone else has to' in own.stderr and own.stdout == '', own
status, body = api_call('POST', f"/api/lll/issues/{shown['id']}/asks/{ask['id']}/answer", {'answer': 'forged', 'agent': 'wt-a'})
assert status == '409' and body['data']['code'] == 'own_ask', (status, body)
assert json.loads(run('issue', 'ask', asked, '--json'))['items'][0]['status'] == 'open'
assert set(needing_human()) == {asked, later}, 'a refused answer cleared needs-human'
# An unlabelled ask is refused its own unlabelled answer too (`later` has one).
assert 'someone else has to' in refused(4, 'issue', 'answer', later, 'eu-west').stderr
trail_from = json.loads(run('activity', '--json', '--limit', '500'))['items'][-1]['seq']

# --- a person answers from the CLI: the ask closes and keeps the answer ---
out = run('issue', 'answer', asked, 'Ship behind the flag.', '--agent', 'desk')
assert f"Answered ask {ask['id']} on {asked}" in out, out
stored = json.loads(run('issue', 'ask', asked, '--json'))['items'][0]
assert stored['status'] == 'answered' and stored['answer'] == 'Ship behind the flag.', stored
assert stored['answered_by'] == ask['asker'] and stored['answered_agent'] == 'desk' and stored['closed'].endswith('Z'), stored
assert set(needing_human()) == {later}
assert 'Needs human' not in run('issue', 'view', asked)
# Opening and answering are each in the audit log, with actor and label.
opened = [e for e in json.loads(run('activity', '--json', '--limit', '500'))['items'] if e['collection'] == 'asks' and e['record'] == ask['id']]
assert [(e['action'], e['agent']) for e in opened] == [('create', 'wt-a'), ('update', 'desk')], opened
assert opened[0]['actor'] == ask['asker'] and opened[0]['changes']['question']['to'] == question, opened[0]
assert opened[1]['changes']['status'] == {'from': 'open', 'to': 'answered'} and opened[1]['changes']['answer']['to'] == 'Ship behind the flag.', opened[1]
assert opened[1]['seq'] > trail_from, 'the refused answers wrote audit rows'
listed_log = run('activity', '--limit', '500')
assert 'asked: Ship behind a flag' in listed_log and 'answered an ask: Ship behind the flag.' in listed_log, listed_log
# An answered ask takes no second answer, and no longer blocks the close.
assert 'no open ask' in refused(4, 'issue', 'answer', asked, 'Again').stderr
status, body = api_call('POST', f"/api/lll/issues/{shown['id']}/asks/{ask['id']}/answer", {'answer': 'Again'})
assert status == '409' and body['data']['code'] == 'ask_closed', (status, body)
run('issue', 'close', asked)
assert 'reopen it before asking' in refused(4, 'issue', 'ask', asked, 'Too late?').stderr

# --- force overrides: the ask closes unanswered, with a comment, audited ---
third = json.loads(run('issue', 'ask', later, 'Which tier?', '--json'))
assert 'has 2 open asks' in refused(4, 'issue', 'answer', later, 'eu').stderr
cursor = json.loads(run('activity', '--json', '--limit', '500'))['items'][-1]['seq']
refused(4, 'issue', 'close', later)
# Force alone does not override an open ask: it needs the reason, on the CLI
# and on a raw PATCH, and the refusal names the asks.
for verb in (('issue', 'close', later, '--force'), ('issue', 'update', later, '--state', 'cancelled', '--force')):
    bare = refused(4, *verb)
    assert 'needs a reason' in bare.stderr and '"Which region?"' in bare.stderr and '"Which tier?"' in bare.stderr, bare.stderr
    assert '--force --reason' in bare.stderr and bare.stdout == '', bare
later_id = json.loads(run('issue', 'view', later, '--json'))['id']
status, body = api_call('PATCH', f"/api/collections/issues/records/{later_id}?force=true", {'state': 'done'})
assert status == '409' and body['data']['code'] == 'open_asks' and 'needs a reason' in body['message'], (status, body)
assert set(needing_human()) == {later} and json.loads(run('issue', 'view', later, '--json'))['state'] == 'in-review'
cursor = json.loads(run('activity', '--json', '--limit', '500'))['items'][-1]['seq']
out = run('issue', 'close', later, '--force', '--reason', 'superseded by the regional plan', '--agent', 'desk')
assert f'Closed {later}' in out, out
# The output says what the force overrode, with the questions.
assert 'Forced past 2 open ask(s), now closed unanswered' in out and '"Which region?"' in out and '"Which tier?"' in out, out
assert 'descendant' not in out, out
closed = {a['id']: a for a in json.loads(run('issue', 'ask', later, '--json'))['items']}
assert all(a['status'] == 'unanswered' and a['answer'] == '' and a['closed'] for a in closed.values()), closed
assert set(closed) == {second['id'], third['id']}
assert needing_human() == {}
comments = json.loads(run('issue', 'comment', later, '--json'))['items']
note = comments[-1]
assert 'forced this issue to done with 2 open asks unanswered' in note['body'], note
assert '"Which region?"' in note['body'] and '"Which tier?"' in note['body'], note
assert note['body'].endswith('Reason: superseded by the regional plan') and note['server_record'] is True, note
# The audit log shows all of it: each ask closed unanswered, the comment
# that names the override, then the close.
events = json.loads(run('activity', '--json', '--since', str(cursor)))['items']
trail = [(e['collection'], e['action']) for e in events]
assert trail == [('asks', 'update'), ('asks', 'update'), ('comments', 'create'), ('issues', 'update')], trail
assert all(e['changes']['status'] == {'from': 'open', 'to': 'unanswered'} and e['agent'] == 'desk' for e in events[:2]), events[:2]
assert events[2]['agent'] == 'desk' and 'Reason: superseded by the regional plan' in events[2]['changes']['body']['to'], events[2]
assert events[3]['changes']['state'] == {'from': 'in-review', 'to': 'done'} and events[3]['agent'] == 'desk', events[3]
# The same override through update --state, which is a PATCH.
patched = create('Forced through update')
run('issue', 'ask', patched, 'Keep the old API?')
refused(4, 'issue', 'update', patched, '--state', 'cancelled')
run('issue', 'update', patched, '--state', 'cancelled', '--force', '--reason', 'dropped')
note = json.loads(run('issue', 'comment', patched, '--json'))['items'][-1]
assert 'forced this issue to cancelled with an open ask unanswered' in note['body'] and note['body'].endswith('Reason: dropped'), note

# One force overrides open descendants too. Alone that needs no reason, as
# before, and the output says so; with an open ask as well, the bare force
# is refused, and the forced close and its comment name both.
parent, lone = create('Parent with a question'), create('Parent without one')
create('Open child', '--parent', parent)
create('Open child', '--parent', lone)
out = run('issue', 'close', lone, '--force')
assert 'Forced past 1 open descendant(s), left unchanged' in out and 'open ask' not in out, out
run('issue', 'ask', parent, 'Close the children too?')
assert 'needs a reason' in refused(4, 'issue', 'close', parent, '--force').stderr
out = run('issue', 'close', parent, '--force', '--reason', 'children carry on')
assert 'Forced past 1 open ask(s)' in out and '"Close the children too?"' in out and 'Forced past 1 open descendant(s), left unchanged' in out, out
note = json.loads(run('issue', 'comment', parent, '--json'))['items'][-1]['body']
assert 'with an open ask unanswered' in note and 'also overrode 1 open descendant(s), left unchanged' in note and note.endswith('Reason: children carry on'), note

# --- deleting an issue over an open ask is refused unless forced (LLL-856) ---
gone = create('Asked, then deleted')
gone_id = json.loads(run('issue', 'view', gone, '--json'))['id']
asked_from = json.loads(run('activity', '--json', '--limit', '500'))['items'][-1]['seq']
run('issue', 'ask', gone, 'Keep the old API?', '--agent', 'wt-a')
cursor = json.loads(run('activity', '--json', '--limit', '500'))['items'][-1]['seq']
# The CLI and a raw record delete are refused alike, naming the question;
# force alone is refused too: over an open ask it needs the reason.
bare = refused(4, 'issue', 'delete', gone, '--yes')
assert '"Keep the old API?"' in bare.stderr and '--force --reason' in bare.stderr and bare.stdout == '', bare
bare = refused(4, 'issue', 'delete', gone, '--yes', '--force')
assert 'needs a reason' in bare.stderr and '"Keep the old API?"' in bare.stderr and bare.stdout == '', bare
# Run the printed recovery command after verifying it names only this fixture.
match = re.search(rf"lll issue delete {re.escape(gone)} (.+?) deletes it anyway", bare.stderr)
assert match, bare.stderr
delete_hint = shlex.split(match[0].removesuffix(' deletes it anyway'))
assert delete_hint == ['lll', 'issue', 'delete', gone, '--force', '--reason', 'no longer needed'], delete_hint
assert 'add --force' in refused(2, 'issue', 'delete', gone, '--yes', '--reason', 'obsolete').stderr
for query, why in (('', 'answer first'), ('?force=true', 'needs a reason')):
    status, body = api_call('DELETE', f'/api/collections/issues/records/{gone_id}{query}')
    assert status == '409' and body['data']['code'] == 'open_asks', (status, body)
    assert '"Keep the old API?"' in body['message'] and why in body['message'], body
# Nothing was deleted or changed: the issue still needs a human, and no
# refusal wrote an audit row.
assert gone in needing_human()
assert json.loads(run('activity', '--json', '--since', str(cursor)))['items'] == []
# A refused delete of a claimed issue leaves its claim alone.
run('issue', 'claim', gone, '--agent', 'desk')
refused(4, 'issue', 'delete', gone, '--yes', '--force', '--agent', 'desk')
assert json.loads(run('issue', 'view', gone, '--json'))['claim']['agent'] == 'desk'
run('issue', 'release', gone, '--agent', 'desk')
declined = refused(4, *delete_hint[1:], '--agent', 'desk', stdin='n\n')
assert 'aborted: nothing was deleted' in declined.stderr and '[y/N]' in declined.stdout, declined
assert gone in needing_human()
out = run(*delete_hint[1:], '--agent', 'desk', stdin='y\n')
assert '[y/N]' in out, out
assert f'Deleted {gone}' in out and 'Forced past 1 open ask(s)' in out and '"Keep the old API?"' in out, out
assert refused(3, 'issue', 'view', gone).stdout == ''
# The audit log outlives the issue: the question as it was asked, the ask
# closed unanswered by whoever forced the delete, the ask deleted with its
# issue (listed since LLL-857), and the delete.
events = json.loads(run('activity', '--json', '--since', str(asked_from), '--limit', '500'))['items']
# Every ask row, and the delete; the claim and release above wrote others.
events = [e for e in events if e['issue'] == gone_id
          and (e['collection'] == 'asks' or (e['collection'], e['action']) == ('issues', 'delete'))]
trail = [(e['collection'], e['action']) for e in events]
assert trail == [('asks', 'create'), ('asks', 'update'), ('asks', 'delete'), ('issues', 'delete')], trail
assert events[0]['changes']['question']['to'] == 'Keep the old API?' and events[1]['record'] == events[0]['record'], events[:2]
assert events[1]['changes']['status'] == {'from': 'open', 'to': 'unanswered'} and events[1]['agent'] == 'desk', events[1]
assert events[2]['changes']['question']['from'] == 'Keep the old API?', events[2]
assert events[3]['changes']['title']['from'] == 'Asked, then deleted' and events[3]['agent'] == 'desk', events[3]
# An issue whose asks are all closed deletes as it always did.
settled = create('Asked and answered, then deleted')
run('issue', 'ask', settled, 'Keep this one?', '--agent', 'wt-a')
run('issue', 'answer', settled, 'No.', '--agent', 'desk')
assert run('issue', 'delete', settled, '--yes').strip() == f'Deleted {settled}'
assert refused(3, 'issue', 'view', settled).stdout == ''

# An open ask blocks deleting its project with --cascade, as a claim does
# (LLL-856); once every ask is closed, the cascade deletes the asks too.
run('project', 'create', '-n', 'Disposable')
doomed = create('Asked, then deleted', '--project', 'Disposable')
run('issue', 'ask', doomed, 'Keep this?', '--agent', 'wt-a')
run('issue', 'answer', doomed, 'No.', '--agent', 'desk')
run('issue', 'ask', doomed, 'Sure?', '--agent', 'wt-a')
preview = json.loads(run('project', 'delete', 'Disposable', '--cascade', '--dry-run', '--json'))
assert [(b['kind'], b['count']) for b in preview['blockers']] == [('asks.issue', 1)], preview
assert 'open asks' in refused(4, 'project', 'delete', 'Disposable', '--cascade', '--yes', '--json').stderr
assert doomed in needing_human()
run('issue', 'answer', doomed, 'Yes.', '--agent', 'desk')
receipt = json.loads(run('project', 'delete', 'Disposable', '--cascade', '--yes', '--json'))
assert receipt.get('deleted') is True, receipt
assert refused(3, 'issue', 'view', doomed).stdout == ''


# --- an agent blocks until its ask is answered, and receives the answer ---
def waiter(*args, stdin=None):
    proc = subprocess.Popen([binary, 'issue', 'ask', *args], env=env, text=True,
                            stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if stdin is not None:
        proc.stdin.write(stdin)
        proc.stdin.close()
    return proc


def still_waiting(proc, seconds=2.0):
    time.sleep(seconds)
    assert proc.poll() is None, ('exited instead of waiting', proc.stdout.read(), proc.stderr.read())


def finish(proc, within=15):
    proc.wait(timeout=within)
    return proc.returncode, proc.stdout.read(), proc.stderr.read()


for bad in ('30', '0s', 'soon'):
    result = refused(2, 'issue', 'ask', quiet, 'Q?', '--wait', bad)
    assert '--wait' in result.stderr and result.stdout == '', result
assert needing_human() == {}, 'a refused --wait must not open an ask'

waiting = create('Blocked on a person')
proc = waiter(waiting, '-b', '-', '--wait', '30s', '--agent', 'wt-b', stdin='Rename the column, or add a new one?')
still_waiting(proc)
assert set(needing_human()) == {waiting}
run('issue', 'answer', waiting, 'Add a new one;\nkeep the old column for a release.')
code, out, err = finish(proc)
# `lll watch --activity` carries the ask's events.
watched = subprocess.Popen([binary, 'watch', '--activity'], env=env, text=True, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
time.sleep(2)
seen = json.loads(run('issue', 'ask', waiting, 'Seen by watch?', '--json', '--agent', 'wt-b'))
run('issue', 'answer', waiting, 'Yes.', '--ask', seen['id'], '--agent', 'desk')
time.sleep(2)
watched.terminate()
stream = watched.communicate(timeout=10)[0]
assert f'{waiting} ask opened by' in stream and '(agent wt-b)' in stream and f'{waiting} ask answered by' in stream, stream
assert code == 0 and out == 'Add a new one;\nkeep the old column for a release.\n', (code, out, err)
assert 'Answered by' in err, err

# Unanswered for the whole wait: exit 5, nothing on stdout, the ask stays
# open; a second waiter with no question picks the same ask up.
started = time.monotonic()
result = refused(5, 'issue', 'ask', waiting, 'And the index?', '--wait', '3s')
assert 2.5 <= time.monotonic() - started < 15 and result.stdout == '' and 'waited 3s' in result.stderr, result
pending = needing_human()[waiting]['open_asks']
assert [a['question'] for a in pending] == ['And the index?'], pending
proc = waiter(waiting, '--wait', '30s', '--json')
still_waiting(proc)
run('issue', 'answer', waiting, 'Yes, add it.', '--ask', pending[0]['id'], '--agent', 'desk')
code, out, err = finish(proc)
answered = json.loads(out)
assert code == 0 and answered['id'] == pending[0]['id'] and answered['answer'] == 'Yes, add it.' and answered['status'] == 'answered', (code, out, err)
# Already answered: a late waiter gets the answer at once.
started = time.monotonic()
assert run('issue', 'ask', waiting, '--wait', '30s') == 'Yes, add it.\n'
assert time.monotonic() - started < 10

# A forced finish during the wait ends it: exit 4, no answer on stdout.
proc = waiter(waiting, 'One more?', '--wait', '30s')
still_waiting(proc)
run('issue', 'close', waiting, '--force', '--reason', 'out of time')
code, out, err = finish(proc)
assert code == 4 and out == '' and 'closed unanswered' in err, (code, out, err)
assert refused(3, 'issue', 'ask', quiet, '--wait', '2s').stdout == ''

print('asks: stdin ask, needs-human list, view, answer by someone else, refused and reasoned forced finish with audit, refused and forced delete, cascade delete, watch and the blocking wait passed')
