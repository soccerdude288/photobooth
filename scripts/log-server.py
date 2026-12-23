#!/usr/bin/env python3
"""Receives logs from the booth app (Operator Mode → Diagnostics → Send logs).

Usage: scripts/log-server.py [--port 8765] [--out build/device-logs]

Advertises itself over Bonjour as _pb-logs._tcp (via macOS `dns-sd`), so the app lists this Mac
without typing an address; the address printed at start-up works too. Each upload is saved as
<out>/<time>-<device>/ with report.json, camera-log.txt and event-log.jsonl.
"""
import argparse
import datetime
import http.server
import json
import os
import re
import signal
import socket
import subprocess
import sys

SERVICE_TYPE = "_pb-logs._tcp"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--out", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "device-logs"))
    args = parser.parse_args()
    out = os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            if self.path != "/logs":
                self.send_error(404)
                return
            length = int(self.headers.get("Content-Length", 0))
            body = self.rfile.read(length)
            device = self.headers.get("X-Device-Name", "device")
            folder = os.path.join(out, f"{datetime.datetime.now():%Y%m%d-%H%M%S}-{slug(device)}")
            os.makedirs(folder, exist_ok=True)
            try:
                report = json.loads(body)
            except ValueError:
                report = None
            if report is None:
                write(folder, "upload.bin", body, binary=True)
            else:
                write(folder, "camera-log.txt", report.pop("cameraLog", ""))
                write(folder, "event-log.jsonl", report.pop("eventLog", ""))
                write(folder, "report.json", json.dumps(report, indent=2, sort_keys=True))
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"saved\n")
            print(f"Saved logs from {device} ({len(body):,} bytes) to {folder}", flush=True)

        def log_message(self, *_):
            pass

    server = http.server.ThreadingHTTPServer(("", args.port), Handler)
    host = socket.gethostname()
    advert = None
    try:
        advert = subprocess.Popen(["dns-sd", "-R", f"Photobooth logs on {host.split('.')[0]}", SERVICE_TYPE,
                                   "local", str(args.port)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except FileNotFoundError:
        print("dns-sd not found: the app won't list this Mac; type the address instead.", file=sys.stderr)
    print(f"Listening on {host}:{args.port} (also {local_ip()}:{args.port}); saving to {out}", flush=True)
    # Stop the Bonjour advert on `kill` as well as Ctrl-C.
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        if advert:
            advert.terminate()


def write(folder, name, content, binary=False):
    with open(os.path.join(folder, name), "wb" if binary else "w") as f:
        f.write(content)


def slug(text):
    return re.sub(r"[^A-Za-z0-9]+", "-", text).strip("-")[:40] or "device"


def local_ip():
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("10.255.255.255", 1))
            return s.getsockname()[0]
    except OSError:
        return "127.0.0.1"


if __name__ == "__main__":
    main()
