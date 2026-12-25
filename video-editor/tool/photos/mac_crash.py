#!/usr/bin/env python3
"""Prints what macOS wrote down about a ClipForge that crashed in a test on
GitHub: the reason and what the crashed thread was doing."""
import json
import time
from pathlib import Path

time.sleep(20)  # the report comes a moment after the crash
found = [f for d in (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports"))
         if d.is_dir() for f in d.glob("*.ips") if "clipforge" in f.name.lower()]
if not found:
    print("macOS wrote no crash report")
for f in found:
    j = json.loads(f.read_text("utf-8", "replace").split("\n", 1)[1])
    print("==", f.name)
    for k in ("exception", "termination", "asi", "lastExceptionBacktrace"):
        if k in j and k != "lastExceptionBacktrace":
            print(k, json.dumps(j[k]))
    images = j.get("usedImages", [])

    def show(frames):
        for x in frames[:45]:
            i = x.get("imageIndex", -1)
            name = images[i].get("name", "?") if 0 <= i < len(images) else "?"
            print("   ", name, x.get("symbol", hex(x.get("imageOffset", 0))), x.get("symbolLocation", ""))

    if "lastExceptionBacktrace" in j:
        print("exception thrown at")
        show(j["lastExceptionBacktrace"])
    for n, t in enumerate(j.get("threads", [])):
        if t.get("triggered"):
            print("thread", n, t.get("name") or t.get("queue") or "")
            show(t["frames"])
