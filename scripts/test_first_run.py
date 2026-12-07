#!/usr/bin/env python3
"""LLL-648: the README's first run, from an empty HOME with no flags but ports.

A plain loopback `lll up` (no --pb-dir: that is a throwaway and leaves the CLI
alone) prints the fallback administrator pair, logs the CLI in as its member
and saves the board login link, so the next commands work with no login step.
An invited member then replaces its temporary password itself, with no
administrator. A second home holding another server's url keeps it.
"""
from allowed_login import confirm_admin
import json
import os
from pathlib import Path
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

binary = str(Path(sys.argv[1]).resolve())


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def clean_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith(('LLL_', 'XDG_')) and k != 'HOME'}
    env.update(HOME=str(home), LC_ALL='C', USER='firstrun')
    return env


def boot(directory, env, log, answer=None):
    with log.open('w') as output:
        child = subprocess.Popen([binary, 'up', '--no-open', '--port', str(port())], cwd=directory, env=env,
                                 stdout=output, stderr=subprocess.STDOUT, start_new_session=True,
                                 stdin=subprocess.PIPE if answer is not None else None, text=True)
    if answer is not None:
        child.stdin.write(answer)
        child.stdin.close()
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        text = log.read_text()
        # LLL-699: the bot hint closes every non-scratch banner.
        if 'agent  own identity: ' in text:
            return child, text
        assert child.poll() is None, 'lll up exited: ' + text
        time.sleep(.1)
    child.terminate()
    raise AssertionError('lll up did not start: ' + log.read_text())


def run(directory, env, *argv, stdin=None):
    # LLL-910: admin commands here are a script's, so they are confirmed.
    return subprocess.run([binary, *confirm_admin(argv)], cwd=directory, env=env, input=stdin, text=True,
                          capture_output=True, timeout=30)


