#!/usr/bin/env bash
# Prepare or publish a verified package into the rolling Forgejo hub release.
# The prepare mode performs reads/signing/local gates only; upload mode writes the release.
set -euo pipefail

MODE="${1:?usage: forgejo_publish.sh prepare|upload}"
export OO_WORK_ROOT="${OO_WORK_ROOT:-$PWD}"
export PACKAGE_NAME="${PACKAGE_NAME:?PACKAGE_NAME is required}"
export SOURCE_REF="${SOURCE_REF:?SOURCE_REF is required}"
export RUN_ID="${RUN_ID:?RUN_ID is required}"
export FORGEJO_BASE_URL="${FORGEJO_BASE_URL:?FORGEJO_BASE_URL is required}"
export FORGEJO_REPO="${FORGEJO_REPO:-openOODA/install}"
export OO_HUB_RELEASE="${OO_HUB_RELEASE:-hub}"
export OO_MINISIGN_KEY="${OO_MINISIGN_KEY:?OO_MINISIGN_KEY key-file path is required}"
export MINISIGN_KEY="${MINISIGN_KEY:-$OO_MINISIGN_KEY}"
export OO_CBOM_SK="${OO_CBOM_SK:?OO_CBOM_SK key-file path is required}"
export OO_CBOM_SK2="${OO_CBOM_SK2:?OO_CBOM_SK2 key-file path is required}"
export OO_CBOM_PK="${OO_CBOM_PK:?OO_CBOM_PK key-file path is required}"
export OO_CBOM_PK2="${OO_CBOM_PK2:?OO_CBOM_PK2 key-file path is required}"

python3 - "$MODE" <<'PY'
import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import stat
import struct
import subprocess
import sys
import time
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from http.client import HTTPException

mode = sys.argv[1]
root = Path(os.environ['OO_WORK_ROOT'])
source = root / 'source'
artifacts = root / 'artifacts'
catalog = root / 'catalog'
install = root / 'install'
stage = root / 'stage'
state = root / 'state'
package = os.environ['PACKAGE_NAME']
source_ref = os.environ['SOURCE_REF']
run_id = os.environ['RUN_ID']
repo = os.environ['FORGEJO_REPO']
tag = os.environ['OO_HUB_RELEASE']
key_path = Path(os.environ['OO_MINISIGN_KEY'])
public_key = catalog / 'registry.pub'
ooda_sign = os.environ.get('OODA_SIGN', str(Path.home() / '.openooda/bin/ooda-sign'))


class Fail(Exception):
    pass


class TransportError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise Fail(message)


def run(args, cwd=None, timeout=None):
    try:
        proc = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        raise Fail(f'command timed out: {args[0]}') from exc
    if proc.returncode:
        output = (proc.stdout + '\n' + proc.stderr).strip()
        raise Fail(f"command failed ({proc.returncode}): {args[0]} {args[1] if len(args) > 1 else ''}\n{output[-5000:]}")
    return proc.stdout


def unique_paths(paths):
    values = []
    for path in paths:
        value = str(path)
        if value not in values:
            values.append(value)
    return values


key_dirs = unique_paths(Path(os.environ[name]).parent for name in (
    'OO_MINISIGN_KEY', 'MINISIGN_KEY', 'OO_CBOM_SK', 'OO_CBOM_SK2',
    'OO_CBOM_PK', 'OO_CBOM_PK2',
))


def make_command(repo, targets, extra_read=(), extra_write=()):
    read_paths = [Path.home() / '.openooda', repo, Path('/usr'), Path('/lib'), Path('/lib64')]
    for name in ('OODA_RUNTIME_ROOT', 'OODA_STANDARD_ROOT'):
        if os.environ.get(name):
            read_paths.append(Path(os.environ[name]))
    for name in ('OODA_COMPILER', 'OODA_SIGN', 'OODA_VERIFY', 'OODACODEX'):
        if os.environ.get(name):
            read_paths.append(Path(os.environ[name]).parent)
    read_paths.extend(extra_read)
    write_paths = [repo, *extra_write]
    read_value = ':'.join(unique_paths(read_paths))
    write_value = ':'.join(unique_paths(write_paths))
    for value in unique_paths([*read_paths, *write_paths]):
        require(':' not in value and '\n' not in value and '\r' not in value,
                'unsafe capability path')
    return ['make', '-C', str(repo), f'OODA_READDIR={read_value}',
            f'OODA_WRITEDIR={write_value}'] + list(targets)


