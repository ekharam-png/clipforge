"""Starts the shipped Claude helper with the photo engine of the finished app
and lets it edit a drawn photo (used by the build):

  python check_photo_tools.py <clipforge-mcp> <photo engine> <a .jpg>

The engine is copied next to a copy of the helper, as the app does it.
"""
import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile

helper, engine, picture = map(os.path.abspath, sys.argv[1:4])
name = {"win32": "photo_engine.dll", "darwin": "libphoto_engine.dylib"}.get(
    sys.platform, "libphoto_engine.so")
work = os.path.realpath(tempfile.mkdtemp(prefix="cf photo tools "))
for d in ("app", "shoot", "ClipForge/photos", "ClipForge/projects"):
    os.makedirs(os.path.join(work, d))
exe = shutil.copy(helper, os.path.join(work, "app"))
shutil.copyfile(engine, os.path.join(work, "app", name))
photo = shutil.copyfile(picture, os.path.join(work, "shoot", "a.jpg"))
with open(os.path.join(work, "ClipForge/photos/photos.json"), "w") as f:
    json.dump({"photoSchemaVersion": 3, "photos": [],
               "folders": [{"path": os.path.dirname(photo)}]}, f)
before = open(photo, "rb").read()

p = subprocess.Popen(
    [exe, "--projects-dir", os.path.join(work, "ClipForge", "projects")],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, encoding="utf-8",
    env={**os.environ, "CLIPFORGE_MCP_NO_HANDOVER": "1"})


def ask(id, method, params):
    p.stdin.write(json.dumps(
        {"jsonrpc": "2.0", "id": id, "method": method, "params": params}) + "\n")
    p.stdin.flush()
    for line in p.stdout:
        answer = json.loads(line)
        if answer.get("id") == id:
            return answer["result"]
    sys.exit("the helper stopped")


ask(1, "initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                      "clientInfo": {"name": "build check", "version": "1"}})
r = ask(2, "tools/call", {"name": "edit_photos", "arguments": {
    "paths": [photo], "adjust": {"exposure": 1}}})
p.stdin.close()
p.wait(30)
pictures = [base64.b64decode(c["data"]) for c in r["content"] if c["type"] == "image"]
print(r["content"][0]["text"])
if r.get("isError") or len(pictures) != 2 or pictures[0] == pictures[1]:
    sys.exit("the photo tools do not work in this build")
if open(photo, "rb").read() != before:
    sys.exit("the photo was changed")
print("the photo tools work")
