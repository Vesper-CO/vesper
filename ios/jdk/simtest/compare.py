"""How two preparations' JSON files differ, without their contents (they come from Minecraft): the same data in
another order, or how many values differ and the first few paths to them.
    python3 compare.py <dir a> <dir b> <file>..."""
import json
import os
import sys


def canon(v):
    if isinstance(v, dict):
        return {k: canon(x) for k, x in v.items()}
    if isinstance(v, list):
        return sorted((canon(x) for x in v), key=lambda x: json.dumps(x, sort_keys=True))
    return v


def walk(a, b, path, out):
    if type(a) is not type(b):
        out.append(path or "/")
    elif isinstance(a, dict):
        for k in sorted(set(a) | set(b)):
            if k not in a or k not in b:
                out.append(f"{path}/{k}")
            else:
                walk(a[k], b[k], f"{path}/{k}", out)
    elif isinstance(a, list):
        if len(a) != len(b):
            out.append(f"{path} (length {len(a)} vs {len(b)})")
        for i, (x, y) in enumerate(zip(a, b)):
            walk(x, y, f"{path}[{i}]", out)
    elif a != b:
        out.append(path or "/")


for name in sys.argv[3:]:
    pa, pb = (os.path.join(d, name) for d in sys.argv[1:3])
    if not name.endswith(".json"):
        continue
    with open(pa, encoding="utf-8") as f:
        a = json.load(f)
    with open(pb, encoding="utf-8") as f:
        b = json.load(f)
    if a == b:
        print(f"  {name}: same data (formatting only)")
    elif canon(a) == canon(b):
        print(f"  {name}: same data, lists in another order")
    else:
        out = []
        walk(a, b, "", out)
        print(f"  {name}: {len(out)} values differ, e.g. {', '.join(p[:80] for p in out[:4])}")
