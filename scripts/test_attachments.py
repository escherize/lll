#!/usr/bin/env python3
"""Real CLI and board attachment lifecycle on an isolated e2e service."""
from allowed_login import confirm_admin  # LLL-910: scripted admin commands are confirmed
import base64
import struct
import zlib
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
from browser_session import new_session, open_session, require_result, require_browser
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

binary, api, board = sys.argv[1:]
env = dict(os.environ, LLL_URL=api, LLL_TEAM='ATT35')
cookie = 'lll_board=' + os.environ['LLL_TEST_BOARD_TOKEN']


def cli(*args, success=True, cwd=None):
    result = subprocess.run([binary, *confirm_admin(args)], env=env, text=True, capture_output=True, timeout=30, cwd=cwd)
    assert (result.returncode == 0) == success, result.stderr
    return result.stdout if success else result.stderr


def request(url, data=None, headers=None):
    try:
        with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers or {}), timeout=30) as response:
            return response.status, response.headers, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.headers, error.read()


cli('team', 'create', '--key', 'ATT35', '-n', 'Attachment verification')
issue = json.loads(cli('issue', 'create', 'Attachment lifecycle', '--description', 'Preserve description', '--json'))
key = f"ATT35-{issue['number']}"


def view():
    return json.loads(cli('issue', 'view', key, '--json'))


def stable(record):
    return {k: v for k, v in record.items() if k not in ['attachments', 'updated', 'last_activity']}


cli('issue', 'claim', key)
cli('issue', 'comment', key, '-b', 'Preserve claim and comment')
before = view()
# A real-sized raster fixture, generated without image/library dependencies.
def chunk(kind, body):
    return struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body))
