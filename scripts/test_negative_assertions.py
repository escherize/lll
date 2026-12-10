#!/usr/bin/env python3
"""assert_not_contains fails on a response it cannot vouch for (LLL-944).

A negative assertion passes whenever the needle is absent, and it is absent
from an empty body, a 500 page and a dead stream too. lib.sh therefore makes
the negative refuse an empty haystack and one no assert_contains has matched.

Usage: test_negative_assertions.py [LIB_SH]. The argument lets the same cases
run against an older lib.sh, to show which of them it let through.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

lib = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent / 'lib.sh').resolve()
PAGE = '<main id="board"><a href="/issue/ENG-1">ENG-1</a></main>'
ERROR_PAGE = '<h1>500 Internal Server Error</h1>'

with tempfile.TemporaryDirectory(prefix='lll-negative-assertions-') as directory:
    env = {**os.environ, 'DATA_DIR': directory, 'LC_ALL': 'C', 'PAGE': PAGE, 'ERROR_PAGE': ERROR_PAGE}

    def run(script):
        return subprocess.run(['bash', '-c', 'set -euo pipefail; source "$1"; ' + script, 'probe', str(lib)],
                              env=env, text=True, capture_output=True, timeout=30)

    failures = []

    def expect(name, script, ok, message=''):
        result = run(script)
        if (result.returncode == 0) != ok or (not ok and message not in result.stderr):
            failures.append(f'{name}: exit {result.returncode}, wanted {"pass" if ok else "fail"}\n{result.stderr[-600:]}')

    # The broken cases: each reads a response that proves nothing.
    expect('empty response', 'body=""; assert_not_contains "$body" OPS-1 "a failed curl -s"',
           False, 'the response is empty')
    expect('500 page, no sentinel', 'assert_not_contains "$ERROR_PAGE" OPS-1 "a 500 from /t/ENG/"',
           False, 'no assert_contains has matched this response')
    expect('refetch without its own sentinel',
           'assert_contains "$PAGE" id=\\"board\\" "first fetch"; '
           'assert_not_contains "$ERROR_PAGE" OPS-1 "second fetch"',
           False, 'no assert_contains has matched this response')

    # The honest cases still behave as before.
    expect('sentinel then absence', 'assert_contains "$PAGE" id=\\"board\\" s; assert_not_contains "$PAGE" OPS-1 n', True)
    expect('sentinel then presence', 'assert_contains "$PAGE" id=\\"board\\" s; assert_not_contains "$PAGE" ENG-1 n',
           False, "did not expect 'ENG-1'")
    expect('sentinel survives positives on other responses',
           'assert_contains "$PAGE" ENG-1 s; for i in $(seq 1 20); do assert_contains "other $i" other o; done; '
           'assert_not_contains "$PAGE" OPS-1 n', True)
    expect('large matched page', 'big="$PAGE$(printf "%200000s" tail)"; assert_contains "$big" ENG-1 s; '
           'assert_not_contains "$big" OPS-1 n', True)

    if failures:
        sys.exit(f'{lib}: {len(failures)} case(s) wrong:\n' + '\n'.join(failures))
print('negative assertions: empty, unvouched and refetched responses fail; sentinel-backed absence passes')
