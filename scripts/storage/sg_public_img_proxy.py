#!/usr/bin/env python3
"""
Minimal isolated read-only public image host proxy (for Cloudflare Tunnel ingress).

Listens strictly on 127.0.0.1:18100 (configurable via PM_PUBLIC_IMG_BIND / PM_PUBLIC_IMG_PORT)
and forwards ONLY:
  - GET /health -> local JSON health check
  - GET / HEAD / OPTIONS /i/<10-20 alphanumeric code>[.<ext>] -> PM_PUBLIC_IMG_ORIGIN

Every other path or HTTP method returns 404/405 without touching the origin, ensuring
zero admin/API endpoints are ever reachable through the public image CDN hostname.
"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
import urllib.error
import urllib.request

BIND_HOST = os.environ.get("PM_PUBLIC_IMG_BIND", "127.0.0.1").strip() or "127.0.0.1"
BIND_PORT = int(os.environ.get("PM_PUBLIC_IMG_PORT", "18100"))
ORIGIN_BASE = os.environ.get("PM_PUBLIC_IMG_ORIGIN", "http://127.0.0.1:8088").strip().rstrip("/")
UPSTREAM_TIMEOUT = float(os.environ.get("PM_PUBLIC_IMG_TIMEOUT", "35"))

PUBLIC_PATH_RE = re.compile(r"^/i/[a-zA-Z0-9]{10,20}(?:\.[a-z0-9]{2,6})?$")
FORWARD_RESP_HEADERS = (
    "Content-Type",
    "Content-Length",
    "Content-Range",
    "Accept-Ranges",
    "Cache-Control",
    "ETag",
    "Last-Modified",
    "Content-Disposition",
    "Access-Control-Allow-Origin",
    "Access-Control-Allow-Methods",
    "Cross-Origin-Resource-Policy",
    "X-Content-Type-Options",
)


class PublicImgProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        # Compact structured stdout log for journald
        print(f"[public-img-proxy] {self.address_string()} {fmt % args}", flush=True)

    def _send_json(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_OPTIONS(self):
        clean_path = self.path.split("?", 1)[0]
        if not PUBLIC_PATH_RE.match(clean_path):
            return self._send_json(404, {"error": "Not found"})
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
        self.send_header("Access-Control-Max-Age", "86400")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self):
        self._proxy_request(send_body=False)

    def do_GET(self):
        self._proxy_request(send_body=True)

    def _proxy_request(self, send_body=True):
        clean_path = self.path.split("?", 1)[0]
        if clean_path == "/health":
            return self._send_json(200, {"status": "ok", "service": "qubaobao-public-img-proxy"})
        if not PUBLIC_PATH_RE.match(clean_path):
            return self._send_json(404, {"error": "Not found"})

        target_url = f"{ORIGIN_BASE}{clean_path}"
        req_headers = {"User-Agent": "QuBaoBao-PublicImgProxy/1.0"}
        range_hdr = self.headers.get("Range")
        if range_hdr:
            req_headers["Range"] = range_hdr

        upstream_req = urllib.request.Request(
            target_url,
            method="GET" if send_body else "HEAD",
            headers=req_headers,
        )
        try:
            with urllib.request.urlopen(upstream_req, timeout=UPSTREAM_TIMEOUT) as resp:
                self._relay_response(resp.status, resp.headers, resp if send_body else None)
        except urllib.error.HTTPError as err:
            err_body = b""
            if send_body:
                try:
                    err_body = err.read(65536) or b""
                except Exception:
                    err_body = b""
            self._relay_buffered(err.code, err.headers, err_body, send_body)
        except Exception as exc:
            self._send_json(502, {"error": f"Origin unavailable: {type(exc).__name__}"})

    def _relay_buffered(self, status, headers, body_bytes, send_body):
        self.send_response(status)
        seen_lower = set()
        for hdr_name in FORWARD_RESP_HEADERS:
            if hdr_name.lower() == "content-length":
                continue
            val = headers.get(hdr_name)
            if val is not None:
                self.send_header(hdr_name, val)
                seen_lower.add(hdr_name.lower())
        if "content-type" not in seen_lower:
            self.send_header("Content-Type", "application/json; charset=utf-8")
        if "access-control-allow-origin" not in seen_lower:
            self.send_header("Access-Control-Allow-Origin", "*")
        if "x-content-type-options" not in seen_lower:
            self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Length", str(len(body_bytes)))
        self.end_headers()
        if send_body and body_bytes:
            try:
                self.wfile.write(body_bytes)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def _relay_response(self, status, headers, body_stream):
        self.send_response(status)
        seen_lower = set()
        for hdr_name in FORWARD_RESP_HEADERS:
            val = headers.get(hdr_name)
            if val is not None:
                self.send_header(hdr_name, val)
                seen_lower.add(hdr_name.lower())
        if "access-control-allow-origin" not in seen_lower:
            self.send_header("Access-Control-Allow-Origin", "*")
        if "x-content-type-options" not in seen_lower:
            self.send_header("X-Content-Type-Options", "nosniff")
        if body_stream is None and "content-length" not in seen_lower:
            self.send_header("Content-Length", "0")
        elif "content-length" not in seen_lower:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()

        if body_stream is None:
            return
        try:
            while True:
                chunk = body_stream.read(65536)
                if not chunk:
                    break
                self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass


def main():
    server = ThreadingHTTPServer((BIND_HOST, BIND_PORT), PublicImgProxyHandler)
    print(f"[public-img-proxy] listening on http://{BIND_HOST}:{BIND_PORT} -> {ORIGIN_BASE}/i/*", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
