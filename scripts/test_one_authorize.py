"""One place puts a credential on a request (LLL-925).

Local boards share addresses, so a token may go to a local url only after
the CLI checked which board answers there. pb.authorize enforces that, and
it can only do so if every request path goes through it: this test fails
when any other line in src/ sets an Authorization header, so a new request
path cannot skip the board check. Tests are skipped: they read the header,
they do not send one.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
SETS = re.compile(r'\.(Set|Add)\(\s*"Authorization"')
ALLOWED = {'src/pb/client.lis'}


class OneAuthorize(unittest.TestCase):
    def test_only_authorize_sets_the_authorization_header(self):
        found = []
        for path in sorted((ROOT / 'src').rglob('*.lis')):
            rel = path.relative_to(ROOT).as_posix()
            if rel.endswith('.test.lis'):
                continue
            for n, line in enumerate(path.read_text().splitlines(), 1):
                if SETS.search(line):
                    found.append((rel, n, line.strip()))
        stray = [f for f in found if f[0] not in ALLOWED]
        self.assertEqual(stray, [], 'set Authorization through pb.authorize, which checks the board first')
        # In client.lis, once: inside authorize.
        self.assertEqual(len(found), 1, found)
        source = (ROOT / 'src/pb/client.lis').read_text()
        body = source[source.index('pub fn authorize('):]
        body = body[:body.index('\n}\n')]
        self.assertIn('"Authorization"', body)


if __name__ == '__main__':
    unittest.main()
