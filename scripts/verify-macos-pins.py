"""Online static verification of the macOS pins in tools/tool-lock.json (no Mac needed).

Downloads the pinned archives, checks SHA-256, and inspects the Mach-O headers to prove that the
arm64 (Apple M-series) build contains arm64 executables/libraries, and that every pinned wheel
exists on PyPI with the pinned hash and a platform tag compatible with the target.
Usage: python scripts/verify-macos-pins.py [arm64|x64 ...]
"""
import hashlib, json, re, struct, sys, tarfile, tempfile, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOCK = json.loads((ROOT / 'tools' / 'tool-lock.json').read_text(encoding='utf-8'))
CPU = {'arm64': 0x0100000C, 'x64': 0x01000007}
MH64, MH64_CIGAM, FAT, FAT_CIGAM = 0xFEEDFACF, 0xCFFAEDFE, 0xCAFEBABE, 0xBEBAFECA
WHEEL_TAG = {'arm64': re.compile(r'(macosx_\d+_\d+_(arm64|universal2)|py3-none-any|py2\.py3-none-any|none-any)\.whl$'),
             'x64': re.compile(r'(macosx_\d+_\d+_(x86_64|universal2)|none-any)\.whl$')}


def fetch(url, dest):
    urllib.request.urlretrieve(url, dest)
    return hashlib.sha256(Path(dest).read_bytes()).hexdigest()


def macho_cpus(data):
    head = data[:8]
    if len(head) < 8: return set()
    magic = struct.unpack('<I', head[:4])[0]
    if magic in (MH64, MH64_CIGAM): return {struct.unpack('<i' if magic == MH64 else '>i', head[4:8])[0] & 0xFFFFFFFF}
    big = struct.unpack('>I', head[:4])[0]
    if big in (FAT, FAT_CIGAM) and big == FAT:
        n = struct.unpack('>I', data[4:8])[0]
        return {struct.unpack('>I', data[8 + 20 * i:12 + 20 * i])[0] for i in range(min(n, 8))}
    return set()


def check_archive(archive, want_cpu, names, label):
    found = {}
    with tarfile.open(archive) as tar:
        for member in tar:
            base = member.name.rsplit('/', 1)[-1]
            if not member.isfile() or not (base in names or base.endswith('.dylib')): continue
            cpus = macho_cpus(tar.extractfile(member).read(16))
            if cpus: found[base] = cpus
    bad = {k: v for k, v in found.items() if want_cpu not in v}
    assert found and not bad, f'{label}: wrong or missing Mach-O architecture: {bad or "none found"}'
    print(f'  OK {label}: {len(found)} Mach-O files, all contain cputype 0x{want_cpu:08x}')


def check_wheels(arch):
    req = (ROOT / LOCK['macos']['requirements'][arch]).read_text(encoding='utf-8').splitlines()
    for line in filter(lambda l: l and not l.startswith('#'), req):
        name, ver, sha = re.match(r'^([\w.-]+)==([\w.]+) --hash=sha256:([0-9a-f]{64})$', line).groups()
        files = json.load(urllib.request.urlopen(f'https://pypi.org/pypi/{name}/{ver}/json', timeout=60))['urls']
        hit = [f for f in files if f['digests']['sha256'] == sha]
        assert hit, f'{arch}: {name}=={ver} hash is not on PyPI'
        assert WHEEL_TAG[arch].search(hit[0]['filename']), f'{arch}: {hit[0]["filename"]} is not an {arch}-compatible wheel'
        assert '-cp315-' in hit[0]['filename'] or 'abi3' in hit[0]['filename'] or 'none-any' in hit[0]['filename'], hit[0]['filename']
    print(f'  OK {arch}: every pinned wheel exists on PyPI with its SHA-256 and an {arch}-compatible tag')


def main(arches):
    mac = LOCK['macos']
    with tempfile.TemporaryDirectory() as tmp:
        for arch in arches:
            print(f'[{arch}]')
            py = mac['python']['archives'][arch]
            f = Path(tmp) / f'py-{arch}.tgz'
            assert fetch(py['url'], f) == py['sha256'], 'python archive SHA-256 mismatch'
            check_archive(f, CPU[arch], {'python3.15', 'python3'}, 'python-build-standalone interpreter')
            rt = mac['runtime']['archives'][arch]
            f = Path(tmp) / f'rt-{arch}.tgz'
            url = f"https://github.com/{LOCK['runtime']['repository']}/releases/download/{LOCK['runtime']['release']}/{rt['filename']}"
            assert fetch(url, f) == rt['sha256'], 'runtime archive SHA-256 mismatch'
            check_archive(f, CPU[arch], {mac['runtime']['server_executable']}, 'llama-server runtime')
            check_wheels(arch)
    print('All macOS pins verified.')


if __name__ == '__main__':
    main(sys.argv[1:] or ['arm64', 'x64'])
