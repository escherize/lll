#!/usr/bin/env python3
"""Run one verification script against a scratch board it boots and removes.

    mise run verify -- target/verify/LLL-123/verify.py [ARGS...]

LLL-909. Every worker used to hand-write this driver: boot `lll up --scratch`,
scrape the banner, run the check with an env that no longer names the real
board, kill the server, delete the temp directory. This does all of it:

1. Boots `lll up --scratch --no-open` in its own process group, logging to
   EVIDENCE/scratch.log, and waits for the banner's board login line.
2. Runs scripts/doctor.sh against it (EVIDENCE/doctor.log); a red doctor
   stops the run before the script, since evidence from a wedged board is
   about the wrong thing.
3. Runs SCRIPT from the scratch directory, outside any checkout so no repo
   .lll.toml applies, with every inherited LLL_* and XDG_CONFIG_HOME removed
   and LLL_CONFIG_HOME set to the scratch config: plain `lll` is this
   checkout's build (first on PATH) and talks to the scratch board as its
   member. The board's details are in SCRATCH_* (see
   script_env). Output goes to EVIDENCE/run.log, ending in VERIFY_EXIT=N.
4. Stops only the process group it started and deletes only the lll-scratch-*
   directory that server's banner named. Evidence is never inside it.
5. Prints the evidence paths and exits with the script's status.

EVIDENCE is the script's own directory when it is under target/verify/,
otherwise target/verify/<script name>/. A .py script runs with this python, a
.sh with bash, .js with node; anything else runs directly.
"""

import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
BINARY = REPO / 'target' / '.lisette' / 'bin' / 'lll'
BOOT_TIMEOUT = 120
STOP_TIMEOUT = 15
# Harness knobs that name a directory; not lll settings (see task_env.sh).
KEEP_LLL = {'LLL_DEMO_DIR', 'LLL_INVITE_EVIDENCE'}


def scrubbed(environ):
    """environ without any inherited board, identity or config root."""
    return {k: v for k, v in environ.items()
            if not (k.startswith('LLL_') and k not in KEEP_LLL) and k != 'XDG_CONFIG_HOME'}


def evidence_dir(script, repo=REPO):
    verify_root = (repo / 'target' / 'verify').resolve()
    parent = script.resolve().parent
    if parent.parent == verify_root:
        return parent
    return verify_root / script.stem


def command_for(script):
    suffix = script.suffix
    if suffix == '.py':
        return [sys.executable, str(script)]
    if suffix == '.sh':
        return ['bash', str(script)]
    if suffix in ('.js', '.mjs'):
        return ['node', str(script)]
    return [str(script)]


def parse_banner(text):
    """The scratch board's details from `lll up --scratch` output, or None
    until the board login line has been printed."""
    def find(pattern):
        m = re.search(pattern, text, re.MULTILINE)
        return m.group(1) if m else ''
    login = find(r'^board\s+login\s+(\S+)')
    if not login:
        return None
    return {
        'dir': find(r'^scratch data\s+(.+?)\s*$'),
        'config': find(r'^scratch config\s+(.+?)\s*$'),
        'admin_email': find(r'^scratch admin\s+(\S+) /'),
        'admin_password': find(r'^scratch admin\s+\S+ / (\S+)'),
        'api': find(r'^api\s+(http\S+)'),
        'web': find(r'^board\s+(http\S+)\s*$'),
        'login': login,
        'board_token': find(r'board_token=([^\s&]+)'),
        'team': find(r'^team\s+(\S+)'),
    }


def owned_scratch_dir(path):
    """True only for a lll-scratch-* directory directly under the temp dir:
    the shape setup_scratch creates. Anything else is not ours to delete."""
    if not path:
        return False
    p = Path(path).resolve()
    return (p.name.startswith('lll-scratch-')
            and p.parent == Path(tempfile.gettempdir()).resolve()
            and p.is_dir())


def script_env(board, evidence):
    env = scrubbed(os.environ)
    env.update({
        'LLL_CONFIG_HOME': board['config'],
        'SCRATCH_API': board['api'],
        'SCRATCH_WEB': board['web'],
        'SCRATCH_LOGIN_URL': board['login'],
        'SCRATCH_BOARD_TOKEN': board['board_token'],
        'SCRATCH_TEAM': board['team'],
        'SCRATCH_ADMIN_EMAIL': board['admin_email'],
        'SCRATCH_ADMIN_PASSWORD': board['admin_password'],
        'SCRATCH_DIR': board['dir'],
        'VERIFY_EVIDENCE': str(evidence),
        'REPO_ROOT': str(REPO),
        # LLL-940: the dev build is no longer on mise's PATH, so plain `lll`
        # would be the installed release. Put the build under test first.
        'PATH': os.pathsep.join([str(BINARY.parent), env.get('PATH', '')]),
    })
    return env


