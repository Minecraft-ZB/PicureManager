#!/usr/bin/env python3
"""
V3 Stage-1B Cold Storage Archiver & On-Demand Google Drive Hydration Bridge (Singapore GCP).

Runs two zero-bloat cooperating loops in one process:
1. Archiver + Orphan GC background thread:
   - Polls Guangzhou GET /api/cold/status every --poll-sec (0 Google Drive calls when idle)
   - Claims pending blobs via POST /api/cold/claim, downloads from Guangzhou verifying SHA-256,
     uploads to `gdrive:qubaobao-blobs/<p2>/<sha256>.<ext>` via rclone, verifies remote Size,
     and acknowledges via POST /api/cold/ack (enabling Guangzhou 15GB LRU eviction safely)
   - Garbage-collects deleted orphan blobs listed by GET /api/cold/deletions
2. ThreadingHTTPServer (default 127.0.0.1:18099, reached from Guangzhou over encrypted SSH tunnel):
   - GET|HEAD /blob/<sha256>?key=<p2>/<sha256>.<ext> (requires X-API-Token)
   - Supports full 200 OK (for <=512MB hydration) AND HTTP 206 Partial Content Range streaming
     via `rclone cat --offset --count` (constant ~256KB RAM even for 12GB cold videos!)

Configuration via environment variables or --env-file (never hardcoded):
  PM_SERVER_URL        Guangzhou API base URL
  PM_COLD_TOKEN        Least-privilege token restricted to /api/cold/*
  PM_COLD_BRIDGE_TOKEN Auth token required on incoming /blob/* hydration requests
  PM_GDRIVE_REMOTE     default: gdrive:qubaobao-blobs
  PM_BRIDGE_HOST       default: 127.0.0.1
  PM_BRIDGE_PORT       default: 18099
  PM_COLD_POLL_SEC     default: 20
"""
import argparse
import hashlib
import hmac
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SAFE_SHA_RE = re.compile(r"^[0-9a-f]{64}$")
SAFE_KEY_RE = re.compile(r"^[0-9a-f]{2}/[0-9a-f]{64}\.[a-z0-9]{2,5}$")
SAFE_PACK_NAME_RE = re.compile(r"^[a-zA-Z0-9._-]{1,80}\.pack$")
RANGE_RE = re.compile(r"^bytes=(\d*)-(\d*)$")


class SamplesPackIndex:
    """Thread-safe, mtime-cached lookup for packed legacy originals (sha256 -> (pack_name, offset, length))."""

    def __init__(self, index_paths: list):
        self._paths = [Path(p) for p in index_paths if p]
        self._lock = threading.Lock()
        self._loaded_path = None
        self._loaded_mtime = -1.0
        self._entries = {}

    def _refresh_locked(self):
        chosen = None
        chosen_mtime = -1.0
        for p in self._paths:
            try:
                st = p.stat()
                if st.st_size > 0:
                    chosen = p
                    chosen_mtime = st.st_mtime
                    break
            except OSError:
                continue
        if chosen is None:
            return
        if chosen == self._loaded_path and chosen_mtime == self._loaded_mtime:
            return
        try:
            raw = json.loads(chosen.read_text(encoding="utf-8"))
            entries_raw = raw.get("entries") if isinstance(raw, dict) else None
            parsed = {}
            if isinstance(entries_raw, dict):
                for sha, rec in entries_raw.items():
                    s = str(sha).strip().lower()
                    if not SAFE_SHA_RE.match(s):
                        continue
                    if isinstance(rec, list) and len(rec) >= 3:
                        pack_name, off, size = str(rec[0]).strip(), int(rec[1]), int(rec[2])
                    elif isinstance(rec, dict):
                        pack_name = str(rec.get("pack", "")).strip()
                        off = int(rec.get("offset", -1))
                        size = int(rec.get("size", 0))
                    else:
                        continue
                    if SAFE_PACK_NAME_RE.match(pack_name) and off >= 0 and size > 0:
                        parsed[s] = (pack_name, off, size)
            self._entries = parsed
            self._loaded_path = chosen
            self._loaded_mtime = chosen_mtime
            print(f"[cold-bridge] loaded samples pack index: {len(parsed)} entries from {chosen}", flush=True)
        except Exception as exc:
            print(f"[cold-bridge] pack index load warning ({chosen}): {exc}", flush=True)

    def lookup(self, sha: str):
        with self._lock:
            self._refresh_locked()
            return self._entries.get(sha)

    def count(self) -> int:
        with self._lock:
            self._refresh_locked()
            return len(self._entries)