def verify_cbom_direct(cbom_out):
    cbom_out = Path(cbom_out)
    read_paths = [Path.home() / '.openooda', catalog, cbom_out.parent,
                  Path('/usr'), Path('/lib'), Path('/lib64')]
    for name in ('OODA_RUNTIME_ROOT', 'OODA_STANDARD_ROOT'):
        if os.environ.get(name):
            read_paths.append(Path(os.environ[name]))
    for name in ('OODA_COMPILER', 'OODA_SIGN', 'OODA_VERIFY', 'OODACODEX'):
        if os.environ.get(name):
            read_paths.append(Path(os.environ[name]).parent)
    read_paths.extend(key_dirs)
    write_paths = [catalog, cbom_out.parent]
    read_value = ':'.join(unique_paths(read_paths))
    write_value = ':'.join(unique_paths(write_paths))
    for value in unique_paths([*read_paths, *write_paths]):
        require(':' not in value and '\n' not in value and '\r' not in value,
                'unsafe capability path')
    run(['/usr/bin/env', '-u', 'FORGEJO_TOKEN',
         f'OODA_FS_READDIR={read_value}', f'OODA_FS_WRITEDIR={write_value}',
         ooda_sign, 'cbom', 'verify', str(cbom_out),
         '--pk', os.environ['OO_CBOM_PK'], '--pk2', os.environ['OO_CBOM_PK2'],
         '--sig-file', str(cbom_out) + '.cosig'])


def sha_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha_file(path):
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def parse_sums(data):
    text = data.decode('utf-8')
    rows = {}
    previous = None
    for line in text.splitlines():
        if not line:
            continue
        match = re.fullmatch(r'([0-9a-f]{64})  ([A-Za-z0-9][A-Za-z0-9._-]*)', line)
        require(match is not None, f'malformed SHA256SUMS row: {line!r}')
        digest, name = match.groups()
        require(name not in rows, f'duplicate SHA256SUMS asset: {name}')
        require(not re.search(r'\.(?:sig|minisig|cosig)$', name), f'signature row in master sums: {name}')
        require(previous is None or name > previous, 'master SHA256SUMS is not sorted')
        rows[name] = digest
        previous = name
    require(rows, 'master SHA256SUMS is empty')
    return rows


def sums_bytes(rows):
    return ''.join(f'{rows[name]}  {name}\n' for name in sorted(rows)).encode()


def verify_minisign(message, signature, pub=public_key):
    run(['minisign', '-Vm', str(message), '-x', str(signature), '-p', str(pub), '-q'])


def sign_file(path, signature):
    run(['minisign', '-S', '-s', str(key_path), '-m', str(path), '-x', str(signature)])
    verify_minisign(path, signature)


def semver(value):
    match = re.fullmatch(r'(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', value)
    require(match is not None, f'invalid semantic version: {value}')
    return tuple(int(part) for part in match.groups())


def pkg_field(text, key):
    match = re.search(rf'(?m)^{re.escape(key)}=(.*)$', text)
    return match.group(1).strip() if match else ''


def git_output(repo_path, args):
    return run(['git', '-C', str(repo_path)] + args).strip()


