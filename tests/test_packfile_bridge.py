#!/usr/bin/env python3
"""
Automated regression tests for V3 Stage 3.1 Packfile Range Hydration in sg_gdrive_bridge.py.
Verifies:
1. Packed sample full 200 OK extraction with exact SHA-256 parity (across multiple offsets/packs)
2. Packed sample HTTP 206 Partial Content Range extraction (middle slice + suffix slice)
3. Index hot-reload when samples_pack_index.json mtime updates
4. Seamless fallback to loose files for non-packed keys (e.g., earlier uploaded loose samples)
5. Security guards (403 auth, 400 invalid key/bucket, 404 missing, 416 out-of-range)
"""
import hashlib
import json
import os
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts" / "storage"))
import sg_gdrive_bridge as bridge  # noqa: E402


def http_req(url: str, token: str = "", headers=None, method: str = "GET"):
    hdrs = dict(headers or {})
    if token:
        hdrs["X-API-Token"] = token
    req = urllib.request.Request(url, headers=hdrs, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, dict(resp.headers.items()), resp.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers.items()), e.read()


def main():
    with tempfile.TemporaryDirectory(prefix="pm_pack_test_") as td:
        td_path = Path(td)
        samples_mount = td_path / "mnt_samples"
        packs_dir = samples_mount / "packs"
        packs_dir.mkdir(parents=True, exist_ok=True)
        idx_path = td_path / "samples_pack_index.json"

        # Create 3 distinct synthetic image payloads with known SHA-256
        img_a = b"\xff\xd8\xff\xe0" + os.urandom(123_456) + b"\xff\xd9"
        img_b = b"\x89PNG\r\n\x1a\n" + os.urandom(310_000) + b"IEND"
        img_c = b"\xff\xd8\xff\xe1" + os.urandom(55_555) + b"\xff\xd9"
        loose_d = b"\xff\xd8\xff\xe0" + os.urandom(19_876) + b"\xff\xd9"

        sha_a = hashlib.sha256(img_a).hexdigest()
        sha_b = hashlib.sha256(img_b).hexdigest()
        sha_c = hashlib.sha256(img_c).hexdigest()
        sha_d = hashlib.sha256(loose_d).hexdigest()

        # Pack 0 holds img_a (offset 0) + img_b (offset len(img_a))
        pack0_path = packs_dir / "samples_pack_000.pack"
        pack0_path.write_bytes(img_a + img_b)

        # Pack 1 holds img_c (added later via hot-reload test)
        pack1_path = packs_dir / "samples_pack_001.pack"
        pack1_path.write_bytes(img_c)

        # Loose sample D in legacy <p2>/<sha>.jpg layout
        loose_dir = samples_mount / sha_d[:2]
        loose_dir.mkdir(parents=True, exist_ok=True)
        (loose_dir / f"{sha_d}.jpg").write_bytes(loose_d)

        # Private family mount & relative-path index
        private_mount = td_path / "mnt_private"
        priv_album = private_mount / "FamilyAlbum"
        priv_album.mkdir(parents=True, exist_ok=True)
        priv_img = b"\xff\xd8\xff\xe0" + os.urandom(42_000) + b"\xff\xd9"
        sha_priv = hashlib.sha256(priv_img).hexdigest()
        (priv_album / "IMG_001.jpg").write_bytes(priv_img)
        priv_idx_path = td_path / "private_rel_index.json"
        priv_idx_path.write_text(
            json.dumps({
                "version": 1,
                "entries": {
                    sha_priv: ["FamilyAlbum/IMG_001.jpg", len(priv_img)],
                    "f" * 64: ["../etc/passwd", 10],  # path traversal must be ignored
                },
            }),
            encoding="utf-8",
        )

        # Initial index with pack 0 only
        idx_data = {
            "version": 1,
            "entries": {
                sha_a: ["samples_pack_000.pack", 0, len(img_a), "jpg"],
                sha_b: ["samples_pack_000.pack", len(img_a), len(img_b), "png"],
            },
        }
        idx_path.write_text(json.dumps(idx_data), encoding="utf-8")

        os.environ["PM_GDRIVE_SAMPLES_MOUNT_DIR"] = str(samples_mount)
        os.environ["PM_SAMPLES_PACK_INDEX"] = str(idx_path)
        os.environ["PM_GDRIVE_PRIVATE_MOUNT_DIR"] = str(private_mount)
        os.environ["PM_PRIVATE_REL_INDEX"] = str(priv_idx_path)

        token = "test-bridge-token-packfile"
        pack_idx = bridge.SamplesPackIndex([str(idx_path)])
        priv_idx = bridge.PrivateRelIndex([str(priv_idx_path)])
        handler_cls = bridge.make_bridge_handler(
            "gdrive:qubaobao-blobs", token, pack_index=pack_idx, private_index=priv_idx
        )
        httpd = ThreadingHTTPServer(("127.0.0.1", 0), handler_cls)
        port = httpd.server_address[1]
        t = threading.Thread(target=httpd.serve_forever, daemon=True)
        t.start()
        base = f"http://127.0.0.1:{port}"

        try:
            # 1. Health reports pack entry count
            st, _, body = http_req(f"{base}/health")
            assert st == 200, f"health status={st}"
            h = json.loads(body.decode("utf-8"))
            assert h["ok"] is True and h["samples_pack_entries"] == 2, f"unexpected health: {h}"

            # 2. Auth guard
            st, _, _ = http_req(f"{base}/blob/{sha_a}?key={sha_a[:2]}/{sha_a}.jpg&bucket=samples")
            assert st == 403, f"expected 403 without token, got {st}"

            # 3. Full 200 read of packed img_a (offset 0) & img_b (non-zero offset!)
            st, hdrs, got_a = http_req(
                f"{base}/blob/{sha_a}?key={sha_a[:2]}/{sha_a}.jpg&bucket=samples", token=token
            )
            assert st == 200 and got_a == img_a, f"img_a mismatch st={st} len={len(got_a)}"

            st, hdrs, got_b = http_req(
                f"{base}/blob/{sha_b}?key={sha_b[:2]}/{sha_b}.png&bucket=samples", token=token
            )
            assert st == 200 and got_b == img_b, f"img_b mismatch st={st} len={len(got_b)}"

            # 4. Partial 206 Range read inside packed img_b (verifies base_offset + start math!)
            st, hdrs, part_b = http_req(
                f"{base}/blob/{sha_b}?key={sha_b[:2]}/{sha_b}.png&bucket=samples",
                token=token,
                headers={"Range": "bytes=1000-2023"},
            )
            assert st == 206, f"expected 206, got {st}"
            assert part_b == img_b[1000:2024], "206 middle slice mismatch"
            assert hdrs.get("Content-Range") == f"bytes 1000-2023/{len(img_b)}", f"bad Content-Range: {hdrs}"

            # 4b. Suffix range read
            st, _, suf_b = http_req(
                f"{base}/blob/{sha_b}?key={sha_b[:2]}/{sha_b}.png&bucket=samples",
                token=token,
                headers={"Range": "bytes=-64"},
            )
            assert st == 206 and suf_b == img_b[-64:], "206 suffix slice mismatch"

            # 4c. Out-of-range 416
            st, _, _ = http_req(
                f"{base}/blob/{sha_b}?key={sha_b[:2]}/{sha_b}.png&bucket=samples",
                token=token,
                headers={"Range": f"bytes={len(img_b) + 10}-"},
            )
            assert st == 416, f"expected 416, got {st}"

            # 5. Seamless fallback to loose file D (not in pack index)
            st, _, got_d = http_req(
                f"{base}/blob/{sha_d}?key={sha_d[:2]}/{sha_d}.jpg&bucket=samples", token=token
            )
            assert st == 200 and got_d == loose_d, f"loose_d fallback mismatch st={st}"

            # 6. Hot-reload when index mtime updates to include pack 1 (img_c)
            time.sleep(0.05)
            idx_data["entries"][sha_c] = ["samples_pack_001.pack", 0, len(img_c), "jpg"]
            idx_path.write_text(json.dumps(idx_data), encoding="utf-8")
            # Bump mtime slightly to guarantee change even on coarse filesystems
            new_m = idx_path.stat().st_mtime + 2.0
            os.utime(idx_path, (new_m, new_m))

            st, _, got_c = http_req(
                f"{base}/blob/{sha_c}?key={sha_c[:2]}/{sha_c}.jpg&bucket=samples", token=token
            )
            assert st == 200 and got_c == img_c, f"hot-reloaded img_c mismatch st={st}"
            st, _, body = http_req(f"{base}/health")
            assert json.loads(body.decode("utf-8"))["samples_pack_entries"] == 3

            # 7. Invalid bucket rejected
            st, _, _ = http_req(
                f"{base}/blob/{sha_a}?key={sha_a[:2]}/{sha_a}.jpg&bucket=evil", token=token
            )
            assert st == 400, f"expected 400 for invalid bucket, got {st}"

            # 8. Private bucket hydration + path traversal entry filtered out
            st, _, got_priv = http_req(
                f"{base}/blob/{sha_priv}?key={sha_priv[:2]}/{sha_priv}.jpg&bucket=private", token=token
            )
            assert st == 200 and got_priv == priv_img, f"private original mismatch st={st}"
            bad_sha = "f" * 64
            st, _, _ = http_req(
                f"{base}/blob/{bad_sha}?key={bad_sha[:2]}/{bad_sha}.jpg&bucket=private", token=token
            )
            assert st == 404, f"expected 404 for traversal entry, got {st}"
            st, _, body = http_req(f"{base}/health")
            h2 = json.loads(body.decode("utf-8"))
            assert h2["private_index_entries"] == 1, f"expected 1 valid private entry, got {h2}"

            print("PASS: test_packfile_bridge (8/8 assertions passed)")
        finally:
            httpd.shutdown()
            httpd.server_close()


if __name__ == "__main__":
    main()
