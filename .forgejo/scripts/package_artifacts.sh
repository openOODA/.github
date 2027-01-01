#!/usr/bin/env bash
# Build or verify exact openOODA package artifacts without executing source during verification.
set -euo pipefail

MODE="${1:?usage: package_artifacts.sh build|verify}"
export OO_WORK_ROOT="${OO_WORK_ROOT:-$PWD}"
export PACKAGE_NAME="${PACKAGE_NAME:?PACKAGE_NAME is required}"
export SOURCE_REF="${SOURCE_REF:?SOURCE_REF is required}"
export RUN_ID="${RUN_ID:?RUN_ID is required}"
export ARTIFACT_FILES="${ARTIFACT_FILES:?ARTIFACT_FILES is required}"
SOURCE_DIR="$OO_WORK_ROOT/source"
MAKE_TARGETS="${MAKE_TARGETS:-clean all build-all}"

if [[ ! "$MAKE_TARGETS" =~ ^[A-Za-z0-9_.+-]+([[:space:]]+[A-Za-z0-9_.+-]+)*$ ]]; then
    echo 'Refusing unsafe MAKE_TARGETS value' >&2
    exit 2
fi

python_main() {
    python3 - "$@" <<'PY'
import hashlib
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
from pathlib import Path

mode = sys.argv[1]
root = Path(os.environ['OO_WORK_ROOT'])
source = root / 'source'
artifacts = root / 'artifacts'
package = os.environ['PACKAGE_NAME']
source_ref = os.environ['SOURCE_REF']
run_id = os.environ['RUN_ID']

if not re.fullmatch(r'[a-z0-9][a-z0-9-]*', package):
    raise SystemExit('invalid package name')
if not re.fullmatch(r'[0-9a-f]{40,64}', source_ref):
    raise SystemExit('invalid source commit')
if not re.fullmatch(r'[A-Za-z0-9_.-]+', run_id):
    raise SystemExit('invalid run id')


def field(text, key):
    match = re.search(rf'(?m)^{re.escape(key)}=(.*)$', text)
    return match.group(1).strip() if match else ''


def semver(value):
    match = re.fullmatch(r'(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', value)
    if not match:
        raise SystemExit(f'invalid semantic version: {value!r}')
    return tuple(int(part) for part in match.groups())


def target_asset(name, target):
    if target == 'openooda':
        return f'{name}-openooda-x86_64'
    if target == 'linux':
        return f'{name}-linux-x86_64'
    if target == 'windows':
        return f'{name}-windows-x86_64.exe'
    raise SystemExit(f'unsupported target: {target}')


def load_spec():
    pkg_path = source / 'ooda.pkg'
    if not pkg_path.is_file() or pkg_path.is_symlink():
        raise SystemExit('source/ooda.pkg is missing or not a regular file')
    text = pkg_path.read_text(encoding='utf-8')
    if field(text, 'name') != package:
        raise SystemExit('ooda.pkg name does not match PACKAGE_NAME')
    version = field(text, 'version')
    semver(version)
    targets = [part.strip() for part in field(text, 'targets').split(',') if part.strip()]
    if not targets or len(targets) != len(set(targets)):
        raise SystemExit('ooda.pkg targets are empty or duplicated')
    if any(target not in {'openooda', 'linux', 'windows'} for target in targets):
        raise SystemExit('ooda.pkg contains an unsupported target')
    expected = {target_asset(package, target) for target in targets}
    if package == 'ooda-screensaver' and 'windows' in targets:
        expected.add(f'{package}-windows-x86_64.scr')
    declared = [part.strip() for part in os.environ['ARTIFACT_FILES'].split(',') if part.strip()]
    if len(declared) != len(set(declared)):
        raise SystemExit('duplicate declared artifact')
    for name in declared:
        if not re.fullmatch(r'[a-z0-9][a-z0-9._-]*', name) or not name.startswith(package + '-'):
            raise SystemExit(f'unsafe or unrelated artifact name: {name!r}')
        if name.endswith(('.sig', '.minisig', '.cosig')) or name == 'artifact-manifest.json':
            raise SystemExit(f'signature/manifest payload declared as an artifact: {name}')
    if set(declared) != expected:
        raise SystemExit(f'artifact set mismatch: declared={sorted(declared)} expected={sorted(expected)}')
    return {'package': package, 'version': version, 'targets': targets, 'files': sorted(expected)}


def run_tool(args):
    proc = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=60)
    if proc.returncode:
        raise SystemExit(f'artifact inspection failed: {args[0]}')
    return proc.stdout


