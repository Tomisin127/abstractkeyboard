#!/usr/bin/env python3
"""Lets the keyboard (running under Wine) type into native X11 / XWayland windows via xdotool.

Listens on 127.0.0.1 only, requires the per-session token, never logs text.
If a Wine window has the focus it answers "wine" and the keyboard types normally.
"""
import os
import re
import secrets
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

KEYS = {"{Enter}": "Return", "{Backspace}": "BackSpace", "{Tab}": "Tab", "{Escape}": "Escape",
        "{Left}": "Left", "{Right}": "Right", "{Up}": "Up", "{Down}": "Down",
        "{Delete}": "Delete", "{Home}": "Home", "{End}": "End"}
TOKEN = os.environ.get("ABSTRACT_X11_TOKEN") or secrets.token_hex(16)


def run(*cmd):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


def native_window():
    """Active window: its id if native, -1 if it is one of the keyboard's own, else 0."""
    wid = run("xdotool", "getactivewindow")
    if not wid.isdigit():
        return 0
    if run("xdotool", "getwindowname", wid).startswith("Abstract Keyboard"):
        return -1
    cls = run("xprop", "-id", wid, "WM_CLASS").lower()
    return 0 if '.exe"' in cls or '"wine"' in cls else int(wid)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *args):
        pass

    def reply(self, text, code=200):
        body = text.encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def allowed(self):
        if secrets.compare_digest(self.headers.get("X-Token", ""), TOKEN):
            return True
        self.reply("forbidden", 403)
        return False

    def do_GET(self):
        if self.allowed():
            self.reply(str(native_window()))

    def do_POST(self):
        if not self.allowed():
            return
        url = urlparse(self.path)
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode("utf-8", "replace")
        if url.path == "/activate":
            if body.isdigit():
                run("xdotool", "windowactivate", "--sync", body)
            return self.reply("ok")
        if url.path == "/focus":
            # Wine does not take X focus for its own dialogs; only ever focus the keyboard's windows
            if body.startswith("Abstract Keyboard - "):
                ids = run("xdotool", "search", "--sync", "--onlyvisible", "--name", "^" + re.escape(body) + "$").split()
                if ids:
                    run("xdotool", "windowfocus", "--sync", ids[-1])
            return self.reply("ok")
        if native_window() <= 0:
            return self.reply("wine")
        if url.path == "/type":
            back = min(int(parse_qs(url.query).get("back", ["0"])[0]), 500)
            if back > 0:
                run("xdotool", "key", "--clearmodifiers", "--delay", "4", *["BackSpace"] * back)
            if body:
                run("xdotool", "type", "--clearmodifiers", "--delay", "4", "--", body)
        elif url.path == "/key" and body in KEYS:
            run("xdotool", "key", "--clearmodifiers", KEYS[body])
        else:
            return self.reply("unknown", 404)
        self.reply("ok")


if __name__ == "__main__":
    server = HTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[1], "w") as f:
        f.write(str(server.server_port))
    parent = os.getppid()
    server.timeout = 2
    while os.getppid() == parent:       # exit together with run-wine.sh
        server.handle_request()
