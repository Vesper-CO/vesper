"""Fixes for joining servers from newer Horizon than the phones' one, for both phone builds (ios/horizon and
android/horizon prepare.py). patches/net-*.patch are Horizon's own commits (named in each file), applied in order. Once
HORIZON_SHA in build.sh has them all, delete the patches and this file."""
import glob
import os
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))


def apply():
    for path in sorted(glob.glob(os.path.join(HERE, 'patches', 'net-*.patch'))):
        name = os.path.basename(path)
        # LF, also from a Windows checkout.
        patch = open(path, 'rb').read().replace(b'\r\n', b'\n')

        def git(*args):
            return subprocess.run(['git', 'apply', *args, '-'], input=patch, capture_output=True)

        done = git('--whitespace=nowarn')
        if done.returncode == 0:
            print('patched:', name)
        elif git('--reverse', '--check').returncode == 0:
            print('unchanged:', name)
        else:
            raise SystemExit(f'{name} no longer applies:\n' + done.stderr.decode(errors='replace'))
