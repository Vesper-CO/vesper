#!/usr/bin/env python3
"""Compiles native mods from Horizon's mod library into Vesper for iOS.

    python3 native_mods.py HORIZON_SRC PACKAGES_OUT

iOS runs no code it did not ship with, so a native mod can't be built on the phone the way Horizon's launcher builds
one on a computer. This builds them into the game instead, through the same entry Horizon's launcher-generated games
use (horizon_mod_host::main_with with the mods' entries and their `BuiltMod` list):

  1. reads the published library index and takes the newest version of each native mod made for this game version;
  2. keeps a mod only when the IPA may carry it and the iPhone can build it:
     - its license lets Vesper for iOS (GPL-3.0) carry it (LICENSES below: permissive licenses, MPL, and GPL-3.0 and
       LGPL, whose source ships in each mod's package; not GPL-2.0-only, which GPL-3.0 can't be combined with, AGPL,
       non-commercial or custom licenses);
     - it uses only the mod API: no `[native.*]` table (game patches), no build script, and no dependency except
       horizon-mod-api and crates Horizon's own Cargo.lock already has;
     - it is made for this Horizon commit, or lists what it uses (`uses.json`), as Horizon's launcher requires to
       build a mod on another build;
     - its package is at most PACKAGE_MAX unpacked, and all of them together at most TOTAL_MAX (the room goes to
       native-mods-first.txt, then to the most downloaded);
     - it is not named in native-mods-exclude.txt;
  3. downloads each from github.com only and checks its size and SHA-256 against the index;
  4. `cargo check`s every mod for aarch64-apple-ios and leaves out those that don't compile on this Horizon;
  5. writes crates/vesper-native-mods (the mods as workspace crates and a list of their entries, which
     vesper-horizon registers) and copies each mod's package to PACKAGES_OUT/<id>/, which the app bundle carries as
     Vesper.app/horizon-native-mods/<id>/, beside the executable where Horizon reads it. PACKAGES_OUT/index.json lists
     them for the app's Library.

Every mod is off until the player turns it on (`mod.<id>:true` in the game folder's horizon-mods.txt).

If anything goes wrong (no network, an index Vesper can't read) the game is built with no native mods: never a lost
build. Needs Python 3.11, cargo, rustup's aarch64-apple-ios target and the network.
"""
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib
import urllib.request
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
INDEX_URLS = [
    "https://horizon-rust.github.io/horizon-mods/index.json",
    "https://dl.playhorizon.dev/mods/pages/index.json",
]
TARGET = "aarch64-apple-ios"
PACKAGE_MAX = 6 * 1024 * 1024
TOTAL_MAX = 40 * 1024 * 1024
DOWNLOAD_MAX = 64 * 1024 * 1024
# SPDX ids a mod's license expression may be made of: what a GPL-3.0 app may include. Permissive code licenses, MPL,
# GPL-3.0 and LGPL (the mod's source ships in its package, unchanged, and the app's is public), and Creative Commons
# attribution licenses for art (the package keeps its notices).
LICENSES = {
    "MIT", "MIT-0", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib", "0BSD", "Unlicense", "CC0-1.0",
    "MPL-2.0", "CC-BY-3.0", "CC-BY-4.0", "CC-BY-SA-3.0", "CC-BY-SA-4.0",
    "GPL-3.0", "GPL-3.0-only", "GPL-3.0-or-later", "LGPL-3.0", "LGPL-3.0-only", "LGPL-3.0-or-later",
    "LGPL-2.1", "LGPL-2.1-only", "LGPL-2.1-or-later", "GPL-2.0-or-later",
}
CRATE_PREFIX = "vesper-nm-"


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def ids_in(path):
    if not path.is_file():
        return set()
    return {l.split("#", 1)[0].strip() for l in path.read_text(encoding="utf-8").splitlines()} - {""}


def license_ok(expr):
    """An SPDX expression of allowed ids joined by AND/OR (OR needs only one side; this asks every one)."""
    parts = re.split(r"\s+(?:AND|OR)\s+", (expr or "").replace("(", " ").replace(")", " ").strip())
    return bool(parts) and all(p.strip() in LICENSES for p in parts)


def fetch(url, limit):
    if not url.startswith("https://"):
        raise ValueError(f"not https: {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "vesper-ios-build"})
    with urllib.request.urlopen(req, timeout=60) as r:
        data = r.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f"larger than {limit} bytes: {url}")
    return data


