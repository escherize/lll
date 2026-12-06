#!/usr/bin/env python3
"""LLL-885: a watch retries failed log pages without another realtime push."""
import http.server
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

from local_http import LocalHTTPServer

binary = str(Path(sys.argv[1]).resolve())
stop = threading.Event()
attempts = []
lookups = []
mode = 'retry'


class API(http.server.BaseHTTPRequestHandler):
    def answer(self, body, status=200):
        raw = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Length', str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        path = urlsplit(self.path)
        if path.path == '/api/lll/activity':
            return self.answer({'supported': True, 'log': 'fake', 'floor': 0, 'head': 101})
        if path.path == '/api/collections/teams/records':
            return self.answer({'items': [{'id': 't1', 'key': 'TEST'}]})
        if path.path == '/api/collections/members/records':
            return self.answer({'items': [{'id': 'm1', 'name': 'Ada'}]})
        if path.path == '/api/collections/audit_events/records':
            after = int(parse_qs(path.query)['filter'][0].split('seq > ')[1].split()[0])
            attempts.append((after, time.monotonic()))
            if mode == 'refused':
                return self.answer({'status': 400, 'message': 'invalid filter'}, 400)
            if mode == 'rejected':
                return self.answer({'status': 401, 'message': 'The request requires valid record authorization token.'}, 401)
            if after == 100:
                n = sum(a == 100 for a, _ in attempts)
                if n in (1, 2):
                    return self.answer({'message': 'temporarily unavailable'}, 503)
                if n == 3:
                    # A severed transport, including incomplete body reads.
                    self.send_response(200)
                    self.send_header('Content-Length', '1000')
                    self.end_headers()
                    self.wfile.write(b'{"items":')
                    return
            return self.answer({'items': [
                {'seq': n, 'collection': 'issues', 'record': f'r{n}', 'issue': f'r{n}',
                 'action': 'update', 'number': n, 'team': 't1', 'changes': {}}
                for n in range(after + 1, min(after + 100, 101) + 1)]})
        if path.path == '/api/collections/issues/records':
            ids = parse_qs(path.query)['filter'][0]
            lookups.append(ids)
            if "'r101'" in ids and sum("'r101'" in f for f in lookups) == 1:
                return self.answer({'message': 'temporarily unavailable'}, 500)
            return self.answer({'items': [
                {'id': f'r{n}', 'number': n} for n in range(1, 102) if f"'r{n}'" in ids]})
        assert path.path == '/api/realtime', self.path
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(b'event: PB_CONNECT\ndata: {"clientId":"c1"}\n\n')
        self.wfile.flush()
        stop.wait(45)

    def do_POST(self):
        self.rfile.read(int(self.headers.get('Content-Length', '0')))
        self.send_response(204)
        self.end_headers()

    def log_message(self, *_):
        pass


with tempfile.TemporaryDirectory(prefix='lll-watch-drain-') as directory:
    root = Path(directory)
    server = LocalHTTPServer(('127.0.0.1', 0), API)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    env = {k: v for k, v in os.environ.items()
           if not k.startswith('LLL_') and k != 'XDG_CONFIG_HOME'}
    env.update(HOME=directory, LLL_CONFIG_HOME=str(root / 'config'),
               LLL_URL=f'http://127.0.0.1:{server.server_port}', LLL_TOKEN='unused')
    args = [binary, 'watch', '--json', '--activity', '--after', 'v1.fake.0']
    try:
        out, err = root / 'out', root / 'err'
        with out.open('w') as stdout, err.open('w') as stderr:
            process = subprocess.Popen(args, cwd=root, env=env, stdout=stdout, stderr=stderr)
        try:
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if len(out.read_text().splitlines()) >= 101 or process.poll() is not None:
                    break
                time.sleep(0.05)
            assert process.poll() is None, err.read_text()
            events = [json.loads(line) for line in out.read_text().splitlines()]
            assert [e['seq'] for e in events] == list(range(1, 102)), (len(events), err.read_text())
            assert [e['cursor'] for e in events] == [f'v1.fake.{n}' for n in range(1, 102)]
            assert [e['record']['id'] for e in events] == [f'r{n}' for n in range(1, 102)]
            assert [a for a, _ in attempts] == [0, 100, 100, 100, 100, 100], attempts
            assert all(b - a >= 0.9 for (_, a), (_, b) in zip(attempts[1:], attempts[2:])), attempts
        finally:
            process.kill()
            process.wait(timeout=5)

        mode = 'refused'
        attempts.clear()
        result = subprocess.run(args, cwd=root, env=env, text=True, capture_output=True, timeout=10)
        assert result.returncode == 1 and not result.stdout, result
        assert 'invalid filter' in result.stderr and len(attempts) == 1, (result, attempts)

        # A rejected token is not transient: exit 6 (not authenticated), the
        # CLI's code for it (docs/cli-contract.md), after one attempt.
        mode = 'rejected'
        attempts.clear()
        result = subprocess.run(args, cwd=root, env=env, text=True, capture_output=True, timeout=10)
        assert result.returncode == 6 and not result.stdout, result
        assert len(attempts) == 1, (result, attempts)
    finally:
        stop.set()
        server.shutdown()
        server.server_close()
        thread.join()

print('watch drain: retries 503, truncated response and enrichment 500 from the unfinished page; 400 exits 1, 401 exits 6')