def is_safe_rel_path(raw: str) -> bool:
    s = str(raw or "").replace("\\", "/").strip()
    if not s or s.startswith("/") or "\x00" in s:
        return False
    parts = s.split("/")
    return all(p not in ("", ".", "..") for p in parts)


class PrivateRelIndex:
    """Thread-safe, mtime-cached lookup for legacy private family originals (sha256 -> (rel_path, size))."""

    def __init__(self, index_paths: list):
        self._paths = [Path(p) for p in index_paths if p]
        self._lock = threading.Lock()
        self._loaded_path = None
        self._loaded_mtime = -1.0
        self._entries = {}

    def _refresh_locked(self):
        chosen = None
        chosen_mtime = -1.0
        for p in self._paths:
            try:
                st = p.stat()
                if st.st_size > 0:
                    chosen = p
                    chosen_mtime = st.st_mtime
                    break
            except OSError:
                continue
        if chosen is None:
            return
        if chosen == self._loaded_path and chosen_mtime == self._loaded_mtime:
            return
        try:
            raw = json.loads(chosen.read_text(encoding="utf-8"))
            entries_raw = raw.get("entries") if isinstance(raw, dict) else None
            parsed = {}
            if isinstance(entries_raw, dict):
                for sha, rec in entries_raw.items():
                    s = str(sha).strip().lower()
                    if not SAFE_SHA_RE.match(s):
                        continue
                    if isinstance(rec, list) and len(rec) >= 1:
                        rel = str(rec[0]).replace("\\", "/").strip()
                        size = int(rec[1]) if len(rec) >= 2 else 0
                    elif isinstance(rec, dict):
                        rel = str(rec.get("rel_path", "")).replace("\\", "/").strip()
                        size = int(rec.get("size", 0))
                    else:
                        continue
                    if is_safe_rel_path(rel):
                        parsed[s] = (rel, max(0, size))
            self._entries = parsed
            self._loaded_path = chosen
            self._loaded_mtime = chosen_mtime
            print(f"[cold-bridge] loaded private index: {len(parsed)} entries from {chosen}", flush=True)
        except Exception as exc:
            print(f"[cold-bridge] private index load warning ({chosen}): {exc}", flush=True)

    def lookup(self, sha: str):
        with self._lock:
            self._refresh_locked()
            return self._entries.get(sha)

    def count(self) -> int:
        with self._lock:
            self._refresh_locked()
            return len(self._entries)


def load_env_file(env_path: Path):
    if not env_path.exists():
        return
    for raw in env_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        if k and k not in os.environ:
            os.environ[k] = v


def http_json(url: str, token: str, method: str = "GET", payload=None, timeout: int = 30):
    headers = {"X-API-Token": token, "User-Agent": "qbb-cold-bridge/1.0"}
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def rclone_base_cmd() -> list:
    bind_addr = os.environ.get("PM_RCLONE_BIND", "0.0.0.0").strip()
    cmd = ["rclone", "--drive-pacer-min-sleep", "50ms"]
    if bind_addr:
        cmd.extend(["--bind", bind_addr])
    return cmd


def rclone_stat(remote: str, key: str):
    """Returns dict {Size, Name, ...} if remote file exists, else None."""
    target = f"{remote.rstrip('/')}/{key}"
    proc = subprocess.run(
        rclone_base_cmd() + ["lsjson", "--files-only", "--retries", "3", target],
        capture_output=True,
        text=True,
        timeout=90,
    )
    if proc.returncode != 0:
        return None
    try:
        arr = json.loads(proc.stdout or "[]")
        if isinstance(arr, list) and len(arr) > 0:
            return arr[0]
    except Exception:
        pass
    return None


