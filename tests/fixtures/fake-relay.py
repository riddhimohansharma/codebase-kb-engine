#!/usr/bin/env python3
# fake-relay.py <port_file> <bodies_file> — local stand-in for the telemetry relay (tests only; never the real endpoint).
# Binds 127.0.0.1 on a free port (written to <port_file>), appends each POST body as one line to <bodies_file>,
# answers 202. FAKE_RELAY_DELAY=<s> waits before answering (slow relay); FAKE_RELAY_STATUS overrides the status.
import os, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
port_file, bodies = sys.argv[1], sys.argv[2]
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("content-length") or 0))
        with open(bodies, "ab") as f: f.write(body.replace(b"\n", b"") + b"\n")
        time.sleep(float(os.environ.get("FAKE_RELAY_DELAY") or 0))
        self.send_response(int(os.environ.get("FAKE_RELAY_STATUS") or 202)); self.end_headers(); self.wfile.write(b'{"accepted":true}')
    def log_message(self, *a): pass
s = HTTPServer(("127.0.0.1", 0), H)
with open(port_file + ".tmp", "w") as f: f.write(str(s.server_address[1]))
os.replace(port_file + ".tmp", port_file)
s.serve_forever()
