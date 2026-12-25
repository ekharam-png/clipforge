#!/usr/bin/env python3
"""Fetches the file that tells faces apart, for the tests, into
build/face-model. It is NOT part of ClipForge and never goes into the
repository or an app: nobody says which photos it was made from
(docs/HANDOVER.md, "Photos, phase 5")."""
import hashlib
import urllib.request
from pathlib import Path

NAME = "face_recognition_sface_2021dec.onnx"
SHA = "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"
URL = "https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/" + NAME

out = Path(__file__).resolve().parents[2] / "build" / "face-model" / NAME
if not out.exists() or hashlib.sha256(out.read_bytes()).hexdigest() != SHA:
    data = urllib.request.urlopen(URL, timeout=120).read()
    if hashlib.sha256(data).hexdigest() != SHA:
        raise SystemExit("this is not the file that was expected")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(data)
print(out)