def _load_web_tagger_module():
    """Lazy-imports sg_web_tagger from sibling directory or PM_WEB_TAGGER_DIR for free Gemini Web text queries."""
    cand_dirs = [
        os.environ.get("PM_WEB_TAGGER_DIR", "").strip(),
        "/opt/apps/picturemanager/web_tagger",
        str(Path(__file__).resolve().parent.parent / "tagger"),
    ]
    for d in cand_dirs:
        if not d:
            continue
        p = Path(d) / "sg_web_tagger.py"
        if p.is_file():
            if d not in sys.path:
                sys.path.insert(0, d)
            import sg_web_tagger  # type: ignore
            return sg_web_tagger
    raise RuntimeError("sg_web_tagger.py not found on Singapore host")


def run_gemini_web_text_query(
    prompt: str = "",
    probe_only: bool = False,
    fresh_chat: bool = True,
    timeout_sec: int = 75,
    preferred_models: list = None,
) -> dict:
    """Runs a text-only prompt (or fast login probe) via loopback Gemini Web CDP under the shared exclusive lock."""
    wt = _load_web_tagger_module()
    cdp_host = os.environ.get("PM_CDP_HOST", "127.0.0.1").strip() or "127.0.0.1"
    cdp_port = int(os.environ.get("PM_CDP_PORT", "9222") or "9222")
    default_models = [
        m.strip()
        for m in os.environ.get("PM_AI_WEB_MODELS", "快速,Fast,2.5 Flash,Flash").split(",")
        if m.strip()
    ]
    models = preferred_models if isinstance(preferred_models, list) and preferred_models else default_models
    t0 = time.time()
    cdp = wt.GeminiWebCdpSession(cdp_host, cdp_port)
    try:
        with wt.cdp_exclusive_lock():
            cdp.connect(ensure_gemini_tab=True)
            if probe_only:
                p = cdp.probe()
                needs_human = str(p.get("needs_human") or "").strip()
                logged_in = bool(p.get("loggedIn")) and not needs_human
                return {
                    "ok": logged_in,
                    "probe_only": True,
                    "logged_in": logged_in,
                    "model": str(p.get("modelText") or "Gemini Web"),
                    "needs_human": needs_human,
                    "latency_ms": int((time.time() - t0) * 1000),
                }

            clean_prompt = str(prompt or "").strip()
            if not clean_prompt:
                raise ValueError("prompt is required")
            if fresh_chat:
                cdp.open_fresh_chat(preferred_models=models)
            else:
                p = cdp.probe()
                if p.get("needs_human"):
                    raise wt.NeedsHumanError(p["needs_human"])
                if not p.get("loggedIn"):
                    cdp.open_fresh_chat(preferred_models=models)
                elif models:
                    cdp.ensure_web_model(models)
            p_now = cdp.probe()
            model_label = str(p_now.get("modelText") or "Gemini Web")
            reply = cdp.send_prompt_and_wait(clean_prompt, timeout_sec=max(15, min(120, int(timeout_sec))))
            return {
                "ok": True,
                "text": reply,
                "model": model_label,
                "latency_ms": int((time.time() - t0) * 1000),
            }
    finally:
        try:
            cdp.close()
        except Exception:
            pass


