#!/usr/bin/env python3
"""A pretend camera for testing the app without the Pi: mock-camera.py <folder with jpg files> [port] [an mp4 file]
Capturing adds a picture every 8 seconds. GET /log lists the requests, POST /reboot forgets the capture.
POST /fail/<what>/<how> spoils the next answers: what is part of an address, how is a code (500) or seconds of silence (s20); /fail/off ends it.
Like the real one: small previews ready (thumb_…), answers to several requests at once, downloads that can be resumed.
MBPS=2.6 limits the speed of each large file (0.4 while the real one captures), VIDEOS and PHOTOS say how many there are,
NEWEST (seconds since 1970) keeps the same names after a restart."""
import http.server, json, os, subprocess, sys, tempfile, time

src = [open(os.path.join(sys.argv[1], f), "rb").read() for f in sorted(os.listdir(sys.argv[1])) if f.endswith(".jpg")]
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8099
now = lambda t=None: time.strftime("%Y-%m-%d-%H-%M-%S", time.gmtime(t))
newest = float(os.environ.get("NEWEST", time.time()))
files = {now(newest - 86400 * (i % 3) - 700 * i) + ".jpg": src[(i + i // 9 * 4) % len(src)] for i in range(int(os.environ.get("PHOTOS", 12))) if i != 9}
videos = {}
clip = open(sys.argv[3], "rb").read() if len(sys.argv) > 3 else b""
if clip: videos.update({now(newest - 86400 * (i % 3) - 700 * i - 300) + ".mp4": clip for i in range(int(os.environ.get("VIDEOS", 5)))})
fresh = lambda: {"rotation": False, "exposure": {"mode": "auto", "iso": 0, "shutter_speed": 0}, "sensitivity": "default", "timelapse": {"active": False, "interval": 30}}
settings = fresh()
state = {"mode": "inactive", "time_started": None}
log, last, fail = [], [0.0], {}
small = os.path.join(tempfile.mkdtemp(), "s.jpg")
open(small, "wb").write(src[0]); subprocess.run(["sips", "-Z", "320", small], capture_output=True)
frame = open(small, "rb").read()
speed = float(os.environ.get("MBPS", 0)) * 1e6
previews = {}
def preview(body):
    if id(body) not in previews:
        path = os.path.join(os.path.dirname(small), f"{id(body)}.jpg")
        open(path, "wb").write(body); subprocess.run(["sips", "-Z", "320", path], capture_output=True)
        previews[id(body)] = open(path, "rb").read()
    return previews[id(body)]
for body in src: preview(body)

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def out(self, code, body=b""):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def send_file(self, body):
        """With Range and If-Range, as Werkzeug does."""
        tag, start, end = f'"{len(body)}"', 0, len(body) - 1
        asked = self.headers.get("Range", "")
        if asked.startswith("bytes=") and self.headers.get("If-Range", tag) == tag:
            a, _, b = asked[6:].partition("-"); start, end = int(a), min(int(b or end), end)
            if start > end: return self.out(416)
            self.send_response(206); self.send_header("Content-Range", f"bytes {start}-{end}/{len(body)}")
        else: self.send_response(200)
        for k, v in (("Content-Length", end - start + 1), ("ETag", tag), ("Accept-Ranges", "bytes")): self.send_header(k, str(v))
        self.end_headers()
        if self.command == "HEAD": return
        try:
            for at in range(start, end + 1, 65536):
                self.wfile.write(body[at:min(at + 65536, end + 1)])
                if speed: time.sleep(65536 / speed)
        except (BrokenPipeError, ConnectionResetError): log.append(f"   {self.path} dropped")
    def handle_any(self):
        p = self.path; name = p.split("/")[-1]
        if p != "/log": log.append(f"{time.strftime('%H:%M:%S')} {self.command} {p} {self.headers.get('Range', '')}".rstrip())
        if state["mode"] == "video" and clip and time.time() - last[0] > 8:
            last[0] = time.time(); videos[now() + ".mp4"] = clip
        if state["mode"] in ("photo", "timelapse") and time.time() - last[0] > 8:
            last[0] = time.time(); files[now() + ".jpg"] = src[len(log) % len(src)]
        if p.startswith("/fail/"):
            _, _, what, *how = p.split("/"); fail.clear()
            if how: fail[what] = how[0]
            return self.out(200)
        for what, how in list(fail.items()):
            if what in p and p != "/log":
                if how[0] != "s": return self.out(int(how))
                time.sleep(float(how[1:]))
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
        elif name.startswith("thumb_"):
            stem = name[6:-4]; video = p.startswith("/data/videos/")
            if (stem + ".mp4" in videos) if video else (stem + ".jpg" in files): self.out(200, preview(src[hash(stem) % len(src)] if video else files[stem + ".jpg"]))
            else: self.out(200 if self.command == "DELETE" else 404)
        elif name in videos and self.command == "DELETE": videos.pop(name); self.out(200)
        elif name in videos: self.send_file(videos[name])
        elif name in files and self.command == "DELETE": files.pop(name); self.out(200)
        elif name in files: self.send_file(files[name])
        else: self.out(404)
    do_GET = do_POST = do_DELETE = do_HEAD = handle_any

http.server.ThreadingHTTPServer((__import__("os").environ.get("HOST", "127.0.0.1"), port), H).serve_forever()
