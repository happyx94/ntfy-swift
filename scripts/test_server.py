#!/usr/bin/env python3
"""Local HTTP servers for LiveServerTests: redirects and a fake ntfy JSON stream.

Usage: test_server.py PORT_A PORT_B

Both ports answer /echo/<topic>/json with one message event whose body is the request headers as JSON.
On port A:
  /cross/<topic>/json       302 to port B (another origin)
  /cross-host/<topic>/json  302 to localhost on port B
  /same/<topic>/json        302 to /echo/... on A
  /sub/<topic>/json         302 to the relative "json2", which is /sub/<topic>/json2 (a server behind a path prefix)
  /stream/<case>/<topic>/json   fake subscription (live, drop, split, idle, auth, garbage)
PUT /upload/<topic> on either port answers with one message event whose body is JSON with the upload's size,
CRC-32 and the request headers. PUT /cross-upload/<topic> (307 to port B) and /same-upload/<topic> (307 on A)
redirect an upload.
POST, PATCH and DELETE on /cross-token/... (307 to port B) and /same-token/... (307 on A) redirect the access token
calls; anything else answers 404.
"""
import json
import socket
import sys
import threading
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT_A = int(sys.argv[1]) if len(sys.argv) > 1 else 8091
PORT_B = int(sys.argv[2]) if len(sys.argv) > 2 else 8092
connections = {}
lock = threading.Lock()


