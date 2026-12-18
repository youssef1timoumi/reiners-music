"""A pretend Reiner's Music on a computer, for smoke.sh: it has two songs (tones), and once
/handoff is asked for, sends the first to the phone. What the phone asks is printed."""

import json
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

KEY = "ab" * 32
SONGS = [{"id": f"tone{i}", "title": f"Tone {i}", "artist": "Smoke test", "duration": 60} for i in (1, 2)]
FILES = {}
handoff = 0


class Computer(BaseHTTPRequestHandler):
    def do_GET(self):
        global handoff
        path = self.path.split("?")[0]
        if path == "/handoff":
            handoff += 1
            return self.say(b"{}")
        if self.headers.get("Authorization") != f"Bearer {KEY}":
            return self.say(b"{}", 401)
        if path.startswith("/v1/song/"):
            return self.say(FILES[path.rsplit("/", 1)[1]], kind="audio/mp4")
        answers = {
            "/v1/state": {
                "title": "Tone 1", "artist": "Smoke test", "playing": False, "duration": 60, "position_ms": 5000,
                "queue": SONGS, "index": 0, "handoff": handoff, "asks": [], "computer": "Smoke PC",
            },
            "/v1/library": {"playlists": [{"kind": "playlist", "id": "PLsmoke", "title": "Smoke list", "subtitle": "2 songs"}], "albums": []},
            "/v1/list": {"title": "Smoke list", "songs": SONGS, "owned": True, "entries": ["a", "b"]},
            "/v1/lyrics": {"lines": [], "synced": False},
            "/v1/outputs": {"outputs": [{"id": "", "name": "System default", "kind": "default"}], "current": ""},
        }
        self.say(json.dumps(answers.get(path, [])).encode())

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.say(b"{}")

    def say(self, body, code=200, kind="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *about):
        print(self.command, self.path, self.headers.get("X-Phone-Now"), file=sys.stderr, flush=True)


for i, song in enumerate(SONGS):
    made = f"/tmp/{song['id']}.m4a"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"sine=frequency={330 + 110 * i}:duration=60", "-c:a", "aac", "-movflags", "+faststart", made],
        check=True,
    )
    with open(made, "rb") as f:
        FILES[song["id"]] = f.read()
ThreadingHTTPServer(("127.0.0.1", 26541), Computer).serve_forever()
