#!/usr/bin/env python3
"""A pretend camera for testing the app without the Pi: mock-camera.py <folder with jpg files> [port] [an mp4 file]
Capturing adds a picture every 8 seconds. GET /log lists the requests, POST /reboot forgets the capture."""
import http.server, json, os, subprocess, sys, tempfile, time

src = [open(os.path.join(sys.argv[1], f), "rb").read() for f in sorted(os.listdir(sys.argv[1])) if f.endswith(".jpg")]
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8099
now = lambda t=None: time.strftime("%Y-%m-%d-%H-%M-%S", time.gmtime(t))
files = {now(time.time() - 86400 * (i % 3) - 700 * i) + ".jpg": src[(i + i // 9 * 4) % len(src)] for i in range(12) if i != 9}
videos = {}
clip = open(sys.argv[3], "rb").read() if len(sys.argv) > 3 else b""
if clip: videos.update({now(time.time() - 86400 * (i % 3) - 700 * i - 300) + ".mp4": clip for i in range(5)})
fresh = lambda: {"rotation": False, "exposure": {"mode": "auto", "iso": 0, "shutter_speed": 0}, "sensitivity": "default", "timelapse": {"active": False, "interval": 30}}
settings = fresh()
state = {"mode": "inactive", "time_started": None}
log, last = [], [0.0]
small = os.path.join(tempfile.mkdtemp(), "s.jpg")
open(small, "wb").write(src[0]); subprocess.run(["sips", "-Z", "320", small], capture_output=True)
frame = open(small, "rb").read()

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def out(self, code, body=b""):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def handle_any(self):
        p = self.path; name = p.split("/")[-1]
        if p != "/log": log.append(f"{time.strftime('%H:%M:%S')} {self.command} {p}")
        if state["mode"] == "video" and clip and time.time() - last[0] > 8:
            last[0] = time.time(); videos[now() + ".mp4"] = clip
        if state["mode"] in ("photo", "timelapse") and time.time() - last[0] > 8:
            last[0] = time.time(); files[now() + ".jpg"] = src[len(log) % len(src)]
        if p == "/log": self.out(200, "\n".join(log).encode())
        elif p == "/reboot": state.update(mode="inactive", time_started=None); settings.update(fresh()); self.out(200)
        elif p == "/api/settings":
            if self.command == "POST":
                sent = json.loads(self.rfile.read(int(self.headers["Content-Length"]))); sent["exposure"]["mode"]; settings.update(sent); log.append("   " + json.dumps(sent))
            self.out(200, json.dumps(settings).encode())
        elif p.startswith("/api/session/start/"): state.update(mode=name, time_started=time.time()); self.out(200, json.dumps(state).encode())
        elif p == "/api/session/stop": state.update(mode="inactive"); self.out(200, json.dumps(state).encode())
        elif p == "/api/session": self.out(200, json.dumps(state).encode())
        elif p == "/api/frame": self.out(200, b"--frame\r\nContent-Type: image/jpeg\r\n\r\n" + frame + b"\r\n")
        elif p == "/data/photos": self.out(200, json.dumps(list(files)).encode())
        elif p == "/data/videos": self.out(200, json.dumps(list(videos)).encode())
        elif name in videos and self.command == "DELETE": videos.pop(name); self.out(200)
        elif name in videos: self.out(200, videos[name])
        elif name in files and self.command == "DELETE": files.pop(name); self.out(200)
        elif name in files: self.out(200, files[name])
        else: self.out(404)
    do_GET = do_POST = do_DELETE = do_HEAD = handle_any

http.server.HTTPServer((__import__("os").environ.get("HOST", "127.0.0.1"), port), H).serve_forever()