def load_index():
    for url in INDEX_URLS:
        try:
            d = json.loads(fetch(url, 32 * 1024 * 1024))
            if d.get("schema") == 1 and isinstance(d.get("projects"), list):
                return d
            log(f"{url}: an index Vesper doesn't read (schema {d.get('schema')})")
        except Exception as e:  # next mirror
            log(f"{url}: {e}")
    return None


def locked_crates(src):
    """Crates.io packages Horizon's Cargo.lock has: a mod may depend on these (the build already trusts them)."""
    lock = tomllib.loads((src / "Cargo.lock").read_text(encoding="utf-8"))
    return {p["name"] for p in lock.get("package", []) if str(p.get("source", "")).startswith("registry+")}


def safe_names(z):
    for n in z.namelist():
        p = Path(n)
        if n.startswith(("/", "\\")) or ".." in p.parts or ":" in n:
            raise ValueError(f"unsafe path in package: {n}")
    return z.namelist()


def examine(project, src, commit, game, locked):
    """(why it's left out, or None, and the facts needed later)."""
    versions = [v for v in project.get("versions", []) if v.get("game") == game]
    if not versions:
        return f"no version for {game}", None
    v = versions[0]
    f = v.get("file") or {}
    url, sha, size = f.get("url", ""), f.get("sha256", ""), f.get("size", 0)
    if not license_ok(project.get("license")):
        return f"license {project.get('license')!r} is not one the app may carry", None
    if not url.startswith("https://github.com/") or not re.fullmatch(r"[0-9a-f]{64}", sha or ""):
        return "download is not on github.com with a SHA-256", None
    if not isinstance(size, int) or size <= 0 or size > DOWNLOAD_MAX:
        return f"download size {size}", None
    data = fetch(url, DOWNLOAD_MAX)
    if hashlib.sha256(data).hexdigest() != sha:
        return "SHA-256 doesn't match the index", None
    z = zipfile.ZipFile(io.BytesIO(data))
    names = safe_names(z)
    unpacked = sum(i.file_size for i in z.infolist())
    if unpacked > PACKAGE_MAX:
        return f"package is {unpacked // 1048576} MiB unpacked (the most is {PACKAGE_MAX // 1048576})", None
    manifest = tomllib.loads(z.read("horizon-mod.toml").decode("utf-8"))
    cargo = tomllib.loads(z.read("Cargo.toml").decode("utf-8"))
    if manifest.get("id") != project["id"]:
        return f"package id {manifest.get('id')!r} isn't the library's", None
    native = manifest.get("native")
    if not isinstance(native, dict):
        return "not a native package", None
    tables = [k for k, val in native.items() if isinstance(val, (dict, list))]
    if tables:
        return "patches the game ([native." + ", native.".join(tables) + "]), which needs Horizon's launcher", None
    if "internals" in manifest or "internals" in native:
        return "uses the game's internals", None
    pkg = cargo.get("package", {})
    if "build.rs" in names and pkg.get("build") is not False or isinstance(pkg.get("build"), str):
        return "has a build script", None
    if native.get("horizon") != commit and "uses.json" not in names:
        return f"made for Horizon {str(native.get('horizon'))[:7]} and lists nothing it uses", None
    deps = {}
    for key, spec in (cargo.get("dependencies") or {}).items():
        name = spec.get("package", key) if isinstance(spec, dict) else key
        if name == "horizon-mod-api":
            deps[key] = {"path": "../../../horizon-mod-api"} | ({"package": name} if key != name else {})
            continue
        if name not in locked:
            return f"depends on {name}, which Horizon doesn't use", None
        if isinstance(spec, str):
            deps[key] = {"version": spec}
        elif isinstance(spec, dict) and set(spec) <= {"version", "features", "default-features", "package"} and "version" in spec:
            deps[key] = dict(spec)
        else:
            return f"dependency {key} is not a plain crates.io one", None
    if not any(d.get("path") for d in deps.values()):
        return "doesn't depend on horizon-mod-api", None
    lib = cargo.get("lib", {}).get("path", "src/lib.rs")
    if lib not in names:
        return f"no {lib}", None
    side = manifest.get("side", "client")
    if side not in ("client", "both", "server"):
        return f"side {side!r}", None
    return None, {
        "zip": z, "unpacked": unpacked, "version": str(manifest.get("version", "")), "side": side, "lib": lib,
        "edition": pkg.get("edition") if pkg.get("edition") in ("2021", "2024") else "2024", "deps": deps,
        "meta": {"id": project["id"], "name": project.get("name", project["id"]), "version": manifest.get("version", ""),
                 "summary": project.get("summary", ""), "license": project.get("license", ""),
                 "icon": project.get("icon", ""), "side": side},
    }


