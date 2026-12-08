"""Launch an owned browser session and retain actionable, redacted failures."""
import json
import os
import shutil
import subprocess
import sys
import urllib.parse
import uuid


SKIP_ENV = 'LLL_SKIP_BROWSER'


def require_browser(section):
    """True when playwright-cli can drive `section` (LLL-945).

    A missing playwright-cli used to skip the browser half of a test quietly,
    and a gate without it said green after skipping every realtime DOM
    check. Missing now fails. LLL_SKIP_BROWSER=1 is the deliberate skip: it
    returns False after a SKIPPED line on stderr, and `mise run gate` refuses
    to run with it set.
    """
    if shutil.which('playwright-cli'):
        return True
    if os.environ.get(SKIP_ENV) == '1':
        print(f'SKIPPED: {section} ({SKIP_ENV}=1 and playwright-cli not found); '
              'this run proves nothing about the browser', file=sys.stderr)
        return False
    raise AssertionError(f'{section}: playwright-cli not found. Install it (mise install), '
                         f'or set {SKIP_ENV}=1 to skip browser checks knowingly; the gate refuses that.')


def new_session():
    # Playwright includes this name in a Unix socket path. macOS's ordinary
    # temporary-directory prefix leaves little room for descriptive names.
    return uuid.uuid4().hex[:14]


def diagnostic(output, url, secrets):
    if isinstance(output, bytes):
        output = output.decode('utf-8', errors='replace')
    output = output or ''
    parts = urllib.parse.urlsplit(url)
    safe_url = urllib.parse.urlunsplit((parts.scheme, parts.netloc, parts.path, '', ''))
    output = output.replace(url, safe_url)
    values = list(secrets) + urllib.parse.parse_qs(parts.query).get('board_token', [])
    for value in sorted({v for v in values if v}, key=len, reverse=True):
        output = output.replace(value, '[redacted]')
    if len(output) > 12000:
        output = output[:6000] + '\n[diagnostic truncated]\n' + output[-6000:]
    return output


def _secrets():
    return [os.environ.get(name, '') for name in
            ('LLL_TOKEN', 'LLL_BOARD_TOKEN', 'LLL_TEST_BOARD_TOKEN', 'LLL_ADMIN_PASSWORD')]


def require_result(result, expected, url):
    # Source echoed after this heading is not evidence that the script ran.
    lines = result.stdout.partition('### Ran Playwright code')[0].splitlines()
    reported = None
    for index, line in enumerate(lines[:-1]):
        if line == '### Result':
            try:
                reported = json.loads(lines[index + 1])
            except ValueError:
                pass
            break
    output = result.stdout + result.stderr
    if result.returncode != 0 or '### Error' in output or reported != expected:
        details = diagnostic(output, url, _secrets())
        raise AssertionError(f'browser action failed (exit {result.returncode}); expected {expected!r}\n{details}')


def open_session(session, url, timeout=30):
    secrets = _secrets()
    try:
        result = subprocess.run(['playwright-cli', '-s=' + session, 'open', url],
                                capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        details = diagnostic(error.stdout, url, secrets) + diagnostic(error.stderr, url, secrets)
        raise AssertionError(f'browser launch {session} exceeded {timeout}s\n{details}') from None
    output = result.stdout + result.stderr
    if result.returncode != 0 or '### Error' in output:
        details = diagnostic(output, url, secrets)
        raise AssertionError(f'browser launch {session} failed (exit {result.returncode})\n{details}')


if __name__ == '__main__':
    print(new_session())
