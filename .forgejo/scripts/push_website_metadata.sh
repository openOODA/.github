#!/usr/bin/env bash
# Gate public website metadata without credentials, then push it in a separate trusted step.
set -euo pipefail
export OO_WORK_ROOT="${OO_WORK_ROOT:-$PWD}"
export PACKAGE_NAME="${PACKAGE_NAME:?PACKAGE_NAME is required}"
MODE="${1:?usage: push_website_metadata.sh gate|push}"
CATALOG="$OO_WORK_ROOT/catalog"
WEBSITE="$OO_WORK_ROOT/website"

if [[ "$MODE" == gate ]]; then
    make -C "$WEBSITE" forgejo-metadata CATALOG_ROOT="$CATALOG"
    make -C "$WEBSITE" assets
    make -C "$WEBSITE" verify test
    CATALOG_ROOT="$CATALOG" "$WEBSITE/.github/scripts/forgejo_metadata.sh" --check
    "$WEBSITE/.github/scripts/assets.sh" --check
    exit 0
fi
if [[ "$MODE" != push ]]; then
    echo 'usage: push_website_metadata.sh gate|push' >&2
    exit 2
fi

python3 - <<'PY'
import os
import subprocess
from pathlib import Path

root = Path(os.environ['OO_WORK_ROOT'])
package = os.environ['PACKAGE_NAME']
catalog = root / 'catalog'
website = root / 'website'
rows = [line.split('|') for line in (catalog / 'index').read_text().splitlines()
        if line.startswith(package + '|')]
if len(rows) != 1:
    raise SystemExit('public catalog package row is not unique')
version = rows[0][1]


def run(args, check=True):
    proc = subprocess.run(['git', '-C', str(website)] + args, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True)
    if check and proc.returncode:
        raise SystemExit(f"git {args[0]} failed: {(proc.stderr or proc.stdout).strip()}")
    return proc


def lines(args):
    return {line for line in run(args).stdout.splitlines() if line}


allowed = {'docs/js/software.js', 'docs/index.html', 'docs/software.html'}
tracked = lines(['diff', '--name-only'])
untracked = lines(['ls-files', '--others', '--exclude-standard'])
if untracked:
    raise SystemExit(f'unapproved untracked website files: {sorted(untracked)}')
if not tracked <= allowed:
    raise SystemExit(f'unapproved website diff: {sorted(tracked - allowed)}')
run(['diff', '--check'])
for path in sorted(tracked):
    run(['add', '--', path])
staged = lines(['diff', '--cached', '--name-only'])
if not staged <= allowed or lines(['diff', '--name-only']):
    raise SystemExit('website staging contains unapproved or unstaged changes')
run(['diff', '--cached', '--check'])
if not staged:
    print('website: public metadata already current; no commit needed')
    raise SystemExit(0)
run(['-c', 'user.name=openOODA Actions', '-c', 'user.email=actions@openooda.org',
     'commit', '-m', f'update public metadata for {package} {version} [skip ci]'])
run(['push', 'origin', 'HEAD:master'])
local = run(['rev-parse', 'HEAD']).stdout.strip()
remote = run(['ls-remote', 'origin', 'refs/heads/master']).stdout.strip()
if not remote.startswith(local + '\t'):
    raise SystemExit('website: remote master does not match pushed HEAD')
print(f'website: pushed verified public metadata commit {local[:12]}')
PY