def inspect_binary(path, name, targets):
    data = path.read_bytes()
    if not data:
        raise SystemExit(f'empty artifact: {name}')
    if name.endswith(('-openooda-x86_64', '-linux-x86_64')):
        if not data.startswith(b'\x7fELF'):
            raise SystemExit(f'not ELF: {name}')
        description = run_tool(['file', '-b', str(path)])
        if 'ELF 64-bit' not in description or 'x86-64' not in description:
            raise SystemExit(f'wrong ELF architecture: {name}: {description}')
        header = run_tool(['readelf', '-h', str(path)])
        if 'ELF64' not in header or 'X86-64' not in header:
            raise SystemExit(f'wrong ELF header: {name}')
        dynamic = run_tool(['readelf', '-d', '-lW', str(path)])
        needed = re.findall(r'\(NEEDED\).*?\[(.*?)\]', dynamic)
        if name.endswith('-openooda-x86_64'):
            if re.search(r'Type:\s+EXEC\b', header) is None:
                raise SystemExit(f'openOODA artifact is not an executable ELF: {name}')
            sections = run_tool(['readelf', '-S', str(path)])
            for section in ('.ooda.abi', '.ooda.caps', '.ooda.syscalls'):
                if section not in sections:
                    raise SystemExit(f'openOODA artifact lacks {section}: {name}')
            if needed or 'INTERP' in dynamic:
                raise SystemExit(f'openOODA artifact is not static: {name}')
        elif any(lib not in {'libc.so.6', 'libdl.so.2'} for lib in needed):
            raise SystemExit(f'unapproved Linux dependency in {name}: {needed}')
        return
    if name.endswith(('-windows-x86_64.exe', '-windows-x86_64.scr')):
        if not data.startswith(b'MZ') or len(data) < 0x40:
            raise SystemExit(f'not a PE file: {name}')
        pe = struct.unpack_from('<I', data, 0x3C)[0]
        if pe + 24 + 70 > len(data) or data[pe:pe + 4] != b'PE\0\0':
            raise SystemExit(f'invalid PE header: {name}')
        description = run_tool(['file', '-b', str(path)])
        if 'PE32+' not in description or 'x86-64' not in description:
            raise SystemExit(f'wrong PE architecture: {name}: {description}')
        headers = run_tool(['objdump', '-p', str(path)])
        if not re.search(r'Magic\s+020b', headers):
            raise SystemExit(f'not PE32+: {name}')
        match = re.search(r'Subsystem\s+([0-9a-fA-F]{8})', headers)
        if not match:
            raise SystemExit(f'missing PE subsystem: {name}')
        subsystem = int(match.group(1), 16)
        if name.endswith('.scr') and subsystem != 2:
            raise SystemExit(f'.scr subsystem is not Windows GUI: {name}')
        if name.endswith('.exe') and subsystem not in {2, 3}:
            raise SystemExit(f'unexpected .exe subsystem: {name}')
        return
    raise SystemExit(f'unrecognized artifact suffix: {name}')


def digest(path):
    hash_obj = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            hash_obj.update(chunk)
    return hash_obj.hexdigest()


def regular(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or stat.S_ISLNK(info.st_mode) or info.st_nlink != 1:
        raise SystemExit(f'non-standalone artifact refused: {path}')
    return info


spec = load_spec()
if mode == 'preflight':
    print(f"Preflight OK: {package} {spec['version']} targets={','.join(spec['targets'])}")
    raise SystemExit(0)

if mode == 'build':
    if artifacts.exists():
        shutil.rmtree(artifacts)
    artifacts.mkdir(parents=True)
    rows = []
    for name in spec['files']:
        src = source / 'dist' / name
        if not src.is_file():
            raise SystemExit(f'missing build output: {src}')
        regular(src)
        inspect_binary(src, name, spec['targets'])
        destination = artifacts / name
        shutil.copyfile(src, destination)
        shutil.copymode(src, destination)
        info = regular(destination)
        rows.append({'name': name, 'sha256': digest(destination), 'size': info.st_size})
    manifest = {
        'schema': 'ooda-artifacts-v1',
        'package': package,
        'version': spec['version'],
        'source_ref': source_ref,
        'run_id': run_id,
        'targets': spec['targets'],
        'files': rows,
    }
    (artifacts / 'artifact-manifest.json').write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + '\n', encoding='utf-8')
    print(f"Built exact artifact set: {len(rows)} payloads for {package} {spec['version']}")
    raise SystemExit(0)