def own_mods(commit):
    """Vesper's own mods (vesper-mods/<id>/), made for touch screens: always built in, ahead of the library's. Their
    packages get this build's Horizon commit as their [native] pins."""
    mods = {}
    for d in sorted((HERE / "vesper-mods").iterdir() if (HERE / "vesper-mods").is_dir() else []):
        if not (d / "horizon-mod.toml").is_file():
            continue
        text = (d / "horizon-mod.toml").read_text(encoding="utf-8")
        text = re.sub(r'(?m)^(horizon|mixins) = "[0-9a-f]{40}"', lambda m: f'{m.group(1)} = "{commit}"', text)
        manifest = tomllib.loads(text)
        cargo = tomllib.loads((d / "Cargo.toml").read_text(encoding="utf-8"))
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
            for f in sorted(d.rglob("*")):
                if f.is_file() and "target" not in f.parts:
                    rel = f.relative_to(d).as_posix()
                    z.writestr(rel, text if rel == "horizon-mod.toml" else f.read_bytes())
            z.writestr("LICENSE", (HERE.parent / "LICENSE").read_text(encoding="utf-8"))
        z = zipfile.ZipFile(io.BytesIO(buf.getvalue()))
        mid, side = manifest["id"], manifest.get("side", "client")
        mods[mid] = {
            "zip": z, "unpacked": sum(i.file_size for i in z.infolist()), "version": manifest["version"], "side": side,
            "lib": "src/lib.rs", "edition": cargo["package"].get("edition", "2024"),
            "deps": {"horizon-mod-api": {"path": "../../../horizon-mod-api"}},
            "meta": {"id": mid, "name": manifest.get("name", mid), "version": manifest["version"],
                     "summary": manifest.get("description", ""), "license": cargo["package"].get("license", ""),
                     "icon": "", "side": side, "source": "vesper"},
        }
    return mods


def toml_value(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, str):
        return json.dumps(v)
    if isinstance(v, list):
        return "[" + ", ".join(toml_value(x) for x in v) + "]"
    if isinstance(v, dict):
        return "{ " + ", ".join(f"{json.dumps(k)} = {toml_value(x)}" for k, x in v.items()) + " }"
    raise ValueError(v)


