#!/usr/bin/env bash
# Build the minimal rootless-Podman image used by openOODA Actions.
# Only an explicit toolchain allowlist is copied; host state and keys never enter the context.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SOURCE_HOME="${OPENOODA_HOME:-$HOME/.openooda}"
IMAGE="${OO_BUILDER_IMAGE:-localhost/ooda-builder:latest}"
BASE_IMAGE="${OO_BUILDER_BASE:-registry.fedoraproject.org/fedora:45@sha256:80453254a458db9618307b3cc5148d5ecc80cc900d5f666d2a9de3590718e18e}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ooda-builder.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

export SOURCE_HOME WORK REPO_ROOT
python3 - <<'PY'
import os
import re
import shutil
import stat
from pathlib import Path

source = Path(os.environ['SOURCE_HOME'])
work = Path(os.environ['WORK'])
repo = Path(os.environ['REPO_ROOT'])
out = work / 'openooda'
bin_out = out / 'bin'
bin_out.mkdir(parents=True)

bin_names = {
    'AGENTS.md',
    'cap_table.oot',
    'ooda',
    'ooda-archive',
    'ooda-compiler',
    'ooda-sign',
    'ooda-verify',
}
private_name = re.compile(r'(?i)(?:\.env|\.key|\.sk|\.pem|\.seed)$')
private_text = re.compile(
    br'-----BEGIN [A-Z ]*PRIVATE KEY-----|minisign encrypted secret key|'
    br'untrusted comment:[^\n]*secret key'
)


def checked_files(root):
    if not root.is_dir():
        raise SystemExit(f'missing required toolchain directory: {root}')
    for base, dirs, files in os.walk(root, followlinks=False):
        base_path = Path(base)
        for name in dirs + files:
            path = base_path / name
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                raise SystemExit(f'symlink refused in toolchain: {path}')
        for name in files:
            path = base_path / name
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise SystemExit(f'non-standalone file refused in toolchain: {path}')
            if private_name.search(name):
                raise SystemExit(f'potential credential file refused: {path}')
            yield path, info


def copy_one(path, info, destination):
    if not stat.S_ISREG(info.st_mode) or stat.S_ISLNK(info.st_mode) or info.st_nlink != 1:
        raise SystemExit(f'non-standalone source refused in toolchain: {path}')
    destination.parent.mkdir(parents=True, exist_ok=True)
    if path.suffix not in {'.a', '.png', '.wasm'}:
        data = path.read_bytes()
        if not data.startswith(b'\x7fELF') and private_text.search(data):
            raise SystemExit(f'potential private-key material refused: {path}')
    shutil.copyfile(path, destination)
    shutil.copymode(path, destination)
    copied = destination.lstat()
    if not stat.S_ISREG(copied.st_mode) or stat.S_ISLNK(copied.st_mode) or copied.st_nlink != 1:
        raise SystemExit(f'copy created a link: {destination}')


for name in sorted(bin_names):
    path = source / 'bin' / name if name != 'AGENTS.md' else source / 'AGENTS.md'
    try:
        info = path.lstat()
    except FileNotFoundError:
        raise SystemExit(f'missing required toolchain file: {path}')
    if not stat.S_ISREG(info.st_mode) or stat.S_ISLNK(info.st_mode) or info.st_nlink != 1:
        raise SystemExit(f'non-standalone toolchain file refused: {path}')
    destination = out / 'AGENTS.md' if name == 'AGENTS.md' else bin_out / name
    copy_one(path, info, destination)

for path, info in checked_files(source / 'bin'):
    name = path.name
    if path.parent != source / 'bin':
        continue
    if name.startswith('libooda-runtime') and (name.endswith('.a') or name.endswith('.a.sha256')):
        copy_one(path, info, bin_out / name)

for name in ('ooda-standard', 'cards'):
    root = source / name
    for path, info in checked_files(root):
        relative = path.relative_to(root)
        copy_one(path, info, out / name / relative)

shutil.copyfile(repo / '.forgejo' / 'image' / 'Containerfile', work / 'Containerfile')
print('Toolchain allowlist copied; no links or private-key material detected.')
PY

podman build --pull-never --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$IMAGE" -f "$WORK/Containerfile" "$WORK"
podman run --rm "$IMAGE" bash -c '
    set -e
    test -x "$HOME/.openooda/bin/ooda-compiler"
    test -x "$HOME/.openooda/bin/ooda-verify"
    test -x "$HOME/.openooda/bin/ooda-sign"
    test -f "$HOME/.openooda/AGENTS.md"
    test -d "$HOME/.openooda/ooda-standard"
    node --version
    python3 --version
    git --version
    minisign -v
    "$HOME/.openooda/bin/ooda-compiler" --version
'
printf 'Built and smoke-tested %s\n' "$IMAGE"