def changed_paths(repo_path):
    tracked = set(git_output(repo_path, ['diff', '--name-only']).splitlines())
    untracked = set(git_output(repo_path, ['ls-files', '--others', '--exclude-standard']).splitlines())
    tracked.discard('')
    untracked.discard('')
    return tracked, untracked


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Forgejo:
    def __init__(self, base, repository, release, token=''):
        parsed = urlsplit(base)
        require(parsed.scheme == 'https' and parsed.hostname, 'Forgejo base URL must be HTTPS')
        require(not parsed.username and not parsed.password, 'Forgejo base URL contains userinfo')
        require(not parsed.query and not parsed.fragment, 'Forgejo base URL contains query/fragment')
        require(re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', repository) is not None, 'invalid Forgejo repository')
        require(re.fullmatch(r'[A-Za-z0-9_.-]+', release) is not None, 'invalid release tag')
        self.base = base.rstrip('/')
        self.repo = repository
        self.tag = release
        self.token = token
        self.opener = build_opener(ProxyHandler({}), NoRedirect())

    def raw(self, method, url, data=None, headers=None, auth=False, timeout=60):
        request = Request(url, data=data, headers=headers or {}, method=method)
        if auth:
            require(self.token, 'FORGEJO_TOKEN is required for this write')
            request.add_unredirected_header('Authorization', 'token ' + self.token)
        try:
            with self.opener.open(request, timeout=timeout) as response:
                return response.status, response.read(), response.headers
        except HTTPError as exc:
            return exc.code, exc.read(), exc.headers
        except (URLError, HTTPException, TimeoutError, OSError) as exc:
            raise TransportError(f'{method} {urlsplit(url).path} failed: {type(exc).__name__}') from exc

    def json(self, method, path, expected=(200,), auth=False, data=None, headers=None, timeout=60):
        status, body, _ = self.raw(method, self.base + path, data, headers, auth, timeout)
        require(status in expected, f'{method} {path} returned HTTP {status}')
        try:
            return json.loads(body)
        except (ValueError, UnicodeDecodeError) as exc:
            raise Fail(f'{method} {path} returned invalid JSON') from exc

    def release(self):
        return self.json('GET', f'/api/v1/repos/{self.repo}/releases/tags/{quote(self.tag)}')

    def assets(self, release_id, auth=False):
        path = f'/api/v1/repos/{self.repo}/releases/{release_id}/assets'
        status, body, headers = self.raw('GET', self.base + path, auth=auth)
        require(status == 200, f'asset list returned HTTP {status}')
        link = headers.get('Link', '')
        total = headers.get('X-Total-Count', '')
        require('rel="next"' not in link, 'asset pagination requires explicit support; refusing a partial list')
        values = json.loads(body)
        require(isinstance(values, list), 'asset list is not an array')
        if total:
            require(int(total) == len(values), 'asset list is truncated')
        names = [item.get('name') for item in values]
        require(all(isinstance(name, str) and name for name in names), 'asset with missing name')
        require(len(names) == len(set(names)), 'duplicate asset names in hub release')
        return values

    def download(self, name, destination=None):
        path = f'/{self.repo}/releases/download/{quote(self.tag)}/{quote(name)}'
        url = self.base + path
        for _ in range(5):
            status, body, headers = self.raw('GET', url, timeout=600)
            if status in {301, 302, 303, 307, 308}:
                location = headers.get('Location', '')
                require(location, 'redirect without Location')
                url = urljoin(url, location)
                require(urlsplit(url).scheme == 'https' and url.startswith(self.base + '/'),
                        'cross-origin release download refused')
                continue
            require(status == 200, f'download {name} returned HTTP {status}')
            if destination is None:
                return body
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(body)
            return destination
        raise Fail(f'too many redirects downloading {name}')

    def contents(self, repository, name):
        path = f'/api/v1/repos/{repository}/contents/{quote(name)}'
        value = self.json('GET', path)
        require(value.get('encoding') == 'base64' and 'content' in value, f'cannot read {repository}/{name}')
        return base64.b64decode(value['content'])

    def upload(self, path, asset_name, release_id):
        boundary = secrets.token_hex(16)
        safe_name = asset_name.replace('\\', '\\\\').replace('"', '\\"')
        head = (f'--{boundary}\r\nContent-Disposition: form-data; name="attachment"; '
                f'filename="{safe_name}"\r\nContent-Type: application/octet-stream\r\n\r\n').encode()
        tail = f'\r\n--{boundary}--\r\n'.encode()

        def chunks():
            yield head
            with path.open('rb') as handle:
                for chunk in iter(lambda: handle.read(1024 * 1024), b''):
                    yield chunk
            yield tail

        headers = {
            'Content-Type': f'multipart/form-data; boundary={boundary}',
            'Content-Length': str(len(head) + path.stat().st_size + len(tail)),
        }
        path_url = f'/api/v1/repos/{self.repo}/releases/{release_id}/assets?name={quote(asset_name)}'
        last_error = 'upload failed'
        for attempt in range(3):
            try:
                status, body, _ = self.raw('POST', self.base + path_url, chunks(), headers, True, 600)
                if status == 201:
                    value = json.loads(body)
                    require(isinstance(value.get('id'), int), 'upload response missing asset id')
                    return value
                last_error = f'HTTP {status}'
                if status not in {408, 429} and status < 500:
                    break
            except (TransportError, ValueError) as exc:
                last_error = str(exc)
            if attempt < 2:
                time.sleep(2 ** attempt)
        raise Fail(f'upload failed for {asset_name}: {last_error}')

    def delete(self, release_id, asset_id):
        path = f'/api/v1/repos/{self.repo}/releases/{release_id}/assets/{asset_id}'
        status, _, _ = self.raw('DELETE', self.base + path, auth=True, timeout=60)
        require(status == 204, f'delete asset {asset_id} returned HTTP {status}')

    def rename(self, release_id, asset_id, name):
        path = f'/api/v1/repos/{self.repo}/releases/{release_id}/assets/{asset_id}'
        body = json.dumps({'name': name}).encode()
        status, response, _ = self.raw('PATCH', self.base + path, body,
                                       {'Content-Type': 'application/json'}, True, 60)
        require(status in {200, 201}, f'rename asset {asset_id} returned HTTP {status}')
        return json.loads(response)


def asset_map(assets):
    return {item['name']: {'id': item['id'], 'size': item.get('size', 0)} for item in assets}


METADATA_ASSETS = {
    'SHA256SUMS', 'SHA256SUMS.sig', 'SHA256SUMS.minisig',
    'release-cbom.oot', 'release-cbom.oot.cosig',
}


def payload_asset(name):
    if name in METADATA_ASSETS:
        return False
    return not name.endswith(('.sig', '.minisig', '.cosig'))


def validate_signature_assets(names, rows):
    for name in sorted(names):
        if name in METADATA_ASSETS:
            continue
        if name.endswith('.cosig'):
            raise Fail(f'unexpected CBOM signature asset: {name}')
        if name.endswith(('.sig', '.minisig')):
            payload = name.rsplit('.', 1)[0]
            require(payload in rows, f'orphan payload signature asset: {name}')


def verify_hub_payloads(fj, names, rows, directory):
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir(parents=True)
    payload = directory / 'payload'
    signature = directory / 'signature'
    for name, expected in sorted(rows.items()):
        require(name in names, f'hub payload disappeared during verification: {name}')
        fj.download(name, payload)
        require(sha_file(payload) == expected, f'hub payload hash mismatch: {name}')
        for suffix in ('.sig', '.minisig'):
            signature_name = name + suffix
            if signature_name in names:
                fj.download(signature_name, signature)
                verify_minisign(payload, signature)
                signature.unlink()
        payload.unlink()


def standalone_files(directory):
    require(directory.is_dir(), f'directory is missing: {directory}')
    names = []
    for path in sorted(directory.iterdir(), key=lambda item: item.name):
        try:
            info = path.lstat()
        except OSError as exc:
            raise Fail(f'cannot inspect staged entry: {path.name}') from exc
        require(stat.S_ISREG(info.st_mode) and not stat.S_ISLNK(info.st_mode) and info.st_nlink == 1,
                f'non-standalone staged entry: {path.name}')
        names.append(path.name)
    return names


def load_manifest():
    manifest_path = artifacts / 'artifact-manifest.json'
    require(manifest_path.is_file() and not manifest_path.is_symlink()
            and manifest_path.stat().st_nlink == 1, 'artifact manifest is not a standalone file')
    manifest = json.loads(manifest_path.read_text())
    require(manifest.get('schema') == 'ooda-artifacts-v1', 'unknown artifact manifest schema')
    require(manifest.get('package') == package, 'artifact package mismatch')
    require(manifest.get('source_ref') == source_ref, 'artifact source mismatch')
    require(str(manifest.get('run_id')) == run_id, 'artifact run mismatch')
    pkg_text = (source / 'ooda.pkg').read_text()
    require(pkg_field(pkg_text, 'name') == package, 'source package mismatch')
    require(pkg_field(pkg_text, 'version') == manifest.get('version'), 'source/artifact version mismatch')
    targets = [part.strip() for part in pkg_field(pkg_text, 'targets').split(',') if part.strip()]
    require(targets == manifest.get('targets'), 'source/artifact target mismatch')
    suffixes = {
        'openooda': 'openooda-x86_64',
        'linux': 'linux-x86_64',
        'windows': 'windows-x86_64.exe',
    }
    require(len(targets) == len(set(targets)) and all(target in suffixes for target in targets),
            'source targets are duplicated or unsupported')
    expected = {f'{package}-{suffixes[target]}' for target in targets}
    if package == 'ooda-screensaver' and 'windows' in targets:
        expected.add(f'{package}-windows-x86_64.scr')
    rows = manifest.get('files')
    require(isinstance(rows, list) and rows and all(isinstance(row, dict) for row in rows),
            'artifact manifest has no valid files')
    names = [row.get('name') for row in rows]
    require(all(isinstance(name, str) for name in names), 'artifact manifest contains a non-string name')
    require(len(names) == len(set(names)) and set(names) == expected and len(rows) == len(expected),
            'artifact manifest does not contain the exact target-derived file set')
    for row in rows:
        require(set(row) == {'name', 'sha256', 'size'}, 'artifact manifest row has unknown fields')
        name = row['name']
        require(isinstance(name, str) and re.fullmatch(r'[a-z0-9][a-z0-9._-]*', name) is not None,
                'unsafe artifact name')
        require(type(row['size']) is int and row['size'] >= 0, f'invalid artifact size: {name}')
        require(isinstance(row['sha256'], str) and re.fullmatch(r'[0-9a-f]{64}', row['sha256']) is not None,
                f'invalid artifact digest: {name}')
        path = artifacts / name
        try:
            info = path.lstat()
        except OSError as exc:
            raise Fail(f'missing artifact {name}') from exc
        require(stat.S_ISREG(info.st_mode) and not stat.S_ISLNK(info.st_mode) and info.st_nlink == 1,
                f'missing or non-standalone artifact {name}')
        require(info.st_size == row['size'] and sha_file(path) == row['sha256'],
                f'artifact hash mismatch: {name}')
    return manifest


def prepare(fj):
    if state.exists():
        shutil.rmtree(state)
    state.mkdir(parents=True)
    if stage.exists():
        shutil.rmtree(stage)
    require(key_path.is_file(), 'Minisign key file is missing')
    canary = state / 'key-canary'
    canary_sig = state / 'key-canary.sig'
    canary.write_bytes(b'openOODA noninteractive signing-key check\n')
    try:
        try:
            run(['minisign', '-S', '-s', str(key_path), '-m', str(canary),
                 '-x', str(canary_sig)], timeout=15)
        except Fail as exc:
            raise Fail('Minisign key is not usable noninteractively; provision an unencrypted CI key') from exc
        verify_minisign(canary, canary_sig)
    finally:
        canary.unlink(missing_ok=True)
        canary_sig.unlink(missing_ok=True)
    manifest = load_manifest()
    version = manifest['version']
    semver(version)
    release = fj.release()
    release_id = release['id']
    assets = fj.assets(release_id)
    current_map = asset_map(assets)
    current_sums = fj.download('SHA256SUMS')
    current_rows = parse_sums(current_sums)
    names = set(current_map)
    for signature in ('SHA256SUMS.minisig', 'SHA256SUMS.sig'):
        require(signature in names, f'missing {signature}')
        destination = state / signature
        fj.download(signature, destination)
        message = state / 'SHA256SUMS'
        message.write_bytes(current_sums)
        verify_minisign(message, destination)

    problems = []
    missing = sorted(set(current_rows) - names)
    if missing:
        problems.append('hub sums reference missing payloads: ' + ', '.join(missing))
    uncovered = sorted(name for name in names if payload_asset(name) and name not in current_rows)
    if uncovered:
        problems.append('hub payloads missing from master sums: ' + ', '.join(uncovered))
    if 'release-cbom.oot' not in names or 'release-cbom.oot.cosig' not in names:
        problems.append('hub CBOM pair is missing')
    if (catalog / 'SHA256SUMS').read_bytes() != current_sums:
        problems.append('catalog SHA256SUMS differs from the signed hub master; refusing to drop or overwrite rows')
    require(not problems, 'hub preflight failed: ' + '; '.join(problems))
    for name in ('index', 'index.sig', 'SHA256SUMS', 'SHA256SUMS.sig', 'registry.pub'):
        require((catalog / name).read_bytes() == fj.contents('openOODA/catalog', name),
                f'catalog checkout is stale for {name}')
    verify_minisign(catalog / 'index', catalog / 'index.sig')
    verify_minisign(catalog / 'SHA256SUMS', catalog / 'SHA256SUMS.sig')
    validate_signature_assets(names, current_rows)
    verify_hub_payloads(fj, names, current_rows, state / 'preflight-payloads')

    fj.download('release-cbom.oot', state / 'current-cbom.oot')
    fj.download('release-cbom.oot.cosig', state / 'current-cbom.oot.cosig')
    verify_cbom_direct(state / 'current-cbom.oot')

    index_path = catalog / 'index'
    index_lines = index_path.read_text().splitlines()
    catalog_versions = {}
    for line in index_lines:
        if not line:
            continue
        fields = line.split('|')
        require(len(fields) in {5, 6}, 'malformed package index row')
        row_name, row_version = fields[0], fields[1]
        require(re.fullmatch(r'[a-z0-9][a-z0-9-]*', row_name) is not None and row_name not in catalog_versions,
                'duplicate or invalid catalog package row')
        semver(row_version)
        catalog_versions[row_name] = row_version

    ledger_path = install / 'versions.toml'
    ledger = ledger_path.read_text()
    ledger_versions = {}
    in_packages = False
    seen_packages = False
    for raw in ledger.splitlines():
        line = raw.strip()
        if not line or line.startswith('#'):
            continue
        if line == '[packages]':
            require(not seen_packages, 'duplicate [packages] table in install ledger')
            seen_packages = True
            in_packages = True
            continue
        require(not line.startswith('['), 'unsupported table in install ledger')
        require(in_packages, 'install ledger row appears outside [packages]')
        match = re.fullmatch(r'([a-z0-9][a-z0-9-]*) = "v([^"]+)"', line)
        require(match is not None, f'malformed install ledger row: {line!r}')
        row_name, row_version = match.groups()
        require(row_name not in ledger_versions, f'duplicate install ledger package: {row_name}')
        semver(row_version)
        ledger_versions[row_name] = row_version
    require(seen_packages, 'install ledger has no [packages] table')
    metadata_problems = []
    catalog_only = sorted(set(catalog_versions) - set(ledger_versions))
    ledger_only = sorted(set(ledger_versions) - set(catalog_versions))
    mismatched = [f'{name}: catalog={catalog_versions[name]} ledger={ledger_versions[name]}'
                  for name in sorted(set(catalog_versions) & set(ledger_versions))
                  if catalog_versions[name] != ledger_versions[name]]
    if catalog_only:
        metadata_problems.append('catalog packages missing from install ledger: ' + ', '.join(catalog_only))
    if ledger_only:
        metadata_problems.append('install ledger packages missing from catalog: ' + ', '.join(ledger_only))
    if mismatched:
        metadata_problems.append('catalog/install version mismatches: ' + ', '.join(mismatched[:10]))
    require(not metadata_problems, 'catalog/install metadata inconsistent: ' + '; '.join(metadata_problems))

    matching = [i for i, line in enumerate(index_lines) if line.startswith(package + '|')]
    require(len(matching) == 1, 'package must have exactly one catalog index row')
    index_at = matching[0]
    fields = index_lines[index_at].split('|')
    require(len(fields) in {5, 6}, 'malformed package index row')
    current_version = fields[1]
    semver(current_version)
    require(semver(version) >= semver(current_version),
            f'version regression refused: source {version} < catalog {current_version}')
    catalog_targets = fields[5] if len(fields) == 6 else ''
    require(catalog_targets == ','.join(manifest['targets']),
            'source targets differ from curated catalog targets; manual catalog review required')
    layer_dirs = [path for path in (catalog / 'layers').glob(f'*/{package}') if path.is_dir()]
    require(len(layer_dirs) == 1, 'package layer directory is not unique')
    layer = layer_dirs[0].parent.name

    ledger_path = install / 'versions.toml'
    ledger = ledger_path.read_text()
    ledger_pattern = re.compile(rf'(?m)^{re.escape(package)} = "v([^"]+)"$')
    ledger_matches = list(ledger_pattern.finditer(ledger))
    require(len(ledger_matches) == 1, 'package must have exactly one install version ledger row')
    require(ledger_matches[0].group(1) == current_version,
            'install ledger and catalog versions differ before publish')

    for row in manifest['files']:
        require(row['name'] in current_rows,
                f'new asset {row["name"]} requires manual catalog onboarding')
    merged = dict(current_rows)
    for row in manifest['files']:
        merged[row['name']] = row['sha256']
    merged_bytes = sums_bytes(merged)

    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir(parents=True)
    for row in manifest['files']:
        shutil.copyfile(artifacts / row['name'], stage / row['name'])
        shutil.copymode(artifacts / row['name'], stage / row['name'])
        sign_file(stage / row['name'], stage / (row['name'] + '.sig'))
    (stage / 'SHA256SUMS').write_bytes(merged_bytes)
    sign_file(stage / 'SHA256SUMS', stage / 'SHA256SUMS.sig')
    shutil.copyfile(stage / 'SHA256SUMS.sig', stage / 'SHA256SUMS.minisig')
    verify_minisign(stage / 'SHA256SUMS', stage / 'SHA256SUMS.minisig')

    if semver(version) > semver(current_version):
        fields[1] = version
        index_lines[index_at] = '|'.join(fields)
        index_path.write_text('\n'.join(index_lines) + '\n')
        ledger = ledger[:ledger_matches[0].start(1)] + version + ledger[ledger_matches[0].end(1):]
        ledger_path.write_text(ledger)
    (catalog / 'SHA256SUMS').write_bytes(merged_bytes)

    run(make_command(catalog, ['sync', f'MINISIGN_KEY={os.environ["MINISIGN_KEY"]}'],
                     extra_read=key_dirs))
    run(make_command(catalog, ['verify', 'build', 'test', 'det']))
    allowed_catalog = {
        'SHA256SUMS', 'SHA256SUMS.sig', 'index', 'index.sig',
        f'layers/{layer}/{package}/manifest', f'layers/{layer}/{package}/{package}.oo',
    }
    tracked, untracked = changed_paths(catalog)
    require(not untracked, 'unapproved untracked catalog files: ' + ', '.join(sorted(untracked)))
    require(tracked <= allowed_catalog, 'unapproved catalog diff: ' + ', '.join(sorted(tracked - allowed_catalog)))
    require((catalog / 'SHA256SUMS').read_bytes() == merged_bytes, 'catalog sync changed master sums')
    shutil.copyfile(catalog / 'SHA256SUMS.sig', stage / 'SHA256SUMS.sig')
    shutil.copyfile(catalog / 'SHA256SUMS.sig', stage / 'SHA256SUMS.minisig')
    verify_minisign(stage / 'SHA256SUMS', stage / 'SHA256SUMS.sig')
    verify_minisign(stage / 'SHA256SUMS', stage / 'SHA256SUMS.minisig')

    run(make_command(catalog, [
         'cbom',
         f'CBOM_OUT={stage / "release-cbom.oot"}',
         f'CBOM_SK={os.environ["OO_CBOM_SK"]}', f'CBOM_SK2={os.environ["OO_CBOM_SK2"]}',
    ], extra_read=[stage, *key_dirs], extra_write=[stage]))
    verify_cbom_direct(stage / 'release-cbom.oot')
    run(make_command(install, ['check', 'build', 'install-bin', 'install-win64', 'test']))
    run(make_command(install, ['build-openooda', 'det']))
    tracked, untracked = changed_paths(install)
    require(not untracked, 'unapproved untracked install files: ' + ', '.join(sorted(untracked)))
    require(tracked <= {'versions.toml'}, 'unapproved install diff: ' + ', '.join(sorted(tracked)))

    stage_files = standalone_files(stage)
    expected = {row['name'] for row in manifest['files']}
    expected |= {row['name'] + '.sig' for row in manifest['files']}
    expected |= {'SHA256SUMS', 'SHA256SUMS.sig', 'SHA256SUMS.minisig', 'release-cbom.oot', 'release-cbom.oot.cosig'}
    require(set(stage_files) == expected, 'stage allowlist mismatch')
    base = {
        'release_id': release_id,
        'tag': tag,
        'sums_sha256': sha_bytes(current_sums),
        'assets': current_map,
        'package': package,
        'version': version,
        'previous_version': current_version,
        'source_ref': source_ref,
        'run_id': run_id,
    }
    (state / 'base-state.json').write_text(json.dumps(base, indent=2, sort_keys=True) + '\n')
    complete = {
        'base': base,
        'stage_files': stage_files,
        'stage_sha256': {name: sha_file(stage / name) for name in stage_files},
    }
    (state / 'prepare-complete.json').write_text(json.dumps(complete, indent=2, sort_keys=True) + '\n')
    print(f'Prepare verified: {package} {version}; {len(stage_files)} signed stage files; no release writes performed')


def upload(fj):
    complete = json.loads((state / 'prepare-complete.json').read_text())
    base = complete['base']
    manifest = load_manifest()
    require(base['package'] == package and base['version'] == manifest['version'], 'prepare/artifact identity mismatch')
    require(base['source_ref'] == source_ref and str(base['run_id']) == run_id, 'prepare/run identity mismatch')
    require(fj.token, 'FORGEJO_TOKEN is required for upload')
    release = fj.release()
    require(release['id'] == base['release_id'], 'hub release id changed since prepare')
    current_assets = fj.assets(release['id'], auth=True)
    require(asset_map(current_assets) == base['assets'], 'hub asset state changed since prepare')
    require(sha_bytes(fj.download('SHA256SUMS')) == base['sums_sha256'], 'hub master sums changed since prepare')

    payload_names = [row['name'] for row in manifest['files']]
    regular = payload_names + [name + '.sig' for name in payload_names]
    ordered = regular + ['release-cbom.oot', 'release-cbom.oot.cosig',
                         'SHA256SUMS.sig', 'SHA256SUMS.minisig', 'SHA256SUMS']
    require(set(complete['stage_files']) == set(ordered), 'upload stage set mismatch')
    current_stage_files = standalone_files(stage)
    require(len(current_stage_files) == len(ordered) and set(current_stage_files) == set(ordered),
            'upload stage entries changed since prepare')
    for name in ordered:
        path = stage / name
        require(path.is_file() and sha_file(path) == complete['stage_sha256'][name], f'stage hash mismatch: {name}')
        require(name in base['assets'], f'current asset missing for replacement: {name}')

    rollback = state / 'rollback'
    if rollback.exists():
        shutil.rmtree(rollback)
    rollback.mkdir(parents=True)
    for name in ordered:
        fj.download(name, rollback / name)
        require((rollback / name).stat().st_size == base['assets'][name]['size'],
                f'rollback size mismatch: {name}')
    require((rollback / 'SHA256SUMS').read_bytes() == fj.download('SHA256SUMS'), 'rollback master readback mismatch')
    for name in payload_names:
        require(sha_file(rollback / name) == parse_sums((rollback / 'SHA256SUMS').read_bytes())[name],
                f'rollback payload hash mismatch: {name}')
    verify_minisign(rollback / 'SHA256SUMS', rollback / 'SHA256SUMS.minisig')
    verify_minisign(rollback / 'SHA256SUMS', rollback / 'SHA256SUMS.sig')
    for name in payload_names:
        verify_minisign(rollback / name, rollback / (name + '.sig'))

    prefix = f'ooda-tmp-{run_id}-'
    temporary = {}
    write_started = False
    try:
        for index, name in enumerate(ordered):
            write_started = True
            temp_name = f'{prefix}{index}-{secrets.token_hex(4)}'
            value = fj.upload(stage / name, temp_name, release['id'])
            temporary[name] = {'temp_name': temp_name, 'id': value['id']}
        latest = asset_map(fj.assets(release['id'], auth=True))
        for name in ordered:
            old = latest.get(name)
            if old:
                fj.delete(release['id'], old['id'])
            value = fj.rename(release['id'], temporary[name]['id'], name)
            require(value.get('name') == name, f'rename verification failed for {name}')
            latest = asset_map(fj.assets(release['id'], auth=True))

        readback = state / 'readback'
        if readback.exists():
            shutil.rmtree(readback)
        readback.mkdir(parents=True)
        for name in ordered:
            fj.download(name, readback / name)
            require(sha_file(readback / name) == complete['stage_sha256'][name], f'remote readback hash mismatch: {name}')
        verify_minisign(readback / 'SHA256SUMS', readback / 'SHA256SUMS.minisig')
        verify_minisign(readback / 'SHA256SUMS', readback / 'SHA256SUMS.sig')
        for name in payload_names:
            verify_minisign(readback / name, readback / (name + '.sig'))
        verify_cbom_direct(readback / 'release-cbom.oot')
        final_assets = fj.assets(release['id'], auth=True)
        final_map = asset_map(final_assets)
        require(not any(name.startswith(prefix) for name in final_map), 'temporary assets remain after publish')
        final_rows = parse_sums(fj.download('SHA256SUMS'))
        require(not (set(final_rows) - set(final_map)), 'final master sums reference missing assets')
        require(not [name for name in final_map if payload_asset(name) and name not in final_rows],
                'final payloads are not covered by master sums')
        validate_signature_assets(set(final_map), final_rows)
        unrelated_rows = {name: digest for name, digest in final_rows.items() if name not in ordered}
        verify_hub_payloads(fj, set(final_map), unrelated_rows, state / 'final-unrelated')
        for name, old in base['assets'].items():
            if name not in ordered:
                require(final_map.get(name) == old, f'unrelated asset changed: {name}')
        result = {
            'release_id': release['id'],
            'tag': tag,
            'sums_sha256': sha_bytes(fj.download('SHA256SUMS')),
            'assets': final_map,
            'package': package,
            'version': manifest['version'],
        }
        (state / 'upload-complete.json').write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
        print(f'Upload and remote readback verified: {package} {manifest["version"]}; {len(ordered)} replaced assets')
    except Exception as original:
        if not write_started:
            raise
        errors = []
        try:
            latest_assets = fj.assets(release['id'], auth=True)
            for item in latest_assets:
                if item['name'].startswith(prefix) or item['name'] in ordered:
                    try:
                        fj.delete(release['id'], item['id'])
                    except Exception as exc:
                        errors.append(str(exc))
            for name in ordered:
                try:
                    fj.upload(rollback / name, name, release['id'])
                except Exception as exc:
                    errors.append(str(exc))
            for name in ordered:
                restored = fj.download(name)
                if sha_bytes(restored) != sha_file(rollback / name):
                    errors.append(f'rollback readback mismatch: {name}')
        except Exception as exc:
            errors.append(str(exc))
        if errors:
            raise Fail(f'publish failed: {original}; ROLLBACK FAILED: {"; ".join(errors)}') from original
        raise Fail(f'publish failed: {original}; rollback completed') from original


try:
    base_url = os.environ['FORGEJO_BASE_URL']
    token = os.environ.get('FORGEJO_TOKEN', '')
    fj = Forgejo(base_url, repo, tag, token)
    if mode == 'prepare':
        prepare(fj)
    elif mode == 'upload':
        upload(fj)
    else:
        raise Fail(f'unknown mode: {mode}')
except (Fail, TransportError) as exc:
    print(f'ERROR: {exc}', file=sys.stderr)
    sys.exit(1)
PY