def write_crate(src, mods):
    """crates/vesper-native-mods: the mods' crates under mods/<id> and `ALL`, the list vesper-horizon registers."""
    root = src / "crates/vesper-native-mods"
    shutil.rmtree(root, ignore_errors=True)
    (root / "src").mkdir(parents=True)
    deps, rows = [], []
    for mid, m in sorted(mods.items()):
        d = root / "mods" / mid
        m["zip"].extractall(d)
        for junk in ("Cargo.lock", ".cargo", "target"):
            p = d / junk
            shutil.rmtree(p, ignore_errors=True) if p.is_dir() else p.unlink(missing_ok=True)
        cargo = [
            "[package]", f'name = "{CRATE_PREFIX}{mid}"', f"version = {json.dumps(m['version'] or '0.0.0')}",
            f"edition = {json.dumps(m['edition'])}", "publish = false", "build = false", "",
            "[lib]", f'name = "nm_{mid}"', f"path = {json.dumps(m['lib'])}", "", "[dependencies]",
        ] + [f"{json.dumps(k)} = {toml_value(v)}" for k, v in m["deps"].items()]
        (d / "Cargo.toml").write_text("\n".join(cargo) + "\n", encoding="utf-8")
        deps.append(f'{CRATE_PREFIX}{mid} = {{ path = "mods/{mid}" }}')
        side = {"client": "Client", "both": "Both", "server": "Server"}[m["side"]]
        rows.append(f'    Native {{ id: "{mid}", version: {json.dumps(m["version"])}, side: Side::{side}, hooks: nm_{mid}::hooks }},')
    (root / "Cargo.toml").write_text("\n".join([
        "[package]", 'name = "vesper-native-mods"', 'version = "0.1.0"', "edition.workspace = true",
        "license.workspace = true", "publish = false",
        'description = "Native mods from Horizon\'s library, compiled into Vesper for iOS (ios/horizon/native_mods.py)"',
        "", "[dependencies]", 'horizon-mod-api = { path = "../horizon-mod-api" }', *deps, "",
    ]), encoding="utf-8")
    (root / "src/lib.rs").write_text(
        "//! Generated by ios/horizon/native_mods.py: the native mods compiled into this game.\n"
        "use mod_api::Side;\n\n"
        "/// One compiled-in mod: what `BuiltMod` says of it, and its hooks.\n"
        "pub struct Native {\n    pub id: &'static str,\n    pub version: &'static str,\n    pub side: Side,\n"
        "    pub hooks: fn() -> Box<dyn mod_api::Hooks>,\n}\n\n"
        "/// Every compiled-in mod, by id.\npub const ALL: &[Native] = &[\n" + "\n".join(rows) + ("\n" if rows else "") + "];\n",
        encoding="utf-8")
    # Workspace members: the list crate and each mod.
    ws = src / "Cargo.toml"
    text = ws.read_text(encoding="utf-8")
    text = re.sub(r'\n    "crates/vesper-native-mods[^"]*",', "", text)
    members = ['    "crates/vesper-native-mods",'] + [f'    "crates/vesper-native-mods/mods/{mid}",' for mid in sorted(mods)]
    text = text.replace("members = [\n", "members = [\n" + "\n".join(members) + "\n", 1)
    ws.write_text(text, encoding="utf-8")


def cargo(src, *args):
    return subprocess.run(["cargo", *args], cwd=src, capture_output=True, text=True)


def broken(src, mods):
    """Mods whose own code fails `cargo check` for iOS (or that stop Cargo from resolving), by id."""
    bad = {}
    r = cargo(src, "metadata", "--format-version", "1", "--no-deps")
    if r.returncode != 0:
        for mid in mods:
            if f"{CRATE_PREFIX}{mid}" in r.stderr or f"mods/{mid}" in r.stderr.replace("\\", "/"):
                bad[mid] = "Cargo can't resolve it: " + r.stderr.strip().splitlines()[-1][:200]
        return bad or {mid: "Cargo can't resolve the mods" for mid in mods}
    args = ["check", "--target", TARGET, "--keep-going", "--message-format=json"]
    for mid in mods:
        args += ["-p", f"{CRATE_PREFIX}{mid}"]
    r = cargo(src, *args)
    for line in r.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("reason") != "compiler-message" or msg.get("message", {}).get("level") != "error":
            continue
        m = re.search(re.escape(CRATE_PREFIX) + r"([a-z0-9_]+)@", msg.get("package_id", ""))
        if m and m.group(1) in mods:
            bad.setdefault(m.group(1), "doesn't compile: " + msg["message"].get("message", "")[:200])
    if r.returncode != 0 and not bad:
        tail = (r.stderr.strip().splitlines() or ["?"])[-1]
        return {mid: f"the check failed: {tail[:200]}" for mid in mods}
    return bad


def list_errors(src, mods):
    """None when the list crate compiles; else the mods on the lines its errors point at (empty: none of them)."""
    r = cargo(src, "check", "--target", TARGET, "-p", "vesper-native-mods", "--message-format=json")
    if r.returncode == 0:
        return None
    order = sorted(mods)
    first = None
    lines = (src / "crates/vesper-native-mods/src/lib.rs").read_text(encoding="utf-8").splitlines()
    for n, line in enumerate(lines, 1):
        if line.startswith("    Native { id: "):
            first = n if first is None else first
    bad = set()
    for line in r.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("reason") != "compiler-message" or msg["message"].get("level") != "error":
            continue
        for span in msg["message"].get("spans", []):
            if span.get("file_name", "").replace("\\", "/").endswith("vesper-native-mods/src/lib.rs") and first:
                i = span.get("line_start", 0) - first
                if 0 <= i < len(order):
                    bad.add(order[i])
    return bad