with tempfile.TemporaryDirectory(prefix='lll-first-run-') as tmp:
    root = Path(tmp)
    home, board_dir = root / 'home', root / 'home' / 'my-board'
    board_dir.mkdir(parents=True)
    env = clean_env(home)
    api = f'http://127.0.0.1:{port()}'
    child, banner = boot(board_dir, dict(env, LLL_TEAM=' first ', LLL_URL=api), root / 'up.log')
    try:
        assert re.search(r'^admin  admin@local\.dev; generated password in \S+/\.lll-admin\.json ', banner, re.M), banner
        assert 'admin-local-123' not in banner, banner
        config = home / '.config' / 'lll' / 'lll.toml'
        assert f'\ncli    logged in as firstrun; url and token saved to {config}\n' in banner, banner
        saved = config.read_text()
        assert f'url = "{api}"' in saved and 'token = "' in saved, saved
        login = re.search(r'^board  login (\S+)', banner, re.M).group(1)
        assert oct((config.parent / 'board-login-url').stat().st_mode & 0o777) == '0o600'

        # The second shell: no LLL_* at all, straight to work.
        for argv, want in [(('whoami',), 'firstrun'),
                           (('issue', 'create', '-t', 'First issue', '--priority', '2'), 'FIRST-1'),
                           (('issue', 'claim', 'FIRST-1'), 'Claimed'),
                           (('issue', 'comment', 'FIRST-1', '-b', 'Started on it'), 'Commented'),
                           (('issue', 'close', 'FIRST-1'), 'Closed'),
                           (('board',), login)]:
            out = run(board_dir, env, *argv)
            assert out.returncode == 0 and want in out.stdout, (argv, out.stdout + out.stderr)

        # LLL-699: the banner closes with a prompt an agent follows as pasted,
        # from a directory with no .lll.toml, and never with the token.
        hint = 'agent  own identity: lll bot create bot-NAME --env > agent.env'
        prompt = banner[banner.index('agent  paste this into your agent:\n'):]
        assert prompt.endswith(hint + '\n'), banner
        assert f"\n  You're on lll team FIRST at {api}.\n" in prompt, prompt
        assert re.search(r'token = "([^"]+)"', saved).group(1) not in banner, banner
        out = run(board_dir, env, 'issue', 'create', '-t', 'For the agent')
        assert out.returncode == 0 and 'FIRST-2' in out.stdout, out.stdout + out.stderr
        agent_dir = root / 'agent'
        agent_dir.mkdir()
        commands = re.findall(r'`(lll [^`]+)`', prompt)
        assert commands == ['lll attach --key FIRST', 'lll skill get software-factory', 'lll issue next --claim'], prompt
        for command in commands:
            out = run(agent_dir, env, *shlex.split(command)[1:])
            assert out.returncode == 0, (command, out.stdout + out.stderr)
        assert out.stdout.strip() == 'FIRST-2', out.stdout
        bot = subprocess.run(hint.split(': ', 1)[1].replace('lll', shlex.quote(binary), 1).replace('bot-NAME', 'bot-first'),
                             shell=True, cwd=agent_dir, env=env, text=True, capture_output=True, timeout=30)
        assert bot.returncode == 0 and 'LLL_TOKEN=' in (agent_dir / 'agent.env').read_text(), bot.stdout + bot.stderr

        # An invite's temporary password, replaced by the member itself.
        out = run(board_dir, env, 'member', 'invite', 'kim', '--email', 'kim@example.com', '--team', 'FIRST')
        assert out.returncode == 0, out.stdout + out.stderr
        temp = re.search(r'temporary password: (\S+)', out.stdout).group(1)
        # The hint prompts for the old password; the value is printed once.
        assert 'lll member set-password kim --old-password -' in out.stdout, out.stdout
        assert out.stdout.count(temp) == 1, out.stdout
        assert '/t/FIRST/?board_token=' in out.stdout, out.stdout
        kim_dir = root / 'kim'
        kim_dir.mkdir()
        kim = clean_env(root / 'kim-home')
        out = run(kim_dir, kim, 'login', '--url', api, '--email', 'kim@example.com', '--password', temp)
        assert out.returncode == 0, out.stdout + out.stderr
        # LLL-910: a new login is interactive-only, so these scripted steps
        # are refused until kim allows agents, which 'lll login
        # --allow-agents' does at a terminal; the file edit stands in for it.
        assert 'interactive-only' in out.stdout, out.stdout
        kim_config = root / 'kim-home' / '.config' / 'lll' / 'lll.toml'
        out = run(kim_dir, kim, 'member', 'set-password', 'kim', '--old-password', temp, '--password', 'x' * 12)
        assert out.returncode == 4 and 'interactive-only' in out.stderr, out.stdout + out.stderr
        kim_config.write_text(kim_config.read_text().replace('agents = "interactive"', 'agents = "allow"'))
        out = run(kim_dir, kim, 'member', 'set-password', 'firstrun', '--old-password', temp, '--password', 'x' * 12)
        assert out.returncode != 0 and 'not firstrun' in out.stderr, out.stdout + out.stderr
        out = run(kim_dir, kim, 'member', 'set-password', 'kim', '--old-password', 'wrong-password', '--password', 'x' * 12)
        assert out.returncode != 0 and 'nothing changed' in out.stderr, out.stdout + out.stderr
        kim_config = root / 'kim-home' / '.config' / 'lll' / 'lll.toml'
        old_token = re.search(r'token = "([^"]+)"', kim_config.read_text()).group(1)
        out = run(kim_dir, kim, 'member', 'set-password', 'kim', '--old-password', temp, '--password', 'kims-own-pw')
        assert out.returncode == 0 and 'new token saved' in out.stdout, out.stdout + out.stderr
        # LLL-679: the change revoked the old token. Using it is not
        # authenticated (exit 6), not "an administrator token" at exit 1.
        out = run(kim_dir, dict(kim, LLL_TOKEN=old_token),
                  'member', 'set-password', 'kim', '--old-password', 'kims-own-pw', '--password', 'y' * 12)
        assert out.returncode == 6 and 'was rejected' in out.stderr, (out.returncode, out.stderr)
        assert 'administrator' not in out.stderr, out.stderr
        # An administrator's token still gets the --old-password advice. The
        # password is the generated one the banner names (LLL-676).
        admin_file = re.search(r'generated password in (\S+/\.lll-admin\.json) ', banner).group(1)
        admin_pw = json.loads(Path(admin_file).read_text())['password']
        req = urllib.request.Request(f'{api}/api/collections/_superusers/auth-with-password',
                                     data=json.dumps({'identity': 'admin@local.dev',
                                                      'password': admin_pw}).encode(),
                                     headers={'Content-Type': 'application/json'})
        admin_token = json.load(urllib.request.urlopen(req))['token']
        out = run(kim_dir, dict(kim, LLL_TOKEN=admin_token),
                  'member', 'set-password', 'kim', '--old-password', 'kims-own-pw', '--password', 'y' * 12)
        assert out.returncode == 1 and "is an administrator's" in out.stderr, (out.returncode, out.stderr)
        out = run(kim_dir, kim, 'whoami')
        assert out.returncode == 0 and 'kim' in out.stdout, out.stdout + out.stderr
        out = run(kim_dir, kim, 'login', '--email', 'kim@example.com', '--password', temp)
        assert out.returncode != 0, 'the temporary password still works'
        out = run(kim_dir, kim, 'login', '--email', 'kim@example.com', '--password', 'kims-own-pw')
        assert out.returncode == 0, out.stdout + out.stderr
    finally:
        os.killpg(child.pid, 15)
        child.wait(timeout=15)

    # A logged-out home pointed at a hosted board keeps its url.
    other = root / 'other-home'
    (other / '.config' / 'lll').mkdir(parents=True)
    hosted = other / '.config' / 'lll' / 'lll.toml'
    hosted.write_text('url = "https://hosted.example.invalid"\n')
    other_dir = root / 'other'
    other_dir.mkdir()
    child, banner = boot(other_dir, dict(clean_env(other), LLL_TEAM='OTHER', LLL_URL=f'http://127.0.0.1:{port()}'),
                         root / 'up2.log')
    try:
        assert 'cli    not logged in to this board: the home config points the CLI at https://hosted.example.invalid' \
            in banner, banner
        assert 'token' not in hosted.read_text() and 'hosted.example.invalid' in hosted.read_text()
        # LLL-699: the CLI is not logged in here, so only the bot hint.
        assert 'paste this into your agent' not in banner, banner
        assert banner.rstrip('\n').endswith('\nagent  own identity: lll bot create bot-NAME --env > agent.env'), banner
    finally:
        os.killpg(child.pid, 15)
        child.wait(timeout=15)

    # LLL-699: an LLL_TOKEN from another server (the first boot's) outranks
    # the login this boot saves. An agent started from this shell inherits
    # it, so the banner offers no prompt, only the bot hint.
    stale = re.search(r'token = "([^"]+)"', saved).group(1)
    shell_dir = root / 'shell-token'
    shell_dir.mkdir()
    child, banner = boot(shell_dir, dict(clean_env(root / 'shell-token-home'), LLL_TEAM='SHELL', LLL_TOKEN=stale,
                                         LLL_URL=f'http://127.0.0.1:{port()}'), root / 'up3.log')
    try:
        assert '\ncli    LLL_TOKEN in this shell overrides that login, and this server does not accept it: unset LLL_TOKEN\n' \
            in banner, banner
        assert 'paste this into your agent' not in banner, banner
        assert banner.rstrip('\n').endswith('\nagent  own identity: lll bot create bot-NAME --env > agent.env'), banner
        assert stale not in banner, banner
    finally:
        os.killpg(child.pid, 15)
        child.wait(timeout=15)

    # A typed key keeps its full identifier, normalized like team create/attach.
    prompt_home = root / 'prompt-home'
    prompt_dir = prompt_home / 'board'
    prompt_dir.mkdir(parents=True)
    prompt_env = clean_env(prompt_home)
    child, banner = boot(prompt_dir, dict(prompt_env, LLL_URL=f'http://127.0.0.1:{port()}'),
                         root / 'prompt.log', answer='  rci-notes_v2  \n')
    try:
        persisted = (prompt_dir / '.lll.toml').read_text()
        assert 'team = "RCI-NOTES_V2"' in persisted, persisted
        assert '\nteam   RCI-NOTES_V2\n' in banner, 'banner team differs from persisted key'
        out = run(prompt_dir, prompt_env, 'issue', 'create', '-t', 'Typed team check')
        assert out.returncode == 0 and 'RCI-NOTES_V2-1' in out.stdout, out.stdout + out.stderr
    finally:
        os.killpg(child.pid, 15)
        child.wait(timeout=15)

print('first run: normalized configured/typed teams, README walk, CLI auto-login, a pasted agent prompt (none under a shell token), '
      'own password change and a kept hosted url passed')