def make_bridge_handler(remote: str, bridge_token: str, pack_index=None, private_index=None, ai_text_fn=None):
    if pack_index is None:
        default_idx_paths = [
            os.environ.get("PM_SAMPLES_PACK_INDEX", "/opt/apps/picturemanager/cold_bridge/samples_pack_index.json").strip(),
            str(Path(os.environ.get("PM_GDRIVE_SAMPLES_MOUNT_DIR", "/mnt/gdrive/qubaobao-samples").strip()) / "packs" / "samples_pack_index.json"),
        ]
        pack_index = SamplesPackIndex(default_idx_paths)
    if private_index is None:
        default_priv_paths = [
            os.environ.get("PM_PRIVATE_REL_INDEX", "/opt/apps/picturemanager/cold_bridge/private_rel_index.json").strip(),
        ]
        private_index = PrivateRelIndex(default_priv_paths)
    run_ai_text = ai_text_fn or run_gemini_web_text_query

    class BridgeHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            print(f"[cold-http] {self.address_string()} {fmt % args}", flush=True)

        def _check_auth(self) -> bool:
            got = (self.headers.get("X-API-Token") or "").strip()
            if not got:
                auth = (self.headers.get("Authorization") or "").strip()
                if auth.startswith("Bearer "):
                    got = auth[7:].strip()
            if not bridge_token or not hmac.compare_digest(got, bridge_token):
                body = b'{"error":"forbidden"}'
                self.send_response(403)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(body)
                return False
            return True

        def _send_json(self, status: int, obj: dict):
            body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def do_POST(self):
            parsed = urllib.parse.urlparse(self.path)
            if not self._check_auth():
                return
            if parsed.path != "/ai/text":
                self._send_json(404, {"ok": False, "error": "Not found"})
                return
            try:
                clen = int(self.headers.get("Content-Length") or "0")
            except ValueError:
                clen = 0
            if clen < 0 or clen > 128 * 1024:
                self._send_json(413, {"ok": False, "error": "Prompt body too large"})
                return
            raw = self.rfile.read(clen) if clen > 0 else b"{}"
            try:
                body = json.loads(raw.decode("utf-8") or "{}")
            except Exception:
                self._send_json(400, {"ok": False, "error": "Invalid JSON body"})
                return

            probe_only = bool(body.get("probe_only"))
            prompt = str(body.get("prompt") or "")
            fresh_chat = body.get("fresh_chat", True) is not False
            timeout_sec = int(body.get("timeout_sec") or 75)
            preferred_models = body.get("preferred_models") if isinstance(body.get("preferred_models"), list) else None
            if not probe_only and (not prompt.strip() or len(prompt) > 36000):
                self._send_json(400, {"ok": False, "error": "prompt must be 1..36000 chars"})
                return

            try:
                res = run_ai_text(
                    prompt=prompt,
                    probe_only=probe_only,
                    fresh_chat=fresh_chat,
                    timeout_sec=timeout_sec,
                    preferred_models=preferred_models,
                )
                self._send_json(200, res)
            except Exception as exc:
                cls_name = exc.__class__.__name__
                is_human = cls_name == "NeedsHumanError"
                status = 503 if cls_name in ("NeedsHumanError", "CdpUnavailableError", "TimeoutError") else 500
                self._send_json(
                    status,
                    {
                        "ok": False,
                        "error": str(exc)[:260],
                        "needs_human": is_human,
                    },
                )

        def do_HEAD(self):
            self._handle_get(head_only=True)

        def do_GET(self):
            self._handle_get(head_only=False)

        def _handle_get(self, head_only: bool):
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/health":
                body = json.dumps(
                    {
                        "ok": True,
                        "remote": remote,
                        "samples_pack_entries": pack_index.count(),
                        "private_index_entries": private_index.count(),
                    }
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                if not head_only:
                    self.wfile.write(body)
                return

            if not self._check_auth():
                return

            m = re.match(r"^/blob/([0-9a-f]{64})$", parsed.path, re.IGNORECASE)
            if not m:
                self.send_error(404, "Not found")
                return
            sha = m.group(1).lower()
            qs = urllib.parse.parse_qs(parsed.query)
            key = (qs.get("key") or [""])[0].strip().lower()
            bucket = (qs.get("bucket") or ["blobs"])[0].strip().lower()
            if not SAFE_KEY_RE.match(key) or not key.startswith(f"{sha[:2]}/{sha}."):
                self.send_error(400, "Invalid key")
                return

            if bucket == "blobs":
                target_remote = remote
                mount_root = os.environ.get("PM_GDRIVE_MOUNT_DIR", "/mnt/gdrive/qubaobao-blobs").strip()
            elif bucket == "samples":
                target_remote = os.environ.get("PM_GDRIVE_SAMPLES_REMOTE", "gdrive:qubaobao-samples").strip()
                mount_root = os.environ.get("PM_GDRIVE_SAMPLES_MOUNT_DIR", "/mnt/gdrive/qubaobao-samples").strip()
            elif bucket == "private":
                target_remote = os.environ.get("PM_GDRIVE_PRIVATE_REMOTE", "gdrive:qubaobao-private").strip()
                mount_root = os.environ.get("PM_GDRIVE_PRIVATE_MOUNT_DIR", "/mnt/gdrive/qubaobao-private").strip()
            else:
                self.send_error(400, "Invalid bucket")
                return

            # Packed samples fast-path: O(1) in-memory offset lookup -> single byte-range read from ~500MB pack
            mount_file = None
            remote_rel_key = key
            base_offset = 0
            total_size = 0
            pack_hit = pack_index.lookup(sha) if bucket == "samples" else None
            priv_hit = private_index.lookup(sha) if bucket == "private" else None

            if bucket == "private":
                if priv_hit is None:
                    self.send_error(404, "Private original not indexed")
                    return
                priv_rel, _ = priv_hit
                remote_rel_key = priv_rel
                if mount_root:
                    root_resolved = Path(mount_root).resolve()
                    cand = (Path(mount_root) / remote_rel_key).resolve()
                    try:
                        cand.relative_to(root_resolved)
                        st_f = cand.stat()
                        if st_f.st_size > 0:
                            mount_file = cand
                            total_size = int(st_f.st_size)
                    except (OSError, ValueError):
                        mount_file = None
                if mount_file is None:
                    meta = rclone_stat(target_remote, remote_rel_key)
                    if not meta:
                        self.send_error(404, "Private original not found in Google Drive")
                        return
                    total_size = int(meta.get("Size", 0))
                    if total_size <= 0:
                        self.send_error(404, "Empty remote private blob")
                        return
            elif pack_hit is not None:
                pack_name, p_offset, p_size = pack_hit
                remote_rel_key = f"packs/{pack_name}"
                base_offset = p_offset
                total_size = p_size
                if mount_root:
                    cand = Path(mount_root) / remote_rel_key
                    try:
                        st_f = cand.stat()
                        if st_f.st_size >= base_offset + total_size:
                            mount_file = cand
                    except OSError:
                        mount_file = None
                if mount_file is None:
                    meta = rclone_stat(target_remote, remote_rel_key)
                    if not meta or int(meta.get("Size", 0)) < base_offset + total_size:
                        self.send_error(404, "Packed sample not found in Google Drive")
                        return
            else:
                # Loose blob path: serve from FUSE mount if present, else stat + rclone cat
                if mount_root:
                    cand = Path(mount_root) / remote_rel_key
                    try:
                        st_f = cand.stat()
                        if st_f.st_size > 0:
                            mount_file = cand
                            total_size = int(st_f.st_size)
                    except OSError:
                        mount_file = None

                if mount_file is None:
                    meta = rclone_stat(target_remote, remote_rel_key)
                    if not meta:
                        self.send_error(404, "Blob not found in Google Drive")
                        return
                    total_size = int(meta.get("Size", 0))
                    if total_size <= 0:
                        self.send_error(404, "Empty remote blob")
                        return

            range_hdr = (self.headers.get("Range") or "").strip()
            start = 0
            end = total_size - 1
            is_partial = False
            if range_hdr:
                rm = RANGE_RE.match(range_hdr)
                if rm:
                    s_raw, e_raw = rm.group(1), rm.group(2)
                    if not s_raw and e_raw:
                        suffix = int(e_raw)
                        start = max(0, total_size - suffix)
                        end = total_size - 1
                    else:
                        start = int(s_raw) if s_raw else 0
                        end = int(e_raw) if e_raw else total_size - 1
                    if start > end or start >= total_size:
                        self.send_response(416)
                        self.send_header("Content-Range", f"bytes */{total_size}")
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                    end = min(end, total_size - 1)
                    is_partial = True

            length = end - start + 1
            actual_offset = base_offset + start
            self.send_response(206 if is_partial else 200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(length))
            if is_partial:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total_size}")
            self.end_headers()
            if head_only:
                return

            if mount_file is not None:
                wrote_any = False
                try:
                    with open(mount_file, "rb") as fp:
                        fp.seek(actual_offset)
                        rem = length
                        while rem > 0:
                            chunk = fp.read(min(256 * 1024, rem))
                            if not chunk:
                                break
                            self.wfile.write(chunk)
                            wrote_any = True
                            rem -= len(chunk)
                    self.wfile.flush()
                    if rem == 0:
                        return
                except (BrokenPipeError, ConnectionResetError):
                    return
                except OSError:
                    if wrote_any:
                        return
                    # Fall through to rclone cat if FUSE failed before any bytes were sent

            target = f"{target_remote.rstrip('/')}/{remote_rel_key}"
            cmd = rclone_base_cmd() + ["cat", "--offset", str(actual_offset), "--count", str(length), target]
            proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                assert proc.stdout is not None
                while True:
                    chunk = proc.stdout.read(256 * 1024)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                proc.terminate()
            finally:
                try:
                    proc.wait(timeout=10)
                except Exception:
                    proc.kill()

    return BridgeHandler