def main():
    src, out = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    commit = os.environ.get("VESPER_HORIZON_COMMIT") or subprocess.run(
        ["git", "rev-parse", "HEAD"], cwd=src, capture_output=True, text=True).stdout.strip()
    game = re.search(r'VANILLA_VERSION: &str = "([^"]+)"', (src / "crates/horizon-core/src/version.rs").read_text()).group(1)
    excluded = ids_in(HERE / "native-mods-exclude.txt")
    first = ids_in(HERE / "native-mods-first.txt")
    left_out, mods = {}, {}
    try:
        mods.update(own_mods(commit))
        log(f"Vesper's own mods: {len(mods)}")
    except Exception as e:
        log(f"Vesper's own mods couldn't be read: {e}")
    index = None if os.environ.get("VESPER_NATIVE_MODS") == "none" else load_index()
    if index:
        locked = locked_crates(src)
        # The room goes to the mods named in native-mods-first.txt (small ones that help on a phone),
        # then to the most downloaded.
        projects = sorted((p for p in index["projects"] if p.get("kind") == "native-mod"),
                          key=lambda p: (p.get("id") not in first, -int(p.get("downloads") or 0)))
        total = sum(m["unpacked"] for m in mods.values())
        for p in projects:
            mid = p.get("id", "")
            if not re.fullmatch(r"[a-z0-9_]{1,64}", mid):
                continue
            if mid in mods:
                left_out[mid] = "the same id as one of Vesper's own mods"
                continue
            if mid in excluded:
                left_out[mid] = "named in native-mods-exclude.txt"
                continue
            try:
                why, m = examine(p, src, commit, game, locked)
            except Exception as e:
                why, m = f"couldn't be read: {e}", None
            if why is None and total + m["unpacked"] > TOTAL_MAX:
                why = "the app's room for native mods is full"
            if why:
                left_out[mid] = why
                continue
            total += m["unpacked"]
            mods[mid] = m
        log(f"{len(mods)} native mods to try, {len(left_out)} left out before compiling.")
    else:
        log("No library mods in this build (no library index).")
    if mods:
        for _ in range(3):
            if not mods:
                break
            write_crate(src, mods)
            bad = broken(src, mods)
            if not bad:
                break
            for mid, why in bad.items():
                left_out[mid] = why
                mods.pop(mid, None)
            log(f"{len(bad)} didn't compile; trying again with {len(mods)}.")
        else:
            log("Mods still failed after three rounds: building with none.")
            mods = {}
    # The list itself: a mod whose `hooks` isn't what the list calls is left out by the line it's on.
    for _ in range(3):
        write_crate(src, mods)
        if not mods:
            break
        bad = list_errors(src, mods)
        if bad is None:
            break
        if not bad:
            log("The mods don't compile together: building with none.")
            left_out.update({mid: "didn't compile with the others" for mid in mods})
            mods = {}
            continue
        for mid in bad:
            left_out[mid] = "its entry (pub fn hooks) isn't the one Horizon's mods have"
            mods.pop(mid)
    else:
        mods = {}
        write_crate(src, mods)

    for mid, m in mods.items():
        m["zip"].extractall(out / mid)
    # Voice chat is in the game itself (vesper-voice): listed so the app can turn it on.
    with open(HERE / "vesper-voice" / "horizon-mod.toml", "rb") as f:
        voice = tomllib.load(f)
    voice = {"id": voice["id"], "name": voice["name"], "version": voice["version"], "summary": voice["description"],
             "license": voice["license"], "icon": "", "side": voice["side"], "source": "vesper"}
    listing = {"horizon": commit, "game": game, "mods": sorted([voice, *(m["meta"] for m in mods.values())], key=lambda x: x["name"].lower())}
    (out / "index.json").write_text(json.dumps(listing, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    report = [f"## Native mods built in: {len(mods)}", ""]
    if mods:
        report += [", ".join(f"`{m}`" for m in sorted(mods)), ""]
    if left_out:
        report += ["<details><summary>Left out: " + str(len(left_out)) + "</summary>", ""]
        report += [f"- `{i}`: {w}" for i, w in sorted(left_out.items())] + ["", "</details>"]
    text = "\n".join(report) + "\n"
    (out.parent / "native-mods-report.md").write_text(text, encoding="utf-8")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write(text)
    log(f"Native mods built in: {len(mods)}")


if __name__ == "__main__":
    main()