width, height = 320, 120
pixels = b''.join(b'\0' + bytes([40, 90 + row, 130]) * width for row in range(height))
png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(pixels)) + chunk(b'IEND', b'')
with tempfile.TemporaryDirectory(prefix='lll-35-files-') as directory:
    root = Path(directory)
    image = root / 'shot.png'; image.write_bytes(png)
    report = root / '-report with spaces.html'; report.write_text('<script>window.attachmentExecuted=true</script><h1>Report</h1>')
    cli('issue', 'attach', board + '/issue/' + key + '?source=test#files', str(image))
    cli('issue', 'attach', key, '--', report.name, cwd=root)
    saved = view()
    assert len(saved['attachments']) == 2
    assert saved['last_activity'] >= before['last_activity']
    assert stable(saved) == stable(before)
    for name in saved['attachments']:
        assert name in cli('issue', 'view', key)
        assert name in cli('issue', 'view', key, '--raw')
        fetched = subprocess.run([binary, 'issue', 'download', board + '/issue/' + key, name], env=env, capture_output=True, timeout=30)
        expected = png if name.endswith('.png') else report.read_bytes()
        assert fetched.returncode == 0 and fetched.stdout == expected, 'CLI download changed bytes'
        direct = f'{api}/api/files/issues/{issue["id"]}/{urllib.parse.quote(name)}'
        assert request(direct)[0] == 404, 'native file is public'
        assert request(direct, headers={'Authorization': 'Bearer ' + env['LLL_TOKEN']})[0] == 404
        url = board + '/attachments/file?' + urllib.parse.urlencode(dict(key=key, file=name))
        assert request(url)[0] == 401, 'board download bypassed its gate'
        status, headers, data = request(url, headers={'Cookie': cookie})
        assert status == 200, (status, data[:200])
        assert headers['Cache-Control'] == 'private, no-store'
        assert headers['X-Content-Type-Options'] == 'nosniff'
        assert headers['Content-Security-Policy'] == 'sandbox'
        if name.endswith('.png'):
            assert data == png and headers['Content-Disposition'].startswith('inline;')
            _, headers, _ = request(url + '&download=1', headers={'Cookie': cookie})
            assert headers['Content-Disposition'].startswith('attachment;')
            status, _, piece = request(url, headers={'Cookie': cookie, 'Range': 'bytes=0-7'})
            assert status == 206 and piece == png[:8]
        else:
            assert data == report.read_bytes()
            assert headers['Content-Disposition'].startswith('attachment;'), 'HTML must download'
    bad_url = board + '/attachments/file?' + urllib.parse.urlencode(dict(key=key, file='../not-a-file'))
    assert request(bad_url, headers={'Cookie': cookie})[0] == 404
    # Native append semantics must retain independent concurrent uploads.
    files = []
    for n in range(4):
        path = root / f'parallel-{n}.txt'; path.write_text(f'parallel {n}'); files.append(path)
    with ThreadPoolExecutor(max_workers=4) as pool:
        uploads = list(pool.map(lambda path: cli('issue', 'attach', key, str(path)), files))
    assert all(len(output.splitlines()) == 1 for output in uploads), 'upload reported another concurrent file'
    assert len(set(uploads)) == 4
    assert len(view()['attachments']) == 6, 'concurrent append lost a file'
    oversized = root / 'too-large.bin'
    with oversized.open('wb') as stream:
        stream.truncate(20 * 1024 * 1024 + 1)
    snapshot = view()
    cli('issue', 'attach', key, str(oversized), success=False)
    cli('issue', 'attach', key, str(root / 'missing'), success=False)
    cli('issue', 'detach', key, 'missing.txt', success=False)
    missing = subprocess.run([binary, 'issue', 'download', key, 'missing.txt'], env=env, capture_output=True)
    assert missing.returncode != 0 and missing.stdout == b''
    assert view() == snapshot, 'failed attachment operation changed the issue'
    removed = snapshot['attachments'][0]
    cli('issue', 'detach', key, removed)
    assert removed not in view()['attachments']
    assert stable(view()) == stable(before)
    assert request(board + '/attachments/file?' + urllib.parse.urlencode(dict(key=key, file=removed)), headers={'Cookie': cookie})[0] == 404
    # LLL-1035: the board's upload form delivered twice, one after the other or
    # overlapping, attaches the file once. Without a key each copy attaches.
    keyed = json.loads(cli('issue', 'create', 'Upload sent twice', '--json'))
    keyed_key = f"ATT35-{keyed['number']}"

    def post_upload(form_key):
        mark = 'lll-1035-boundary'
        fields = {'key': keyed_key, **({'idempotency_key': form_key} if form_key else {})}
        body = ''.join(f'--{mark}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n' for k, v in fields.items())
        body += f'--{mark}\r\nContent-Disposition: form-data; name="file"; filename="twice.txt"\r\n\r\nsent twice\r\n--{mark}--\r\n'
        status, _, answer = request(board + '/attachments/upload', body.encode(),
                                    {'Cookie': cookie, 'Origin': board, 'Content-Type': f'multipart/form-data; boundary={mark}'})
        assert status == 200 and b' hidden role="alert"' in answer, answer

    def attached():
        return len(json.loads(cli('issue', 'view', keyed_key, '--json'))['attachments'])

    for form_key, want in [('k1', 1), ('k1', 1), ('k2', 2), ('', 3), ('', 4)]:
        post_upload(form_key)
        assert attached() == want, (form_key, want, attached())
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(post_upload, ['k3'] * 4))
    assert attached() == 5, 'overlapping copies of one upload attached it more than once'
    # Keep an image, report, and video fixtures (MP4, WebM, and spoofed x.mp4)
    # for browser inspection. Removing the issue at the end of the suite disposes
    # of all fixture files with its database.
    cli('issue', 'attach', key, str(image))
    # LLL-1031: real 2s VP9-in-MP4 (1.0 KB) and VP8 WebM (800 B) plus fake x.mp4.
    mp4_bytes = base64.b64decode(
        'AAAAHGZ0eXBpc29tAAACAGlzb21pc28ybXA0MQAAAzttb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAH0AABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACZXRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAH0AAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAQAAAAEAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAB9AAAAAAAAEAAAAAAd1tZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAACgAAABQAFXEAAAAAAAtaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAFZpZGVvSGFuZGxlcgAAAAGIbWluZgAAABR2bWhkAAAAAQAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAABSHN0YmwAAACoc3RzZAAAAAAAAAABAAAAmHZwMDkAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAQABAAEgAAABIAAAAAAAAAAEYTGF2YzYzLjI0LjEwMCBsaWJ2cHgtdnA5AAAAAAAAAAAY//8AAAAUdnBjQwEAAAAACoICAgIAAAAAAApmaWVsAQAAAAAQcGFzcAAAAAEAAAABAAAAFGJ0cnQAAAAAAAAnEAAAAAAAAAAYc3R0cwAAAAAAAAABAAAACgAACAAAAAAUc3RzcwAAAAAAAAABAAAAAQAAABxzdHNjAAAAAAAAAAEAAAABAAAACgAAAAEAAAA8c3RzegAAAAAAAAAAAAAACgAAACoAAAAPAAAADwAAAA8AAAAPAAAADwAAAA8AAAAPAAAADwAAAA8AAAAUc3RjbwAAAAAAAAABAAADZwAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjMuMTYuMTAwAAAACGZyZWUAAAC5bWRhdIJJg0IAA/AD9gA4JBwYQgAAMGAAABO///ePAAAj////8xA3////+ntAAIYAQJKcAElAAAMgAABUcIYAQJKcAErAAAMgAABUcIYAQJKcAEnAAAMgAABUcIYAQJKcAEigAAMgAABUcIYAQJKcAEeAAAMgAABUcIYAQJKcAEbgAAMgAABUcIYAQJKcAEZAAAMgAABUcIYAQJKcAEXAAAMgAABUcIYAQJKcAEVAAAMgAABUcA=='
    )
    webm_bytes = base64.b64decode(
        'GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAALwEU2bdLpNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIHYTbuMU6uEElTDZ1OsggE0TbuMU6uEHFO7a1OsggLa7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmsirXsYMPQkBNgI1MYXZmNjMuMTYuMTAwV0GNTGF2ZjYzLjI2LjEwMESJiECfQAAAAAAAFlSua9euAQAAAAAAAE7XgQFzxYgOp8jfev/54ZyBACK1nIN1bmSIgQCGhVZfVlA4g4EBI+ODhAvrwgDgkLCBQLqBQJqBAlWwhFW5gQFV7oEA7AEAAAAAAAACAAASVMNn/HNzoGPAgGfImkWjh0VOQ09ERVJEh41MYXZmNjMuMTYuMTAwc3PWY8CLY8WIDqfI33r/+eFnyKFFo4dFTkNPREVSRIeUTGF2YzYzLjI0LjEwMCBsaWJ2cHhnyKFFo4hEVVJBVElPTkSHkzAwOjAwOjAyLjAwMDAwMDAwMAAfQ7Z1QR/ngQCjwoEAAICQAwCdASpAAEAAAEcIhYWIhYSIAgICdaoD+AIG6EowFWRB7sxOAP77aJf/PTNeYP8nP/25H+3I/25H/7bCAKOWgQDIANEBAAEQEAAYABhYL/QACI6AAKOWgQGQANEBAAEQEAAYABhYL/QACI6AAKOWgQJYANEBAAEQEAAYABhYL/QACI6AAKOWgQMgANEBAAEQEAAYABhYL/QACI6AAKOWgQPoANEBAAEQEAAYABhYL/QACI6AAKOWgQSwANEBAAEQEAAYABhYL/QACI6AAKOWgQV4ANEBAAEQEBRgAGFgv9AAIjoAAKOWgQZAANEBAAEQEAAYABhYL/QACI6AAKOWgQcIANEBAAEQEAAYABhYL/QACI6AABxTu2uRu4+zgQC3iveBAfGCAbXwgQM='
    )
    mp4_file = root / 'clip.mp4'; mp4_file.write_bytes(mp4_bytes)
    webm_file = root / 'clip.webm'; webm_file.write_bytes(webm_bytes)
    fake_mp4 = root / 'x.mp4'; fake_mp4.write_text('not really a video file')
    cli('issue', 'attach', key, str(mp4_file))
    mp4_stored = view()['attachments'][-1]
    cli('issue', 'attach', key, str(webm_file))
    webm_stored = view()['attachments'][-1]
    cli('issue', 'attach', key, str(fake_mp4))
    fake_stored = view()['attachments'][-1]
    for stored, raw_bytes, mime_want, is_inline in [
        (mp4_stored, mp4_bytes, 'video/mp4', True),
        (webm_stored, webm_bytes, 'video/webm', True),
        (fake_stored, fake_mp4.read_bytes(), 'text/plain', False),
    ]:
        vurl = board + '/attachments/file?' + urllib.parse.urlencode(dict(key=key, file=stored))
        status, headers, body = request(vurl, headers={'Cookie': cookie})
        assert status == 200 and body == raw_bytes, (stored, status)
        assert headers['X-Content-Type-Options'] == 'nosniff'
        assert headers['Content-Security-Policy'] == 'sandbox'
        assert headers['Cache-Control'] == 'private, no-store'
        assert headers['Content-Type'].startswith(mime_want), (stored, headers['Content-Type'])
        if is_inline:
            assert headers['Content-Disposition'].startswith('inline;'), (stored, headers['Content-Disposition'])
            _, dl_headers, _ = request(vurl + '&download=1', headers={'Cookie': cookie})
            assert dl_headers['Content-Disposition'].startswith('attachment;'), stored
            rstatus, rheaders, rpiece = request(vurl, headers={'Cookie': cookie, 'Range': 'bytes=0-15'})
            assert rstatus == 206 and rpiece == raw_bytes[:16], (stored, rstatus, len(rpiece))
        else:
            assert headers['Content-Disposition'].startswith('attachment;'), (stored, headers['Content-Disposition'])
    # A member scoped to another team gets 404 for the video attachment (LLL-1031).
    cli('team', 'create', '--key', 'ATTOTHER', '-n', 'Other team for attachment scope')
    invite_out = cli('member', 'invite', 'att-outsider', '--email', 'att-outsider@local.invalid', '--team', 'ATTOTHER')
    outsider_pw = re.search(r'temporary password: (\S+)', invite_out).group(1)
    auth_status, _, auth_body = request(
        api + '/api/collections/members/auth-with-password',
        data=json.dumps({'identity': 'att-outsider@local.invalid', 'password': outsider_pw}).encode(),
        headers={'Content-Type': 'application/json'},
    )
    assert auth_status == 200, (auth_status, auth_body)
    outsider_tok = json.loads(auth_body.decode())['token']
    mp4_url = board + '/attachments/file?' + urllib.parse.urlencode(dict(key=key, file=mp4_stored))
    assert request(mp4_url, headers={'Cookie': 'lll_board=' + outsider_tok})[0] == 404, 'other-team member accessed video'
    limited = json.loads(cli('issue', 'create', 'Attachment count limit', '--json'))
    limit_key = f"ATT35-{limited['number']}"
    for _ in range(20):
        cli('issue', 'attach', limit_key, str(image))
    limit_before = cli('issue', 'view', limit_key, '--json')
    assert len(json.loads(limit_before)['attachments']) == 20
    cli('issue', 'attach', limit_key, str(image), success=False)
    assert cli('issue', 'view', limit_key, '--json') == limit_before
    cli('team', 'archive', 'ATT35')
    snapshot = view()
    cli('issue', 'attach', key, str(image), success=False)
    cli('issue', 'detach', key, snapshot['attachments'][0], success=False)
    assert view() == snapshot
    cli('team', 'unarchive', 'ATT35')

print('Attachments: append/concurrency, protected byte-exact downloads, HTML download, range, removal, failure preservation and archive guards passed')
print('Attachment browser fixture:', key)

# Browser checks use the same database and fixture, with an isolated session.
if require_browser('attachments browser check'):
    session = new_session()
    Path('/tmp/lll-35-browser-upload.txt').write_text('Browser attachment fixture\n')
    try:
        open_session(session, board + '/?board_token=' + os.environ['LLL_TEST_BOARD_TOKEN'])
        result = subprocess.run(['playwright-cli', '-s=' + session, 'run-code', (Path(__file__).resolve().parent / 'browser_attachments.js').read_text()], text=True, capture_output=True, timeout=90)
        output = result.stdout + result.stderr
        Path('/tmp/lll-35-browser-gate.log').write_text(output)
        require_result(result, 'Attachment browser passed', board)
        print('Attachment browser: real upload/removal, rejected retry, live counts, drafts and responsive screenshots passed')
    finally:
        subprocess.run(['playwright-cli', '-s=' + session, 'close'], capture_output=True, timeout=15)
