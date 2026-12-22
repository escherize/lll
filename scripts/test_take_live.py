#!/usr/bin/env python3
"""The take wrapper owns a claim until its child exits, including failure."""
import json
import os
import select
import signal
import subprocess
import sys

binary, api = sys.argv[1:]
env = dict(os.environ, LLL_URL=api, LLL_TEAM='TAKE')


def run(*argv, settings=env):
    result = subprocess.run([binary, *argv], env=settings, text=True,
                            capture_output=True, timeout=30)
    assert result.returncode == 0, (argv, result.stderr)
    return result.stdout


def state(key):
    return json.loads(run('issue', 'view', key, '--json'))


run('team', 'create', '--key', 'TAKE', '-n', 'Take wrapper')
issue = json.loads(run('issue', 'create', '-t', 'Run child', '--json'))
key = f"TAKE-{issue['number']}"
bot = json.loads(run('bot', 'create', 'bot-take-live', '--team', 'TAKE', '--json'))
worker = dict(env, LLL_TOKEN=bot['token'])
worker.pop('LLL_AGENT', None)
assert state(key)['claim'] is None

child = '''import json, os, subprocess, sys
key = os.environ['LLL_ISSUE']
label = os.environ['LLL_AGENT']
issue = json.loads(subprocess.check_output([sys.argv[1], 'issue', 'view', key, '--json']))
assert issue['claim']['holder'] == 'bot-take-live' and issue['claim']['agent'] == label
print(key, flush=True)
'''
assert run('take', '--run', '--', sys.executable, '-c', child, binary, settings=worker).strip() == key
assert state(key)['claim'] is None and state(key)['state'] == 'todo' and state(key)['assignee'] == ''
activity = json.loads(run('activity', '--json'))['items']
assert [event['action'] for event in activity if event['collection'] == 'claims'] == ['create', 'update', 'delete']

# A nonzero exit, crash and failure to start all release the exact claim.
for command in ([sys.executable, '-c', 'raise SystemExit(9)'],
                [sys.executable, '-c', 'import os, signal; os.kill(os.getpid(), signal.SIGKILL)'],
                ['/definitely/not/a/command']):
    result = subprocess.run([binary, 'take', '--run', '--', *command], env=worker,
                            capture_output=True, text=True, timeout=30)
    assert result.returncode != 0, result.stdout
    assert state(key)['claim'] is None and state(key)['state'] == 'todo'

# Terminating the wrapper forwards the signal and waits for the child before release.
process = subprocess.Popen([binary, 'take', '--run', '--', sys.executable, '-c',
                            'import time; print("ready", flush=True); time.sleep(20)'], env=worker,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
try:
    assert select.select([process.stdout], [], [], 10)[0], 'child did not start'
    assert process.stdout.readline().strip() == 'ready'
    assert state(key)['claim'] is not None
    process.send_signal(signal.SIGTERM)
    _, error = process.communicate(timeout=15)
    assert process.returncode != 0, error
finally:
    if process.poll() is None:
        process.kill()
        process.communicate()
assert state(key)['claim'] is None and state(key)['state'] == 'todo'
# A runner never resumes or releases a hold it did not acquire.
run('issue', 'claim', key, settings=worker)
held = state(key)['claim']
result = subprocess.run([binary, 'take', '--run', '--', sys.executable, '-c', 'print("must not run")'],
                        env=worker, capture_output=True, text=True, timeout=30)
assert result.returncode == 5 and 'must not run' not in result.stdout
assert state(key)['claim'] == held
run('issue', 'release', key, settings=worker)
print('Take wrapper: child context, initial renewal, clean/failure/crash/start-failure exit, signal release and pre-existing hold passed')
