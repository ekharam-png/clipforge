#!/usr/bin/env python3
"""Downloads the sample NEF files of the Photos tests.

Only files that raw.pixls.us marks CC0 (public domain), each pinned by its
SHA-256. The mark is checked again on every download. They go into
build/photo-samples (or $CLIPFORGE_PHOTO_SAMPLES), which git ignores: they
are never in the repository. Each was
looked at: none shows a person.

    python3 tool/photos/get_samples.py
"""
import concurrent.futures
import hashlib
import json
import os
import pathlib
import re
import sys
import time
import urllib.request

SITE = "https://raw.pixls.us"
# Number on the site, camera, SHA-256.
SAMPLES = [
    (1785, "D1X", "ff80b83537a909e6adabeb091a12e4d5c83993e011672705366e7de39601695b"),
    (4456, "E5700", "6efeb5049cb4957f0586c47478caed2c5cfdce23eed6b65f5e65ab50ab7c1294"),
    (2060, "D70", "dd6405aeb33b0cd5bf66c98ba98ccbb478a765450cfd130810e470dab8d1f4b4"),
    (3519, "D3", "0626c09a58ca12ee4c12f919772abd4fd053c7d88c2f2b25e8d9be7c26cc7fd5"),
    (928, "D300", "f1162624678ae9b0e0e835fcbe77d97584fc88ceefd996e38ee126942b54bc8c"),
    (4229, "D3100", "e8113b6e7285155f9f2b88f81566dab63a59cf5559d6915113b74e8c3a8680f6"),
    (896, "D750", "3389da2bd0997be2f8e1408d8d0fba09f5062de05c4017a0bbf2849d8f0cd2a1"),
    (1415, "D5600", "82e15f02c4037820e80f14bacfacdc52ea29721b3c70d2cf08b237b50ce8db05"),
    (1841, "D850", "e54b5d4f0d5c721a90309741c60754e687750f1b2d366ac2587d870eef121126"),
    (3584, "Z 6", "3cbd9acf9e9bfd7d0c62c46436109556a101f7535c5fd25f86dad6ea61bf3886"),
    (4216, "Z 7_2", "5b8322b8bb2bd72a5a824e558d5ee9cdc5790085baaf3e6c14825c3e3b919286"),
    (6886, "Z f", "c888f109dc420e359853a2ce768d8a6274b8ba0109b2f5cb6e0c982981d5a624"),
    (6617, "Z 8", "c13a8675294456b9c979e6c1e556951654f35377b2870af2874bfb556f21ce40"),
    (7743, "Z5_2", "b44bb31787098631a396b553454a8ebf960766d9b538521ce9852896bd6df3a8"),
]


def fetch(url):
    for turn in range(4):
        try:
            with urllib.request.urlopen(url, timeout=120) as answer:
                return answer.read()
        except OSError:
            if turn == 3:
                raise
            time.sleep(2 ** turn * 2)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    out = pathlib.Path(os.environ.get("CLIPFORGE_PHOTO_SAMPLES")
                       or pathlib.Path(__file__).resolve().parents[2]
                       / "build" / "photo-samples")
    out.mkdir(parents=True, exist_ok=True)
    missing = []
    for number, camera, pin in SAMPLES:
        path = out / f"{camera.replace(' ', '_')}_{number}.NEF"
        if not (path.exists() and sha(path.read_bytes()) == pin):
            missing.append((number, camera, pin, path))
    if missing:
        listing = {}
        for row in json.loads(fetch(f"{SITE}/json/getrepository.php?set=all"))["data"]:
            found = re.search(r"getfile\.php/(\d+)/", row[7])
            if found:
                listing[int(found[1])] = row

        def get(sample):
            number, camera, pin, path = sample
            row = listing.get(number)
            if row is None or "creativecommons.org/publicdomain/zero/" not in row[5]:
                sys.exit(f"{camera} ({number}) is not marked CC0 any more")
            data = fetch(f"{SITE}/getfile.php/{number}/nice/sample.NEF")
            if sha(data) != pin:
                sys.exit(f"{camera} ({number}): not the pinned file")
            path.write_bytes(data)
            print(f"{path.name}: {len(data) / 1e6:.1f} MB, CC0, SHA-256 right", flush=True)

        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            list(pool.map(get, missing))
    print(f"{len(SAMPLES)} sample photos in {out}")


if __name__ == "__main__":
    main()