def boot(log_path):
    log = open(log_path, 'w', encoding='utf-8')
    proc = subprocess.Popen(
        [str(BINARY), 'up', '--scratch', '--no-open'],
        cwd=tempfile.gettempdir(), env=scrubbed(os.environ),
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        start_new_session=True)
    seen = []

    def pump():
        for line in proc.stdout:
            seen.append(line)
            log.write(line)
            log.flush()
        log.close()

    threading.Thread(target=pump, daemon=True).start()
    deadline = time.monotonic() + BOOT_TIMEOUT
    while time.monotonic() < deadline:
        board = parse_banner(''.join(seen))
        if board:
            return proc, board, None
        if proc.poll() is not None:
            time.sleep(0.2)
            return proc, parse_banner(''.join(seen)) or partial(seen), f'lll up exited {proc.returncode} before the board came up'
        time.sleep(0.2)
    return proc, partial(seen), f'board not up after {BOOT_TIMEOUT}s'


def partial(seen):
    m = re.search(r'^scratch data\s+(.+?)\s*$', ''.join(seen), re.MULTILINE)
    return {'dir': m.group(1) if m else ''}


def stop(proc):
    if proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        proc.wait(STOP_TIMEOUT)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()


def remove_scratch(path):
    if owned_scratch_dir(path):
        shutil.rmtree(path, ignore_errors=True)
        return f'removed {path}'
    if path:
        return f'left {path}: not a lll-scratch-* directory under {tempfile.gettempdir()}'
    return 'no scratch directory was created'


def interrupted(signum, frame):
    raise KeyboardInterrupt


def rel(path):
    try:
        return str(Path(path).resolve().relative_to(REPO))
    except ValueError:
        return str(path)


def main(argv):
    if not argv or argv[0] in ('-h', '--help'):
        print(__doc__.strip())
        return 0 if argv else 2
    script = Path(argv[0])
    if not script.is_file():
        print(f'verify: no such script: {script}', file=sys.stderr)
        return 2
    script = script.resolve()
    if not BINARY.is_file():
        print(f'verify: {rel(BINARY)} missing; run `mise run build`', file=sys.stderr)
        return 2
    evidence = evidence_dir(script)
    evidence.mkdir(parents=True, exist_ok=True)
    scratch_log = evidence / 'scratch.log'
    doctor_log = evidence / 'doctor.log'
    run_log = evidence / 'run.log'

    status = 1
    proc, board = None, {'dir': ''}
    # SIGTERM from a supervisor should still stop the board and clean up.
    signal.signal(signal.SIGTERM, interrupted)
    try:
        print(f'verify: booting a scratch board (log {rel(scratch_log)})', flush=True)
        proc, board, err = boot(scratch_log)
        if err:
            print(f'verify: {err}; see {rel(scratch_log)}', file=sys.stderr)
            return 1
        print(f"verify: board {board['web']}  api {board['api']}  team {board['team']}", flush=True)

        with open(doctor_log, 'w', encoding='utf-8') as out:
            doc = subprocess.run(
                ['bash', 'scripts/doctor.sh', '--url', board['api'], '--web', board['web'],
                 '--board-token', board['board_token'], '--binary', str(BINARY)],
                cwd=REPO, env=scrubbed(os.environ), stdout=out, stderr=subprocess.STDOUT)
        if doc.returncode != 0:
            print(f'verify: doctor is red ({doc.returncode}); not running the script. See {rel(doctor_log)}',
                  file=sys.stderr)
            return 1

        cmd = command_for(script) + argv[1:]
        print(f'verify: running {rel(script)} (log {rel(run_log)})', flush=True)
        with open(run_log, 'w', encoding='utf-8') as out:
            run = subprocess.Popen(cmd, cwd=board['dir'], env=script_env(board, evidence),
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            for line in run.stdout:
                sys.stdout.write(line)
                out.write(line)
            status = run.wait()
            out.write(f'VERIFY_EXIT={status}\n')
        return status
    except KeyboardInterrupt:
        print('verify: interrupted', file=sys.stderr)
        status = 130
        return status
    finally:
        if proc is not None:
            stop(proc)
            print(f'verify: stopped the scratch board (pid {proc.pid})')
        print(f"verify: {remove_scratch(board.get('dir', ''))}")
        print('verify: evidence')
        for f in sorted(p for p in evidence.rglob('*') if p.is_file()):
            print(f'  {rel(f)}')
        print(f'VERIFY_EXIT={status}')


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
