"""Downloads one Minecraft version from Mojang into a .minecraft-style folder (versions/, libraries/, assets/) plus its
server jar, for the CI timing runs (ios-jdk.yml). Nothing it downloads is kept or uploaded.

    python3 mojang.py <version> <minecraft dir> <server jar path> [the version file's sha1]

Libraries come as the version's rules give them for MOJANG_OS (linux by default, as Horizon's preparer reads them on
Linux and iOS; osx for a preparer running on macOS). With a sha1 (research-lock.json's manifest_sha1) it takes that version file, which Mojang keeps by its sha1, instead of
the one Mojang lists now: Mojang republishes version files, and a preparer knows the ones from before it.
"""
import concurrent.futures
import hashlib
import json
import os
import sys
import time
import urllib.request

MANIFEST = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
SYSTEM = os.environ.get("MOJANG_OS", "linux")


def get(url):
    for attempt in range(5):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                return r.read()
        except OSError:
            if attempt == 4:
                raise
            time.sleep(2 ** attempt)


def fetch(url, path, sha1=None):
    if os.path.isfile(path) and (sha1 is None or hashlib.sha1(open(path, "rb").read()).hexdigest() == sha1):
        return
    data = get(url)
    if sha1 and hashlib.sha1(data).hexdigest() != sha1:
        raise SystemExit(f"{url}: wrong sha1")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".part", "wb") as f:
        f.write(data)
    os.replace(path + ".part", path)


def allowed(rules):
    if not rules:
        return True
    ok = False
    for rule in rules:
        os_name = rule.get("os", {}).get("name")
        if os_name is None or os_name == SYSTEM:
            ok = rule["action"] == "allow"
    return ok


def main():
    version, root, server = sys.argv[1:4]
    if len(sys.argv) > 4:
        raw = get(f"https://piston-meta.mojang.com/v1/packages/{sys.argv[4]}/{version}.json")
        if hashlib.sha1(raw).hexdigest() != sys.argv[4]:
            raise SystemExit("The version file doesn't match its sha1")
    else:
        listed = next(v for v in json.loads(get(MANIFEST))["versions"] if v["id"] == version)
        raw = get(listed["url"])
    meta = json.loads(raw)
    vdir = os.path.join(root, "versions", version)
    os.makedirs(vdir, exist_ok=True)
    with open(os.path.join(vdir, f"{version}.json"), "wb") as f:
        f.write(raw)
    jobs = [(meta["downloads"]["client"]["url"], os.path.join(vdir, f"{version}.jar"), meta["downloads"]["client"]["sha1"]),
            (meta["downloads"]["server"]["url"], server, meta["downloads"]["server"]["sha1"])]
    for lib in meta["libraries"]:
        art = lib.get("downloads", {}).get("artifact")
        if art and allowed(lib.get("rules")):
            jobs.append((art["url"], os.path.join(root, "libraries", art["path"]), art["sha1"]))
    index = meta["assetIndex"]
    index_path = os.path.join(root, "assets", "indexes", f"{index['id']}.json")
    fetch(index["url"], index_path, index["sha1"])
    for obj in json.load(open(index_path))["objects"].values():
        h = obj["hash"]
        jobs.append((f"https://resources.download.minecraft.net/{h[:2]}/{h}", os.path.join(root, "assets", "objects", h[:2], h), h))
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        list(pool.map(lambda j: fetch(*j), jobs))
    print(f"Minecraft {version}: {len(jobs)} files")


main()
