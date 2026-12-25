#!/usr/bin/env python3
"""Writes native/photo_engine/LICENSES.txt: the licences of everything the
photo engine is built from, in the form Flutter shows under
Settings > Licences (pubspec.yaml, "licenses").

  python3 tool/photos/engine_licenses.py          write it
  python3 tool/photos/engine_licenses.py --check  only: is every package in?

Run it after every change of native/photo_engine/Cargo.lock. It stops when
a package has a licence that does not go with GPL 3.
"""
import json
import re
import subprocess
import sys
from pathlib import Path

CRATE = Path(__file__).resolve().parents[2] / "native" / "photo_engine"
OUT = CRATE / "LICENSES.txt"
LINE = "\n" + "-" * 80 + "\n"
# Each goes with GPL 3; of "A OR B" one is enough.
FITS = {"MIT", "Apache-2.0", "Apache-2.0 WITH LLVM-exception", "BSD-2-Clause", "BSD-3-Clause",
        "Zlib", "Unlicense", "ISC", "IJG", "Unicode-3.0", "0BSD", "CC0-1.0", "MIT-0", "BSL-1.0"}
SYSTEMS = ["x86_64-pc-windows-msvc", "aarch64-apple-darwin", "x86_64-apple-darwin"]


def fits(expression: str) -> bool:
    e = expression.replace("/", " OR ")
    return all(any(o.strip(" ()") in FITS for o in part.split(" OR "))
               for part in re.split(r" AND ", e))


def packages():
    found = {}
    for system in SYSTEMS:
        meta = json.loads(subprocess.run(
            ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", system],
            cwd=CRATE, check=True, stdout=subprocess.PIPE).stdout)
        nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
        todo, seen = [meta["resolve"]["root"]], set()
        while todo:
            i = todo.pop()
            if i in seen:
                continue
            seen.add(i)
            for d in nodes[i]["deps"]:
                # What only builds or tests is not in the app.
                if any(k["kind"] is None for k in d["dep_kinds"]):
                    todo.append(d["pkg"])
        for p in meta["packages"]:
            if p["id"] in seen and p["name"] != "photo_engine":
                found[p["id"]] = p
    return sorted(found.values(), key=lambda p: (p["name"], p["version"]))


def texts(p):
    here = Path(p["manifest_path"]).parent
    names = re.compile(r"(licen[cs]e|copying|notice|unlicense)", re.I)
    for folder in [here, *here.parents][:4]:
        files = sorted(f for f in folder.iterdir()
                       if f.is_file() and names.match(f.name) and f.suffix.lower() in
                       ("", ".md", ".txt", ".mit", ".apache", ".rst") or
                       f.is_file() and re.match(r"licen[cs]e-", f.name, re.I))
        if files:
            return [f.read_text("utf-8", "replace").strip() for f in files]
        if "registry" in str(here):
            break
    return []


def main():
    by_text, bad = {}, []
    all_packages = packages()
    if "--check" in sys.argv:
        have = OUT.read_text("utf-8")
        missing = [p["name"] for p in all_packages if f"{p['name']} {p['version']}" not in have]
        if missing:
            sys.exit(f"not in LICENSES.txt, run this script: {', '.join(missing)}")
        print(f"{len(all_packages)} packages, all in LICENSES.txt")
        return
    for p in all_packages:
        expression = p["license"] or ""
        if not fits(expression):
            bad.append(f"{p['name']}: {expression or 'none given'}")
        found = texts(p) or [f"Licence: {expression}\nBy: {', '.join(p['authors']) or p['repository']}\n"
                             f"{p['repository'] or ''}"]
        for t in found:
            by_text.setdefault(t, []).append(f"{p['name']} {p['version']}")
    if bad:
        sys.exit("does not go with GPL 3, or not known here:\n" + "\n".join(bad))
    OUT.write_text(LINE.join("\n".join(names) + "\n\n" + t
                             for t, names in by_text.items()) + LINE +
                   "YuNet face detection model (OpenCV Zoo)\n\n" +
                   (CRATE / "models" / "LICENSE").read_text("utf-8").strip() + "\n", "utf-8")
    print(f"{len(all_packages)} packages, {len(by_text)} texts, {OUT.stat().st_size // 1024} KB")


main()
