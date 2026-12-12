"""Pack your own prepared Java resources into a Vesper iOS .ipa, on your own computer.

    py -3 pack-java-resources.py Vesper.ipa [prepared-folder]

The prepared folder defaults to the newest one under %APPDATA%\\Vesper\\rust\\prepared that has
horizon-resources.json (play once with Vesper's Rust edition to make it). Writes
Vesper-with-java.ipa next to the input; sideload that one. The resources come from your own
Minecraft copy: keep the packed .ipa to yourself, never upload or share it.
"""
import os, sys, zipfile, glob

def main():
    ipa = sys.argv[1]
    if len(sys.argv) > 2:
        src = sys.argv[2]
    else:
        root = os.path.join(os.environ.get('APPDATA', ''), 'Vesper', 'rust', 'prepared')
        found = [d for d in glob.glob(os.path.join(root, '*')) if os.path.isfile(os.path.join(d, 'horizon-resources.json'))]
        if not found:
            sys.exit('No prepared resources found: play once with Vesper\'s Rust edition on this computer.')
        src = max(found, key=os.path.getmtime)
    if not os.path.isfile(os.path.join(src, 'horizon-resources.json')):
        sys.exit(f'{src} has no horizon-resources.json')
    out = os.path.join(os.path.dirname(os.path.abspath(ipa)), 'Vesper-with-java.ipa')
    with zipfile.ZipFile(ipa) as zin:
        app = next(n.split('/')[1] for n in zin.namelist() if n.startswith('Payload/') and n.count('/') >= 2)
        dest = f'Payload/{app}/HorizonResources/'
        with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, allowZip64=True) as zout:
            for item in zin.infolist():
                if not item.filename.startswith(dest):
                    zout.writestr(item, zin.read(item))
            n = 0
            for base, _, files in os.walk(src):
                for f in files:
                    full = os.path.join(base, f)
                    if os.path.islink(full):
                        continue
                    zout.write(full, dest + os.path.relpath(full, src).replace(os.sep, '/'))
                    n += 1
    print(f'Packed {n} files from {src}\ninto {out}')

if __name__ == '__main__':
    main()
