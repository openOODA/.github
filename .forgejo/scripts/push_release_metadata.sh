#!/usr/bin/env bash
# Commit and push only the reviewed catalog/install metadata after release readback.
set -euo pipefail
export OO_WORK_ROOT="${OO_WORK_ROOT:-$PWD}"
export PACKAGE_NAME="${PACKAGE_NAME:?PACKAGE_NAME is required}"

python3 - <<'PY'
import json
import os
import subprocess
from pathlib import Path

root = Path(os.environ['OO_WORK_ROOT'])
package = os.environ['PACKAGE_NAME']
catalog = root / 'catalog'
install = root / 'install'
complete = json.loads((root / 'state' / 'upload-complete.json').read_text())
require_package = complete.get('package')
if require_package != package:
    raise SystemExit('upload/package identity mismatch')
version = complete['version']


def run(repo, args, check=True):
    proc = subprocess.run(['git', '-C', str(repo)] + args, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True)
    if check and proc.returncode:
        raise SystemExit(f"git {args[0]} failed in {repo.name}: {(proc.stderr or proc.stdout).strip()}")
    return proc


def lines(repo, args):
    return {line for line in run(repo, args).stdout.splitlines() if line}


def review(repo, allowed):
    tracked = lines(repo, ['diff', '--name-only'])
    untracked = lines(repo, ['ls-files', '--others', '--exclude-standard'])
    if untracked:
        raise SystemExit(f'unapproved untracked files in {repo.name}: {sorted(untracked)}')
    if not tracked <= allowed:
        raise SystemExit(f'unapproved diff in {repo.name}: {sorted(tracked - allowed)}')
    run(repo, ['diff', '--check'])
    for path in sorted(tracked):
        run(repo, ['add', '--', path])
    staged = lines(repo, ['diff', '--cached', '--name-only'])
    if not staged <= allowed:
        raise SystemExit(f'unapproved staged diff in {repo.name}: {sorted(staged - allowed)}')
    if lines(repo, ['diff', '--name-only']):
        raise SystemExit(f'unstaged changes remain in {repo.name}')
    run(repo, ['diff', '--cached', '--check'])
    return staged


def commit_and_push(repo, staged, message):
    if not staged:
        print(f'{repo.name}: metadata already current; no commit needed')
        return
    run(repo, ['-c', 'user.name=openOODA Actions', '-c', 'user.email=actions@openooda.org',
               'commit', '-m', message])
    run(repo, ['push', 'origin', 'HEAD:master'])
    local = run(repo, ['rev-parse', 'HEAD']).stdout.strip()
    remote_line = run(repo, ['ls-remote', 'origin', 'refs/heads/master']).stdout.strip()
    if not remote_line.startswith(local + '\t'):
        raise SystemExit(f'{repo.name}: remote master does not match pushed HEAD')
    print(f'{repo.name}: pushed verified metadata commit {local[:12]}')


layers = [path for path in (catalog / 'layers').glob(f'*/{package}') if path.is_dir()]
if len(layers) != 1:
    raise SystemExit('package layer directory is not unique')
layer = layers[0].parent.name
allowed_catalog = {
    'SHA256SUMS', 'SHA256SUMS.sig', 'index', 'index.sig',
    f'layers/{layer}/{package}/manifest', f'layers/{layer}/{package}/{package}.oo',
}
staged = review(catalog, allowed_catalog)
commit_and_push(catalog, staged, f'publish {package} {version} catalog metadata [skip ci]')
staged = review(install, {'versions.toml'})
commit_and_push(install, staged, f'publish {package} {version} install ledger [skip ci]')
PY
