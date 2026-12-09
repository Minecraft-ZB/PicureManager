#!/usr/bin/env python3
"""
Isolated public image-host & standalone web uploader proxy (for Cloudflare Tunnel ingress).

Listens strictly on 127.0.0.1:18100 (configurable via PM_PUBLIC_IMG_BIND / PM_PUBLIC_IMG_PORT)
and forwards ONLY this exact minimal allowlist to PM_PUBLIC_IMG_ORIGIN:
  - GET /health                               -> local JSON health check
  - GET / or /upload                          -> origin GET /imagehost (standalone HTML uploader)
  - GET / HEAD / OPTIONS /i/<code>[.<ext>]    -> origin /i/... (CDN-cached public image delivery)
  - POST /api/imagehost/login|register|logout -> email-account session auth only
  - GET  /api/imagehost/me                    -> current email-account profile & quota
  - POST /api/imagehost/upload                -> authenticated image upload (<= 32 MiB)
  - POST /api/imagehost/thumb                 -> optional thumbnail upload (<= 2 MiB)
  - GET  /api/imagehost/shares                -> current user's own public links
  - DELETE /api/imagehost/shares/<code>       -> revoke current user's own public link

EVERY other path (/api/search, /api/libraries, /api/auth/*, /api/login, /login,
/media/*, /api/trash, /api/cold/*, /api/tagging/*, etc.) returns 404 directly at
the proxy without touching the origin, keeping private galleries and admin APIs isolated.
"""

import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
from urllib.parse import urlsplit

BIND_HOST = os.environ.get("PM_PUBLIC_IMG_BIND", "127.0.0.1").strip() or "127.0.0.1"
BIND_PORT = int(os.environ.get("PM_PUBLIC_IMG_PORT", "18100"))
ORIGIN_BASE = os.environ.get("PM_PUBLIC_IMG_ORIGIN", "http://127.0.0.1:8088").strip().rstrip("/")
UPSTREAM_TIMEOUT = float(os.environ.get("PM_PUBLIC_IMG_TIMEOUT", "45"))
MAX_UPLOAD_BODY = int(os.environ.get("PM_PUBLIC_IMG_MAX_UPLOAD", str(32 * 1024 * 1024)))
MAX_SMALL_BODY = 2 * 1024 * 1024

ORIGIN_PARSED = urlsplit(ORIGIN_BASE)
ORIGIN_SCHEME = ORIGIN_PARSED.scheme or "http"
ORIGIN_HOST = ORIGIN_PARSED.hostname or "127.0.0.1"
ORIGIN_PORT = ORIGIN_PARSED.port or (443 if ORIGIN_SCHEME == "https" else 80)

PUBLIC_IMG_RE = re.compile(r"^/i/[a-zA-Z0-9]{10,20}(?:\.[a-z0-9]{2,6})?$")
IH_SHARE_DEL_RE = re.compile(r"^/api/imagehost/shares/[a-zA-Z0-9]{10,20}$")

FORWARD_REQ_HEADERS = (
    "Cookie",
    "Authorization",
    "Content-Type",
    "Range",
    "X-Filename",
    "X-Mime-Type",
    "X-Width",
    "X-Height",
    "X-Expires-Days",
    "X-Forwarded-Proto",
)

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
    "X-Frame-Options",
)


class PublicImgProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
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

    def _resolve_route(self, method):
        parsed = urlsplit(self.path)
        clean_path = parsed.path or "/"
        query = f"?{parsed.query}" if parsed.query else ""

        if clean_path == "/health" and method in ("GET", "HEAD"):
            return ("health", None, 0, False)

        # Standalone web uploader HTML page at / or /upload (NEVER exposes origin /!)
        if clean_path in ("/", "/upload", "/upload/", "/imagehost", "/imagehost/") and method in ("GET", "HEAD"):
            return ("proxy", "/imagehost", 0, True)

        # Public CDN-cached image delivery
        if PUBLIC_IMG_RE.match(clean_path):
            if method == "OPTIONS":
                return ("options_img", None, 0, False)
            if method in ("GET", "HEAD"):
                return ("proxy", clean_path, 0, False)
            return ("method_not_allowed", None, 0, False)

        # Strict email-account standalone image-host API allowlist
        if clean_path in ("/api/imagehost/login", "/api/imagehost/register", "/api/imagehost/logout") and method == "POST":
            return ("proxy", clean_path, 65536, True)
        if clean_path == "/api/imagehost/me" and method == "GET":
            return ("proxy", clean_path, 0, True)
        if clean_path == "/api/imagehost/upload" and method == "POST":
            return ("proxy", clean_path + query, MAX_UPLOAD_BODY, True)
        if clean_path == "/api/imagehost/thumb" and method == "POST":
            return ("proxy", clean_path + query, MAX_SMALL_BODY, True)
        if clean_path == "/api/imagehost/shares" and method == "GET":
            return ("proxy", clean_path + query, 0, True)
        if IH_SHARE_DEL_RE.match(clean_path) and method == "DELETE":
            return ("proxy", clean_path, 0, True)

        return ("not_found", None, 0, False)

    def do_OPTIONS(self):
        self._dispatch("OPTIONS")

    def do_HEAD(self):
        self._dispatch("HEAD")

    def do_GET(self):
        self._dispatch("GET")

    def do_POST(self):
        self._dispatch("POST")

    def do_DELETE(self):
        self._dispatch("DELETE")

    def _dispatch(self, method):
        action, upstream_path, max_body, force_no_store = self._resolve_route(method)
        if action == "health":
            return self._send_json(200, {"status": "ok", "service": "qubaobao-public-img-proxy", "web_uploader": True})
        if action == "options_img":
            self.send_response(204)
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
            self.send_header("Access-Control-Max-Age", "86400")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if action == "method_not_allowed":
            return self._send_json(405, {"error": "Method not allowed"})
        if action != "proxy":
            return self._send_json(404, {"error": "Not found"})

        self._proxy_to_origin(method, upstream_path, max_body, force_no_store)

    def _proxy_to_origin(self, method, upstream_path, max_body, force_no_store):
        req_len = 0
        if method in ("POST", "PUT", "PATCH"):
            raw_len = self.headers.get("Content-Length")
            if raw_len is None:
                return self._send_json(411, {"error": "Content-Length required"})
            try:
                req_len = int(raw_len)
            except ValueError:
                return self._send_json(400, {"error": "Invalid Content-Length"})
            if req_len < 0 or req_len > max_body:
                return self._send_json(413, {"error": f"Payload too large (max {max_body} bytes)"})

        up_headers = {"User-Agent": "QuBaoBao-PublicImgProxy/2.0"}
        for name in FORWARD_REQ_HEADERS:
            val = self.headers.get(name)
            if val is not None:
                up_headers[name] = val
        if "X-Forwarded-Proto" not in up_headers:
            cf_vis = self.headers.get("CF-Visitor", "")
            if "https" in cf_vis.lower():
                up_headers["X-Forwarded-Proto"] = "https"
        if method in ("POST", "PUT", "PATCH"):
            up_headers["Content-Length"] = str(req_len)

        conn = None
        try:
            if ORIGIN_SCHEME == "https":
                conn = http.client.HTTPSConnection(ORIGIN_HOST, ORIGIN_PORT, timeout=UPSTREAM_TIMEOUT)
            else:
                conn = http.client.HTTPConnection(ORIGIN_HOST, ORIGIN_PORT, timeout=UPSTREAM_TIMEOUT)
            conn.putrequest(method, upstream_path)
            for k, v in up_headers.items():
                conn.putheader(k, v)
            conn.endheaders()

            if req_len > 0:
                remaining = req_len
                while remaining > 0:
                    chunk = self.rfile.read(min(65536, remaining))
                    if not chunk:
                        break
                    conn.send(chunk)
                    remaining -= len(chunk)

            resp = conn.getresponse()
            send_body = method != "HEAD"

            # Buffer small JSON/HTML/error responses so Content-Length is always exact over HTTP/1.1
            resp_cl = resp.getheader("Content-Length")
            is_chunked = (resp.getheader("Transfer-Encoding") or "").lower() == "chunked"
            should_buffer = force_no_store or resp.status >= 400 or (resp_cl is None and is_chunked)

            if should_buffer:
                body_bytes = resp.read() if send_body else b""
                self.send_response(resp.status)
                seen = set()
                for hdr_name in FORWARD_RESP_HEADERS:
                    if hdr_name.lower() == "content-length":
                        continue
                    val = resp.getheader(hdr_name)
                    if val is not None:
                        if force_no_store and hdr_name.lower() == "cache-control":
                            continue
                        self.send_header(hdr_name, val)
                        seen.add(hdr_name.lower())
                if force_no_store:
                    self.send_header("Cache-Control", "no-store")
                for sc in resp.headers.get_all("Set-Cookie") or []:
                    self.send_header("Set-Cookie", sc)
                if "x-content-type-options" not in seen:
                    self.send_header("X-Content-Type-Options", "nosniff")
                self.send_header("Content-Length", str(len(body_bytes)))
                self.end_headers()
                if send_body and body_bytes:
                    self.wfile.write(body_bytes)
            else:
                self.send_response(resp.status)
                seen = set()
                for hdr_name in FORWARD_RESP_HEADERS:
                    val = resp.getheader(hdr_name)
                    if val is not None:
                        self.send_header(hdr_name, val)
                        seen.add(hdr_name.lower())
                if "access-control-allow-origin" not in seen:
                    self.send_header("Access-Control-Allow-Origin", "*")
                if "x-content-type-options" not in seen:
                    self.send_header("X-Content-Type-Options", "nosniff")
                if not send_body and "content-length" not in seen:
                    self.send_header("Content-Length", "0")
                elif "content-length" not in seen:
                    self.send_header("Connection", "close")
                    self.close_connection = True
                self.end_headers()
                if send_body:
                    while True:
                        chunk = resp.read(65536)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as exc:
            self._send_json(502, {"error": f"Origin unavailable: {type(exc).__name__}"})
        finally:
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass


def main():
    server = ThreadingHTTPServer((BIND_HOST, BIND_PORT), PublicImgProxyHandler)
    print(
        f"[public-img-proxy] listening on http://{BIND_HOST}:{BIND_PORT} -> {ORIGIN_BASE} (/imagehost, /api/imagehost/*, /i/*)",
        flush=True,
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