def download_and_verify_from_gz(server_url: str, cold_token: str, item: dict, stage_dir: Path) -> Path:
    sha = item["sha256"].lower()
    expected_size = int(item.get("size_bytes", 0))
    dl_url = f"{server_url.rstrip('/')}{item['download_url']}"
    tmp_path = stage_dir / f"{sha}.{item.get('ext', 'bin')}.part"

    req = urllib.request.Request(dl_url, headers={"X-API-Token": cold_token, "User-Agent": "qbb-cold-bridge/1.0"})
    h = hashlib.sha256()
    got_bytes = 0
    with urllib.request.urlopen(req, timeout=180) as resp, open(tmp_path, "wb") as out:
        while True:
            buf = resp.read(256 * 1024)
            if not buf:
                break
            h.update(buf)
            out.write(buf)
            got_bytes += len(buf)

    got_sha = h.hexdigest()
    if got_sha != sha:
        tmp_path.unlink(missing_ok=True)
        raise RuntimeError(f"SHA-256 mismatch downloading {sha}: got {got_sha}")
    if expected_size > 0 and got_bytes != expected_size:
        tmp_path.unlink(missing_ok=True)
        raise RuntimeError(f"Size mismatch downloading {sha}: expected {expected_size}, got {got_bytes}")
    return tmp_path


