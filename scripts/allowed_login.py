"""A test identity that is a person's saved login with agents allowed (LLL-910).

The CLI refuses an agent label on a person's token, and an LLL_TOKEN cannot
opt in: only a login saved in the home config can, with `agents = "allow"`,
which `lll login --allow-agents` writes at a terminal. Suites that exercise
agent labels on a person stand in for that person here: the returned
environment has no LLL_TOKEN and an LLL_CONFIG_HOME whose lll.toml holds the
url, the token and the setting.
"""

import hashlib
import json
import os
from pathlib import Path


def allowed_login(env, token, root, url=None):
    """env with `token` as a saved login under `root` that allows agents."""
    url = url or env['LLL_URL']
    home = Path(root) / ('login-' + hashlib.sha256(token.encode()).hexdigest()[:12])
    (home / 'lll').mkdir(parents=True, exist_ok=True)
    path = home / 'lll' / 'lll.toml'
    path.write_text(f'url = {json.dumps(url)}\ntoken = {json.dumps(token)}\nagents = "allow"\n')
    os.chmod(path, 0o600)
    out = {k: v for k, v in env.items() if k not in ('LLL_TOKEN', 'XDG_CONFIG_HOME')}
    out['LLL_CONFIG_HOME'] = str(home)
    return out


ADMIN_VERBS = {
    ('member', 'create'), ('member', 'add'), ('member', 'delete'), ('member', 'access'),
    ('member', 'permissions'), ('member', 'set-password'), ('member', 'invite'),
    ('token', 'create'), ('bot', 'rotate'), ('bot', 'disable'), ('bot', 'remove'),
}


def confirm_admin(argv):
    """argv with --confirm-admin when it is an admin command (LLL-910).

    A suite that tests the server's own rules for an admin command runs it
    without a terminal, where the CLI refuses it unless it is confirmed. Help
    requests take no flag. Issue verbs are admin only with --force.
    """
    argv = tuple(argv)
    if '--help' in argv or '-h' in argv or '--confirm-admin' in argv:
        return argv
    admin = tuple(argv[:2]) in ADMIN_VERBS or (
        argv[:1] == ('issue',) and argv[1:2] in (('release',), ('close',), ('update',), ('delete',))
        and '--force' in argv)
    if not admin:
        return argv
    # Before an end-of-options marker, where it is still a flag.
    at = argv.index('--') if '--' in argv else len(argv)
    return (*argv[:at], '--confirm-admin', *argv[at:])
