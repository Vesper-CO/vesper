"""Packs what Set up on this phone needs into the APK's assets (Linux, macOS or Windows):

    python3 pack_tools.py HORIZON_SRC ABI HORIZON_PREPARE LIBCXX_SHARED OUT_DIR

-> OUT_DIR/prepare/ABI/tools.tar.xz, one archive the app unpacks once (Prepare.java), and
OUT_DIR/prepare/research-lock.json, read before unpacking so the download starts at once. The archive holds:
   horizon-prepare  the preparer built for Android (prepare_tool.py's changes)
   jre/             Java 25 for Android: AngelAuraMC's OpenJDK build (GPL-2.0 with the Classpath Exception; its
                    legal/ folder is kept), pinned below by SHA-256, plus the NDK's libc++_shared.so it needs
   root/            the Horizon files horizon-prepare reads: research-lock.json, its exporters' Java sources
                    (Horizon's own, compiled on the phone) and exporters.rs, part of the exporters' cache key
Nothing of Minecraft is in it: the phone downloads the game from Mojang. Archives are cached in OUT_DIR/../cache.
"""
import hashlib
import io
import lzma
import os
import shutil
import sys
import tarfile
import urllib.request

JRE = {
    'arm64-v8a': ('https://github.com/AngelAuraMC/angelauramc-openjdk-build/releases/download/download_jre25/jre25-android-arm64.tar.xz',
                  'd3eb7afe2240c26728a1bb440502c5f18ac3883e932d202dd7f0c9bcbbce4c37'),
    'x86_64': ('https://github.com/AngelAuraMC/angelauramc-openjdk-build/releases/download/download_jre25/jre25-android-x86_64.tar.xz',
               '7fca862ee1b2d5fe23cd9c9c3d9b7ad3c241947ad1a6cc9464ef2e674867105d'),
}
ROOT_FILES = ['research-lock.json', 'crates/horizon-prepare/src/exporters.rs', 'LICENSE']
ROOT_DIRS = ['mods/horizon/src/test/java']


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def fetch(url, want, cache):
    os.makedirs(cache, exist_ok=True)
    path = os.path.join(cache, url.rsplit('/', 1)[1])
    if not (os.path.isfile(path) and sha256(path) == want):
        print('downloading', url)
        urllib.request.urlretrieve(url, path + '.part')
        os.replace(path + '.part', path)
    got = sha256(path)
    if got != want:
        sys.exit(f'{path}: SHA-256 {got}, expected {want}')
    return path


def add_file(out, name, data, mode=0o644):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    out.addfile(info, io.BytesIO(data))


def main():
    src, abi, exe, libcxx, out_dir = sys.argv[1:6]
    url, want = JRE[abi]
    jre = fetch(url, want, os.path.join(out_dir, '..', 'cache'))
    dest = os.path.join(out_dir, 'prepare', abi)
    os.makedirs(dest, exist_ok=True)
    target = os.path.join(dest, 'tools.tar.xz')
    shutil.copyfile(os.path.join(src, 'research-lock.json'), os.path.join(out_dir, 'prepare', 'research-lock.json'))
    # USTAR: the app's reader (Prepare.java) takes plain files and folders, no links or long-name records.
    with tarfile.open(target + '.part', 'w:xz', format=tarfile.USTAR_FORMAT, preset=9) as out:
        with open(exe, 'rb') as f:
            add_file(out, 'horizon-prepare', f.read(), 0o755)
        with tarfile.open(jre, 'r:xz') as t:
            members = {m.name: m for m in t.getmembers()}
            for m in t.getmembers():
                name = 'jre/' + m.name[2:] if m.name.startswith('./') else 'jre/' + m.name
                if m.isdir():
                    continue
                real = m
                # legal/ links to java.base's texts: copied as files.
                for _ in range(8):
                    if not (real.issym() or real.islnk()):
                        break
                    base = os.path.dirname(real.name) if real.issym() else ''
                    linked = os.path.normpath(os.path.join(base, real.linkname)).replace('\\', '/')
                    real = members.get(linked) or members.get('./' + linked)
                    if real is None:
                        sys.exit(f'{m.name}: link to nothing')
                if not real.isfile():
                    continue
                add_file(out, name, t.extractfile(real).read(), real.mode & 0o777)
        with open(libcxx, 'rb') as f:
            add_file(out, 'jre/lib/libc++_shared.so', f.read(), 0o755)
        for rel in ROOT_FILES:
            with open(os.path.join(src, rel), 'rb') as f:
                add_file(out, 'root/' + rel, f.read())
        for rel in ROOT_DIRS:
            for dirpath, _, files in os.walk(os.path.join(src, rel)):
                for name in sorted(files):
                    path = os.path.join(dirpath, name)
                    with open(path, 'rb') as f:
                        add_file(out, 'root/' + os.path.relpath(path, src).replace('\\', '/'), f.read())
    os.replace(target + '.part', target)
    print(f'{target}: {os.path.getsize(target) / 1048576:.1f} MB')


if __name__ == '__main__':
    main()
