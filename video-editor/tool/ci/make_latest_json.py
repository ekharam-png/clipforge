#!/usr/bin/env python3
# Writes latest.json for a release: what the app's update check reads
# (lib/core/update/update_info.dart).
#
#   python3 tool/ci/make_latest_json.py --dir <folder with the release files> \
#       --version 1.12.0 --build 142 --base-url https://github.com/<owner>/<repo> \
#       --tag v1.12.0 [--out latest.json]
#
# Old fields (kept): version, build, date, notes_url.
# New in 1.12: "platforms" - for each system the FIXED-NAME file of this
# release, its size in bytes and its SHA-256, which the app checks before it
# uses a download:
#   windows   -> ClipForge-windows.zip
#   macos     -> ClipForge-macos.zip
#   android   -> ClipForge-android.apk
# (No 32-bit Android file since 1.15: such a phone finds no entry and the
# app offers the download page.)
# New in 1.16: "links" - the outside addresses of the moment (site, download
# page, feedback, help, privacy) from tool/ci/links.json, so that installed
# apps follow a move of the site without a new build. Apps before 1.16
# ignore it. --links <file> names another links.json; --no-links leaves the
# object out.
# The address is the file inside THIS release (releases/download/<tag>/...),
# not "latest": the size and fingerprint belong to exactly this file.
# "test": true (--test, 1.19) marks the newest test build: the same file in
# the pre-release "test-builds" (lib/core/links.dart, kTestLatestJsonUrl).
# Standard library only.
import argparse
import datetime
import hashlib
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import links as links_file  # noqa: E402

FILES = {
    "windows": "ClipForge-windows.zip",
    "macos": "ClipForge-macos.zip",
    "android": "ClipForge-android.apk",
}


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--build", required=True, type=int)
    ap.add_argument("--base-url", required=True, help="https://github.com/<owner>/<repo>")
    ap.add_argument("--tag", required=True)
    ap.add_argument("--date", help="UTC, ISO 8601 (default: now)")
    ap.add_argument("--out", help="default: <dir>/latest.json")
    ap.add_argument("--allow-missing", action="store_true",
                    help="leave out a system whose file is not there instead of failing")
    ap.add_argument("--links", help="another links.json (default: tool/ci/links.json)")
    ap.add_argument("--no-links", action="store_true", help="write no \"links\" object")
    ap.add_argument("--test", action="store_true",
                    help="a test build: the app shows its build number and offers it only where test builds are on")
    args = ap.parse_args()

    base = args.base_url.rstrip("/")
    platforms = {}
    for key, name in FILES.items():
        path = os.path.join(args.dir, name)
        if not os.path.isfile(path):
            if args.allow_missing:
                continue
            print("error: %s is missing from %s" % (name, args.dir), file=sys.stderr)
            return 1
        platforms[key] = {
            "url": "%s/releases/download/%s/%s" % (base, args.tag, name),
            "size": os.path.getsize(path),
            "sha256": sha256_of(path),
        }
    latest = {
        "version": args.version,
        "build": args.build,
        "date": args.date or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "notes_url": "%s/releases/tag/%s" % (base, args.tag),
        "platforms": platforms,
    }
    if args.test:
        latest["test"] = True
    if not args.no_links:
        try:
            latest["links"] = links_file.latest_links(args.links)
        except (OSError, ValueError, KeyError) as e:
            print("error: links.json: %s" % e, file=sys.stderr)
            return 1
    out = args.out or os.path.join(args.dir, "latest.json")
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(latest, f, separators=(",", ":"))
        f.write("\n")
    print(json.dumps(latest, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