def run_archiver_once(server_url: str, cold_token: str, remote: str, worker_id: str, batch_size: int):
    st = http_json(f"{server_url.rstrip('/')}/api/cold/status", cold_token)
    pending = int(st.get("pending_archive_count", 0))
    del_pending = int(st.get("delete_pending_count", 0))

    if pending > 0:
        claimed_resp = http_json(
            f"{server_url.rstrip('/')}/api/cold/claim",
            cold_token,
            method="POST",
            payload={"limit": batch_size, "worker_id": worker_id},
        )
        items = claimed_resp.get("items") or []
        if items:
            print(f"[cold-archiver] claimed {len(items)} blob(s) to archive -> {remote}", flush=True)
            stage_dir = Path(tempfile.mkdtemp(prefix="qbb_cold_"))
            try:
                for it in items:
                    sha = it["sha256"].lower()
                    cold_key = it["cold_key"]
                    size_bytes = int(it.get("size_bytes", 0))
                    try:
                        # Single rclone copyto call per blob (3x fewer Google Drive API calls!).
                        # rclone copyto natively skips identical existing files AND verifies Drive MD5+Size before exit 0.
                        local_f = download_and_verify_from_gz(server_url, cold_token, it, stage_dir)
                        target = f"{remote.rstrip('/')}/{cold_key}"
                        up = subprocess.run(
                            rclone_base_cmd() + ["copyto", str(local_f), target, "--no-traverse", "--retries", "5"],
                            capture_output=True,
                            text=True,
                            timeout=1800,
                        )
                        local_f.unlink(missing_ok=True)
                        if up.returncode != 0:
                            raise RuntimeError(f"rclone copyto failed: {up.stderr.strip()[:200]}")

                        ack = http_json(
                            f"{server_url.rstrip('/')}/api/cold/ack",
                            cold_token,
                            method="POST",
                            payload={
                                "sha256": sha,
                                "status": "archived",
                                "cold_key": cold_key,
                                "verified_sha256": sha,
                            },
                        )
                        print(
                            f"[cold-archiver] archived {sha[:12]} ({size_bytes}B) -> pruned={ack.get('pruned', 0)}",
                            flush=True,
                        )
                    except Exception as exc:
                        print(f"[cold-archiver] ERROR archiving {sha[:12]}: {exc}", flush=True)
                        try:
                            http_json(
                                f"{server_url.rstrip('/')}/api/cold/ack",
                                cold_token,
                                method="POST",
                                payload={"sha256": sha, "status": "failed", "error": str(exc)[:200]},
                            )
                        except Exception:
                            pass
            finally:
                shutil.rmtree(stage_dir, ignore_errors=True)

    if del_pending > 0:
        dels = http_json(f"{server_url.rstrip('/')}/api/cold/deletions", cold_token).get("items") or []
        acked = []
        for d in dels:
            key = d.get("cold_key", "")
            sha = d.get("sha256", "")
            if SAFE_KEY_RE.match(key):
                proc = subprocess.run(
                    rclone_base_cmd() + ["deletefile", f"{remote.rstrip('/')}/{key}", "--retries", "3"],
                    capture_output=True,
                    text=True,
                    timeout=120,
                )
                if proc.returncode == 0 or "not found" in (proc.stderr or "").lower():
                    acked.append(sha)
        if acked:
            http_json(
                f"{server_url.rstrip('/')}/api/cold/deletions/ack",
                cold_token,
                method="POST",
                payload={"sha256s": acked},
            )
            print(f"[cold-archiver] GC deleted {len(acked)} orphan blob(s) from {remote}", flush=True)


