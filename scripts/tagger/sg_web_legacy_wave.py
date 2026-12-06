#!/usr/bin/env python3
"""
PictureManager V3 Zero-AGY Legacy WeiXin Sample Backfill Worker (Singapore GCP).

Resumable background wave that tags the remaining untagged legacy WeiXin car-mod samples
on Singapore GCP using the user's signed-in Gemini Web Chrome profile (0 AGY quota!):
- Shares /tmp/qbb_gemini_cdp.lock with qubaobao-web-tagger.service so tabs never collide
- Yields immediately whenever Guangzhou has pending live phone uploads (/api/tagging/status)
- Composes 2x2 high-res grids (4 images per Gemini Web turn, `car_mod` template, fast Hydrogen model)
- Writes batch receipts compatible with existing `agy_batches_sample/b_web_*.json`
- Periodically merges `tagged_sample.json` and runs `gcp_ingest_postgres.py` to rebuild `search_catalog.json`
- Stops cleanly on NeedsHumanError (login/CAPTCHA/rate-limit) without aggressive retries
"""
import argparse
import datetime
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sg_web_tagger as wt


def load_already_tagged_ids(work_dir: Path, batches_dir: Path) -> set:
    done = set()
    ts_path = work_dir / "tagged_sample.json"
    if ts_path.exists():
        try:
            d = json.loads(ts_path.read_text(encoding="utf-8"))
            for it in d.get("items") or []:
                if isinstance(it, dict) and it.get("asset_id"):
                    done.add(str(it["asset_id"]))
        except Exception:
            pass
    for bf in batches_dir.glob("b_*.json"):
        try:
            for it in json.loads(bf.read_text(encoding="utf-8")).get("items") or []:
                if isinstance(it, dict) and it.get("asset_id"):
                    done.add(str(it["asset_id"]))
        except Exception:
            pass
    return done