if mode != 'verify':
    raise SystemExit(f'unknown mode: {mode}')

manifest_path = artifacts / 'artifact-manifest.json'
if not manifest_path.is_file() or manifest_path.is_symlink():
    raise SystemExit('artifact manifest is missing')
regular(manifest_path)
manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
if manifest.get('schema') != 'ooda-artifacts-v1':
    raise SystemExit('unknown artifact manifest schema')
if manifest.get('package') != package or manifest.get('version') != spec['version']:
    raise SystemExit('artifact manifest package/version mismatch')
if manifest.get('source_ref') != source_ref or str(manifest.get('run_id')) != run_id:
    raise SystemExit('artifact manifest run/source mismatch')
if manifest.get('targets') != spec['targets']:
    raise SystemExit('artifact manifest target mismatch')
rows = manifest.get('files')
if not isinstance(rows, list) or [row.get('name') for row in rows] != spec['files']:
    raise SystemExit('artifact manifest file list mismatch')
expected_entries = set(spec['files']) | {'artifact-manifest.json'}
actual_entries = {path.name for path in artifacts.iterdir()}
if actual_entries != expected_entries:
    raise SystemExit(f'artifact directory has unapproved entries: {sorted(actual_entries ^ expected_entries)}')
for row in rows:
    name = row['name']
    path = artifacts / name
    info = regular(path)
    if row.get('size') != info.st_size or row.get('sha256') != digest(path):
        raise SystemExit(f'artifact hash/size mismatch: {name}')
    inspect_binary(path, name, spec['targets'])

if package == 'ooda-screensaver' and 'windows' in spec['targets']:
    exe = (artifacts / f'{package}-windows-x86_64.exe').read_bytes()
    scr = (artifacts / f'{package}-windows-x86_64.scr').read_bytes()
    if len(exe) != len(scr):
        raise SystemExit('.exe and .scr sizes differ')
    pe = struct.unpack_from('<I', exe, 0x3C)[0]
    offset = pe + 24 + 68
    exe_cmp = bytearray(exe)
    scr_cmp = bytearray(scr)
    exe_cmp[offset:offset + 2] = b'\0\0'
    scr_cmp[offset:offset + 2] = b'\0\0'
    if exe_cmp != scr_cmp:
        raise SystemExit('.exe and .scr differ beyond the subsystem field')
print(f"Verified exact artifact set: {len(rows)} payloads for {package} {spec['version']}")
PY
}

case "$MODE" in
    build)
        python_main preflight
        # Scope both source make and the verifier; a source Makefile may tighten these further.
        export OODACODEX="$HOME/.openooda/AGENTS.md"
        export OODA_LOCAL_ONLY=1
        export OODA_COMPILER="$HOME/.openooda/bin/ooda-compiler"
        export OODA_RUNTIME_ROOT="$HOME/.openooda/bin"
        export OODA_STANDARD_ROOT="$HOME/.openooda/ooda-standard"
        export OODA_FS_READDIR="$HOME/.openooda:$SOURCE_DIR:/etc:/usr:/lib:/lib64"
        export OODA_FS_WRITEDIR="$SOURCE_DIR:/tmp"
        export OO_LIST_AMBIENT_QUOTA="${OO_LIST_AMBIENT_QUOTA:-8589934592}"
        make -C "$SOURCE_DIR" $MAKE_TARGETS
        "$HOME/.openooda/bin/ooda-verify" cycle "$SOURCE_DIR" < /dev/null
        python_main build
        ;;
    verify)
        python_main verify
        ;;
    *)
        echo "usage: $0 build|verify" >&2
        exit 2
        ;;
esac