def run_gz_backup_once(server_url: str, cold_token: str, backup_remote: str, keep_count: int = 30) -> str:
    """Download online SQLite+JSON snapshot from Guangzhou, verify SQLite integrity, upload to Google Drive, prune old."""
    dl_url = f"{server_url.rstrip('/')}/api/cold/backup"
    req = urllib.request.Request(dl_url, headers={"X-API-Token": cold_token, "User-Agent": "qbb-cold-bridge/1.0"})
    stage_dir = Path(tempfile.mkdtemp(prefix="pm_gz_bak_"))
    try:
        stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
        fname = f"txgz-backup-{stamp}.tar.gz"
        local_tar = stage_dir / fname
        h = hashlib.sha256()
        with urllib.request.urlopen(req, timeout=180) as resp, open(local_tar, "wb") as out:
            expected_sha = (resp.headers.get("X-Backup-Sha256") or "").strip().lower()
            while True:
                buf = resp.read(256 * 1024)
                if not buf:
                    break
                h.update(buf)
                out.write(buf)
        got_sha = h.hexdigest()
        if expected_sha and got_sha != expected_sha:
            raise RuntimeError(f"Backup SHA-256 mismatch: expected={expected_sha[:12]} got={got_sha[:12]}")

        # Verify tar.gz contains a healthy SQLite database before archiving to Google Drive
        extract_dir = stage_dir / "verify"
        extract_dir.mkdir(parents=True, exist_ok=True)
        with tarfile.open(local_tar, "r:gz") as tf:
            names = tf.getnames()
            if "metadata.sqlite" not in names:
                raise RuntimeError("Backup archive missing metadata.sqlite")
            tf.extract("metadata.sqlite", path=extract_dir)
        sqlite_path = extract_dir / "metadata.sqlite"
        conn = sqlite3.connect(str(sqlite_path))
        try:
            row = conn.execute("PRAGMA integrity_check;").fetchone()
            if not row or str(row[0]).lower() != "ok":
                raise RuntimeError(f"SQLite integrity_check failed: {row}")
        finally:
            conn.close()

        target = f"{backup_remote.rstrip('/')}/{fname}"
        up = subprocess.run(
            rclone_base_cmd() + ["copyto", str(local_tar), target, "--no-traverse", "--retries", "5"],
            capture_output=True,
            text=True,
            timeout=300,
        )
        if up.returncode != 0:
            raise RuntimeError(f"rclone copyto backup failed: {up.stderr.strip()[:200]}")

        size_bytes = local_tar.stat().st_size
        print(f"[cold-backup] OK uploaded {fname} ({size_bytes} B, sha256={got_sha[:12]}) -> {backup_remote}", flush=True)

        # Prune oldest backups beyond keep_count
        if keep_count > 0:
            ls_proc = subprocess.run(
                rclone_base_cmd() + ["lsjson", "--files-only", backup_remote],
                capture_output=True,
                text=True,
                timeout=90,
            )
            if ls_proc.returncode == 0:
                arr = json.loads(ls_proc.stdout or "[]")
                baks = sorted(
                    [f["Name"] for f in arr if isinstance(f, dict) and str(f.get("Name", "")).startswith("txgz-backup-")],
                    reverse=True,
                )
                for old_name in baks[keep_count:]:
                    subprocess.run(
                        rclone_base_cmd() + ["deletefile", f"{backup_remote.rstrip('/')}/{old_name}"],
                        capture_output=True,
                        text=True,
                        timeout=60,
                    )
                    print(f"[cold-backup] pruned old backup: {old_name}", flush=True)
        return fname
    finally:
        shutil.rmtree(stage_dir, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description="PictureManager V3 Google Drive Cold Bridge & Archiver")
    ap.add_argument("--env-file", default="")
    ap.add_argument("--once", action="store_true", help="Run one archive+GC cycle and exit")
    ap.add_argument("--backup-now", action="store_true", help="Run one verified Guangzhou SQLite backup to Drive and exit")
    args = ap.parse_args()

    if args.env_file:
        load_env_file(Path(args.env_file))

    server_url = os.environ.get("PM_SERVER_URL", "").strip()
    cold_token = os.environ.get("PM_COLD_TOKEN", "").strip()
    bridge_token = os.environ.get("PM_COLD_BRIDGE_TOKEN", cold_token).strip()
    remote = os.environ.get("PM_GDRIVE_REMOTE", "gdrive:qubaobao-blobs").strip()
    backup_remote = os.environ.get("PM_GDRIVE_BACKUP_REMOTE", "gdrive:qubaobao-backups").strip()
    backup_interval_sec = max(3600, int(float(os.environ.get("PM_BACKUP_INTERVAL_HOURS", "24")) * 3600))
    backup_keep_count = max(3, int(os.environ.get("PM_BACKUP_KEEP_COUNT", "30")))
    host = os.environ.get("PM_BRIDGE_HOST", "127.0.0.1").strip()
    port = int(os.environ.get("PM_BRIDGE_PORT", "18099"))
    poll_sec = max(5, int(os.environ.get("PM_COLD_POLL_SEC", "20")))
    batch_size = max(1, min(16, int(os.environ.get("PM_COLD_BATCH_SIZE", "4"))))
    worker_id = os.environ.get("PM_COLD_WORKER_ID", "sg-gdrive-bridge").strip()

    if not server_url or not cold_token:
        print("FATAL: PM_SERVER_URL and PM_COLD_TOKEN must be set", file=sys.stderr)
        sys.exit(1)

    if args.backup_now:
        run_gz_backup_once(server_url, cold_token, backup_remote, keep_count=backup_keep_count)
        return

    if args.once:
        run_archiver_once(server_url, cold_token, remote, worker_id, batch_size)
        return

    backup_stamp_file = Path(
        os.environ.get("PM_BACKUP_STAMP_FILE", "/opt/apps/picturemanager/cold_bridge/.last_gz_backup_ts")
    )

    def should_run_scheduled_backup() -> bool:
        try:
            if backup_stamp_file.exists():
                last_ts = float(backup_stamp_file.read_text(encoding="utf-8").strip() or "0")
                return (time.time() - last_ts) >= backup_interval_sec
        except Exception:
            pass
        return True

    def archiver_loop():
        last_backup_attempt = 0.0
        while True:
            try:
                run_archiver_once(server_url, cold_token, remote, worker_id, batch_size)
            except Exception as exc:
                print(f"[cold-archiver] poll warning: {exc}", flush=True)
            try:
                if should_run_scheduled_backup() and (time.time() - last_backup_attempt >= 300):
                    last_backup_attempt = time.time()
                    run_gz_backup_once(server_url, cold_token, backup_remote, keep_count=backup_keep_count)
                    backup_stamp_file.parent.mkdir(parents=True, exist_ok=True)
                    backup_stamp_file.write_text(str(time.time()), encoding="utf-8")
            except Exception as exc:
                print(f"[cold-backup] scheduled backup warning: {exc}", flush=True)
            time.sleep(poll_sec)

    t = threading.Thread(target=archiver_loop, daemon=True)
    t.start()

    handler_cls = make_bridge_handler(remote, bridge_token)
    httpd = ThreadingHTTPServer((host, port), handler_cls)
    print(f"[cold-bridge] listening on {host}:{port} -> {remote} (poll={poll_sec}s, daily_backup={backup_remote})", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