def merge_and_rebuild_catalog(work_dir: Path, full_manifest: list, batches_dir: Path, run_ingest: bool = True) -> int:
    by_id = {}
    ts_path = work_dir / "tagged_sample.json"
    if ts_path.exists():
        try:
            old = json.loads(ts_path.read_text(encoding="utf-8"))
            for it in old.get("items") or []:
                if isinstance(it, dict) and it.get("asset_id"):
                    by_id[str(it["asset_id"])] = it
        except Exception:
            pass

    for bf in sorted(batches_dir.glob("b_*.json")):
        try:
            for it in json.loads(bf.read_text(encoding="utf-8")).get("items") or []:
                if isinstance(it, dict) and it.get("asset_id"):
                    by_id[str(it["asset_id"])] = it
        except Exception:
            pass

    ordered = []
    seen = set()
    for row in full_manifest:
        aid = str(row.get("asset_id") or "")
        if aid in by_id:
            ordered.append(by_id[aid])
            seen.add(aid)
    for aid, item in by_id.items():
        if aid not in seen:
            ordered.append(item)

    merged = {
        "mode": "sample",
        "model": "gemini-web:Hydrogen",
        "updated_at": datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "total_manifest": len(full_manifest),
        "total_tagged": len(ordered),
        "items": ordered,
    }
    tmp = ts_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(merged, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(ts_path)

    if run_ingest:
        ingest_script = work_dir / "gcp_ingest_postgres.py"
        venv_py = Path("/opt/apps/agy/.venv/bin/python")
        py_bin = str(venv_py) if venv_py.exists() else sys.executable
        if ingest_script.exists():
            proc = subprocess.run([py_bin, str(ingest_script)], cwd=str(work_dir), capture_output=True, text=True, timeout=180)
            if proc.returncode == 0:
                print(f"[legacy-wave] Rebuilt search_catalog.json (total_tagged={len(ordered)})", flush=True)
            else:
                print(f"[legacy-wave] Ingest warning rc={proc.returncode}: {proc.stderr[:200]}", flush=True)
    return len(ordered)


def has_live_phone_queue(server_url: str, token: str) -> bool:
    if not server_url or not token:
        return False
    try:
        st = wt.http_json(f"{server_url.rstrip('/')}/api/tagging/status", token, timeout=8)
        return int(st.get("pending", 0)) > 0
    except Exception:
        return False


def to_legacy_sample_record(asset_id: str, res_obj: dict) -> dict:
    aliases = list(res_obj.get("aliases") or [])
    ocr = (res_obj.get("ocr_text") or "").strip()
    if ocr and ocr not in aliases and len(ocr) <= 40:
        aliases.append(ocr)
    cat = (res_obj.get("category") or "car_mod_sample").strip()
    brand = (res_obj.get("brand") or "").strip()
    model = (res_obj.get("model") or "").strip()
    kit = (res_obj.get("kit") or "").strip()
    standalone = bool(res_obj.get("standalone", False))
    # Auto-promote car parts/accessories tagged as product_or_part into car_mod_sample so gcp_ingest_postgres activates them
    if cat == "product_or_part" and (brand or model or kit or standalone):
        cat = "car_mod_sample"
    return {
        "asset_id": asset_id,
        "media_category": cat,
        "brand": brand,
        "model": model,
        "generation_or_year": res_obj.get("year") or "",
        "kit_or_style": kit,
        "part_or_view": res_obj.get("parts") or [],
        "color": res_obj.get("color") or "",
        "is_standalone_part": standalone,
        "search_aliases": aliases[:16],
        "summary_zh": res_obj.get("summary") or "",
        "confidence": res_obj.get("confidence") or "medium",
        "reason": "gemini-web 2x2 grid zero-AGY backfill",
    }


def main():
    ap = argparse.ArgumentParser(description="PictureManager V3 Zero-AGY Legacy WeiXin Backfill Worker")
    ap.add_argument("--work-dir", default="/opt/apps/picturemanager/stage2")
    ap.add_argument("--env-file", default="/opt/apps/picturemanager/web_tagger/.env")
    ap.add_argument("--grid-size", type=int, default=4)
    ap.add_argument("--max-items", type=int, default=0, help="Max new images this run (0 = all remaining)")
    ap.add_argument("--cooldown-sec", type=int, default=22)
    ap.add_argument("--new-chat-every", type=int, default=12)
    ap.add_argument("--merge-every", type=int, default=40, help="Rebuild tagged_sample + search_catalog every N items")
    ap.add_argument("--no-ingest", action="store_true")
    args = ap.parse_args()

    wt.load_env_file(Path(args.env_file))
    server_url = (os.environ.get("PM_SERVER_URL") or "").strip().rstrip("/")
    token = (os.environ.get("PM_TAGGER_TOKEN") or os.environ.get("PM_API_TOKEN") or "").strip()
    cdp_host = (os.environ.get("PM_CDP_HOST") or "127.0.0.1").strip()
    cdp_port = int(os.environ.get("PM_CDP_PORT") or 9222)
    gemlatch_port = int(os.environ.get("PM_GEMLATCH_PORT") or 3006)
    turn_timeout = max(40, int(os.environ.get("PM_TURN_TIMEOUT_SEC") or 180))
    preferred_models = [m.strip() for m in (os.environ.get("PM_WEB_MODEL") or "Hydrogen,Fast").split(",") if m.strip()]

    work_dir = Path(args.work_dir).resolve()
    img_dir = work_dir / "ai_samples"
    batches_dir = work_dir / "agy_batches_sample"
    batches_dir.mkdir(parents=True, exist_ok=True)
    full_manifest = json.loads((work_dir / "ai_sample_manifest.json").read_text(encoding="utf-8"))

    already = load_already_tagged_ids(work_dir, batches_dir)
    pending = [
        row for row in full_manifest
        if row.get("pool") == "weixin"
        and str(row.get("asset_id")) not in already
        and (img_dir / f"{row.get('asset_id')}.jpg").exists()
    ]
    if args.max_items > 0:
        pending = pending[: args.max_items]

    print(
        f"[legacy-wave] Start: already_tagged={len(already)}/{len(full_manifest)}, "
        f"this_run={len(pending)}, grid={args.grid_size}, cooldown={args.cooldown_sec}s, model={preferred_models}",
        flush=True,
    )
    if not pending:
        total = merge_and_rebuild_catalog(work_dir, full_manifest, batches_dir, run_ingest=not args.no_ingest)
        print(f"[legacy-wave] Nothing pending. total_tagged={total}", flush=True)
        return

    cdp = wt.GeminiWebCdpSession(host=cdp_host, port=cdp_port)
    cdp.connect(ensure_gemini_tab=True)

    done_this_run = 0
    since_merge = 0
    turn_idx = 0
    grid_size = max(1, min(4, args.grid_size))

    try:
        for start in range(0, len(pending), grid_size):
            # Yield cleanly if user uploaded live phone photos or GemLatch is busy
            while has_live_phone_queue(server_url, token) or wt.is_gemlatch_busy(gemlatch_port):
                print("[legacy-wave] Live phone queue or GemLatch active; yielding 20s...", flush=True)
                time.sleep(20)

            chunk = pending[start : start + grid_size]
            tasks = []
            for row in chunk:
                aid = str(row["asset_id"])
                tasks.append({
                    "task_key": aid,
                    "local_file": str(img_dir / f"{aid}.jpg"),
                    "media_kind": "image",
                    "folder": row.get("folder_hint") or "WeiXin",
                    "orig_name": f"{aid}.jpg",
                    "tag_profile": "car_mod",
                })

            tmp_dir = Path(tempfile.mkdtemp(prefix="qbb_legacy_web_"))
            try:
                fresh = (turn_idx == 0) or (turn_idx % max(1, args.new_chat_every) == 0)
                out_map = wt.tag_batch_via_web(
                    cdp=cdp,
                    tasks=tasks,
                    tmp_dir=tmp_dir,
                    turn_timeout=turn_timeout,
                    fresh_chat=fresh,
                    preferred_models=preferred_models,
                )
                turn_idx += 1

                saved_items = []
                for t in tasks:
                    aid = t["task_key"]
                    if aid in out_map:
                        saved_items.append(to_legacy_sample_record(aid, out_map[aid]))

                if saved_items:
                    bf = batches_dir / f"b_web_{chunk[0]['asset_id']}_{len(saved_items)}.json"
                    bf.write_text(
                        json.dumps({"items": saved_items, "source": "gemini-web-zero-agy"}, ensure_ascii=False, indent=2),
                        encoding="utf-8",
                    )
                    done_this_run += len(saved_items)
                    since_merge += len(saved_items)
                    print(
                        f"[legacy-wave] Saved batch {bf.name} (+{len(saved_items)}, run_done={done_this_run}/{len(pending)})",
                        flush=True,
                    )

                if since_merge >= args.merge_every:
                    merge_and_rebuild_catalog(work_dir, full_manifest, batches_dir, run_ingest=not args.no_ingest)
                    since_merge = 0
            except wt.NeedsHumanError as nh:
                print(f"[legacy-wave] NEEDS_HUMAN — pausing gracefully: {nh}", flush=True)
                break
            except Exception as e:
                print(f"[legacy-wave] Batch error (will skip & continue): {e}", flush=True)
                cdp.close()
                time.sleep(15)
                cdp.connect(ensure_gemini_tab=True)
            finally:
                shutil.rmtree(tmp_dir, ignore_errors=True)

            if start + grid_size < len(pending):
                time.sleep(args.cooldown_sec)
    finally:
        cdp.close()
        if done_this_run > 0:
            total = merge_and_rebuild_catalog(work_dir, full_manifest, batches_dir, run_ingest=not args.no_ingest)
            print(f"[legacy-wave] Finished run: +{done_this_run} new, total_tagged={total}/{len(full_manifest)}", flush=True)


if __name__ == "__main__":
    main()