def event(id, kind, topic, **extra):
    e = {"id": id, "time": int(time.time()), "event": kind, "topic": topic}
    if kind.startswith("message"):
        e["expires"] = e["time"] + 3600
    e.update(extra)
    return (json.dumps(e) + "\n").encode()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        url = urlsplit(self.path)
        parts = url.path.strip("/").split("/")
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        rest = "/".join(parts[1:])
        if parts[0] == "cross":
            return self.redirect(f"http://127.0.0.1:{PORT_B}/echo/{rest}")
        if parts[0] == "cross-host":
            return self.redirect(f"http://localhost:{PORT_B}/echo/{rest}")
        if parts[0] == "same":
            return self.redirect(f"/echo/{rest}")
        if parts[0] == "sub" and len(parts) == 3 and parts[2] == "json":
            return self.redirect("json2")
        if parts[0] == "sub" and len(parts) == 3 and parts[2] == "json2":
            headers = {k.lower(): v for k, v in self.headers.items()}
            headers["x-path"] = url.path
            return self.send(200, event("echo", "message", parts[1], message=json.dumps(headers)))
        if parts[0] == "echo":
            headers = {k.lower(): v for k, v in self.headers.items()}
            headers["x-served-by"] = "a" if self.server.server_address[1] == PORT_A else "b"
            return self.send(200, event("echo", "message", parts[1], message=json.dumps(headers)))
        if parts[0] == "stream" and len(parts) == 4:
            return self.stream(parts[1], parts[2], query)
        self.send(404, b'{"code":40401,"http":404,"error":"page not found"}')

    def do_PUT(self):
        parts = urlsplit(self.path).path.strip("/").split("/")
        try:
            size, crc = self.read_body()
        except (ValueError, OSError):
            self.close_connection = True
            return self.send(400, b'{"code":40000,"http":400,"error":"bad request body"}')
        if len(parts) == 2 and parts[0] == "cross-upload":
            return self.redirect(f"http://127.0.0.1:{PORT_B}/upload/{parts[1]}", 307)
        if len(parts) == 2 and parts[0] == "same-upload":
            return self.redirect(f"/upload/{parts[1]}", 307)
        if len(parts) != 2 or parts[0] != "upload":
            return self.send(404, b'{"code":40401,"http":404,"error":"page not found"}')
        info = {"size": size, "crc32": crc, "headers": {k.lower(): v for k, v in self.headers.items()}}
        self.send(200, event("up1", "message", parts[1], message=json.dumps(info)))

    def token_redirect(self):
        parts = urlsplit(self.path).path.strip("/").split("/")
        try:
            self.read_body()
        except (ValueError, OSError):
            self.close_connection = True
            return self.send(400, b'{"code":40000,"http":400,"error":"bad request body"}')
        rest = "/".join(parts[1:])
        if parts[0] == "cross-token":
            return self.redirect(f"http://127.0.0.1:{PORT_B}/{rest}", 307)
        if parts[0] == "same-token":
            return self.redirect(f"/{rest}", 307)
        self.send(404, b'{"code":40401,"http":404,"error":"page not found"}')

    do_POST = token_redirect
    do_PATCH = token_redirect
    do_DELETE = token_redirect

    def read_body(self):
        """Reads the whole request body (Content-Length or chunked); returns its size and CRC-32."""
        crc, size = 0, 0

        def take(n):
            nonlocal crc, size
            while n:
                data = self.rfile.read(min(n, 65536))
                if not data:
                    raise ValueError("body cut short")
                crc = zlib.crc32(data, crc)
                size += len(data)
                n -= len(data)

        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            while True:
                n = int(self.rfile.readline().split(b";")[0].strip(), 16)
                if n == 0:
                    while self.rfile.readline() not in (b"\r\n", b"\n", b""):
                        pass
                    break
                take(n)
                self.rfile.readline()
        else:
            take(int(self.headers.get("Content-Length", "0")))
        return size, crc

    def stream(self, case, topic, query):
        with lock:
            n = connections.get(topic, 0) + 1
            connections[topic] = n
        if case == "auth":
            return self.send(401, b'{"code":40101,"http":401,"error":"unauthorized"}')
        if case == "garbage":
            return self.send(200, b"<html>captive portal</html>\n", "text/html")
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        if case == "live":
            # Small lines with pauses and no close: the client has to hand them over as they arrive.
            self.chunk(event("o1", "open", topic))
            time.sleep(0.3)
            self.chunk(event("k1", "keepalive", topic))
            time.sleep(0.3)
            self.chunk(event("m1", "message", topic, message="first"))
            self.hold(20)
        elif case == "drop":
            if n == 1:
                self.chunk(event("o1", "open", topic))
                self.chunk(event("m1", "message", topic, message="first"))
                self.chunk(b"")  # end of stream, the client reconnects
                return
            self.chunk(event(f"o{n}", "open", topic))
            if query.get("since") == "m1":
                self.chunk(event("m1", "message", topic, message="first"))  # a duplicate the client must skip
                self.chunk(event("m2", "message", topic, message="second"))
            else:
                self.chunk(event("bad", "message", topic, message="since=" + query.get("since", "")))
            self.hold(20)
        elif case == "idle":
            self.chunk(event("o1", "open", topic))
            for i in range(8):
                time.sleep(0.5)
                self.chunk(event(f"k{i}", "keepalive", topic))
            self.chunk(event("m1", "message", topic, message="after keepalives"))
            self.hold(5)
        elif case == "burst":
            self.chunk(event("o1", "open", topic))
            for i in range(50):
                self.chunk(event(f"m{i}", "message", topic, message=str(i)))
            self.chunk(b"")
        elif case == "split":
            # One event cut across chunks, the last one without a trailing newline.
            line = event("m1", "message", topic, message="split")
            self.chunk(line[:10])
            time.sleep(0.2)
            self.chunk(line[10:])
            self.chunk(event("m2", "message", topic, message="tail")[:-1])
            self.chunk(b"")

    def hold(self, seconds):
        end = time.time() + seconds
        try:
            while time.time() < end:
                time.sleep(0.5)
                self.chunk(b"\n")  # blank keepalive-style line; also notices a closed client
        except (BrokenPipeError, ConnectionResetError):
            pass

    def chunk(self, data):
        self.wfile.write(f"{len(data):x}\r\n".encode() + data + b"\r\n")
        self.wfile.flush()

    def send(self, status, body, ctype="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def redirect(self, location, status=302):
        self.send_response(status)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


class Server(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class V6Server(Server):
    address_family = socket.AF_INET6


servers = [Server(("127.0.0.1", PORT_A), Handler), Server(("127.0.0.1", PORT_B), Handler)]
try:
    servers.append(V6Server(("::1", PORT_B), Handler))  # localhost may resolve to ::1
except OSError:
    pass
for s in servers[1:]:
    threading.Thread(target=s.serve_forever, daemon=True).start()
servers[0].serve_forever()
