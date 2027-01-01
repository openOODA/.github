#!/usr/bin/env bash
# Configure environment-referencing Git credentials without persisting the token.
set -euo pipefail
export OO_WORK_ROOT="${OO_WORK_ROOT:-$PWD}"
export FORGEJO_TOKEN="${FORGEJO_TOKEN:?FORGEJO_TOKEN is required}"
export FORGEJO_BASE_URL="${FORGEJO_BASE_URL:?FORGEJO_BASE_URL is required}"

python3 - "$@" <<'PY'
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from urllib.parse import urlsplit

repositories = sys.argv[1:]
if not repositories:
    raise SystemExit('usage: forgejo_git_auth.sh owner/repo [owner/repo ...]')
base = os.environ['FORGEJO_BASE_URL'].rstrip('/')
token = os.environ['FORGEJO_TOKEN']
parsed = urlsplit(base)
if parsed.scheme != 'https' or not parsed.hostname or parsed.username or parsed.password or parsed.query or parsed.fragment:
    raise SystemExit('FORGEJO_BASE_URL must be a plain HTTPS origin')


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def run(args):
    proc = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True)
    if proc.returncode:
        raise SystemExit(f'git configuration failed for {args[0]}')
    return proc.stdout.strip()


request = Request(base + '/api/v1/user', headers={'Authorization': 'token ' + token})
try:
    with build_opener(ProxyHandler({}), NoRedirect()).open(request, timeout=30) as response:
        if response.status != 200:
            raise SystemExit('Forgejo user lookup failed')
        value = json.loads(response.read())
except Exception as exc:
    raise SystemExit('Forgejo user lookup failed') from exc
login = value.get('login', '')
if re.fullmatch(r'[A-Za-z0-9_.-]+', login) is None:
    raise SystemExit('Forgejo user lookup returned an invalid login')

root = Path(os.environ['OO_WORK_ROOT'])
for full_name in repositories:
    if re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', full_name) is None:
        raise SystemExit('invalid repository name')
    repo = root / full_name.split('/', 1)[1]
    origin = run(['git', '-C', str(repo), 'remote', 'get-url', 'origin'])
    normalized = origin.rstrip('/')
    if normalized.endswith('.git'):
        normalized = normalized[:-4]
    expected = base + '/' + full_name
    if normalized != expected:
        raise SystemExit(f'origin mismatch for {full_name}; refusing to configure credentials')
    helper = f'!f() {{ printf \'%s\\n\' "username={login}" "password=$FORGEJO_TOKEN"; }}; f'
    run(['git', '-C', str(repo), 'config', '--local', 'credential.helper', helper])
    stored = run(['git', '-C', str(repo), 'config', '--local', '--get', 'credential.helper'])
    if '$FORGEJO_TOKEN' not in stored or token in stored:
        raise SystemExit(f'credential helper verification failed for {full_name}')
    local_config = run(['git', '-C', str(repo), 'config', '--local', '--list'])
    if token in local_config:
        raise SystemExit(f'token found in Git config for {full_name}')
    print(f'Configured environment-referencing Git credentials for {full_name}; token not stored')
PY
