#!/usr/bin/env python3
"""
Ingest Stage-2 catalog, exact duplicates, and Gemini vision tags into Singapore PostgreSQL 16.
Also exports a compact JSON search snapshot for Guangzhou's ultra-fast in-memory search service.
"""
import argparse
import json
import sys
from pathlib import Path

import psycopg


def load_pg_env(env_path: Path) -> dict:
    env = {}
    for line in env_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip('"').strip("'")
    return env


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work-dir", default="/opt/apps/picturemanager/stage2")
    ap.add_argument("--pg-env", default="/opt/apps/postgres/.env")
    args = ap.parse_args()

    work = Path(args.work_dir).resolve()
    catalog = json.loads((work / "catalog_assets.json").read_text(encoding="utf-8"))
    exact_dups = json.loads((work / "exact_duplicates.json").read_text(encoding="utf-8"))

    sample_tag_path = work / "tagged_sample.json"
    private_tag_path = work / "tagged_private.json"

    sample_tags = {}
    if sample_tag_path.exists():
        for item in json.loads(sample_tag_path.read_text(encoding="utf-8")).get("items", []):
            sample_tags[item["asset_id"]] = item

    private_tags = {}
    if private_tag_path.exists():
        for item in json.loads(private_tag_path.read_text(encoding="utf-8")).get("items", []):
            private_tags[item["asset_id"]] = item

    print(
        f"Loaded catalog={len(catalog)}, exact_dups={len(exact_dups)}, "
        f"sample_tags={len(sample_tags)}, private_tags={len(private_tags)}",
        flush=True,
    )

    # Privacy-first guard: if an identical SHA-256 appears in both private_family and WeiXin,
    # private_family ALWAYS wins and the WeiXin copy is dropped from sample scope.
    private_ids = {x["asset_id"] for x in catalog if x["visibility_scope"] == "private_family"}
    cross_scope_skipped = 0

    rows_for_pg = []
    export_items = []

    for x in catalog:
        aid = x["asset_id"]
        scope = x["visibility_scope"]
        if scope == "sample" and aid in private_ids:
            cross_scope_skipped += 1
            continue
        pool = x["pool"]
        is_rep = bool(x.get("is_cluster_rep", True))
        decode_err = x.get("decode_error")
        rep_id = aid if is_rep else (x.get("near_dup_of") or aid)

        cos_prefix = "private-media" if scope == "private_family" else "samples"
        cos_thumb = "" if decode_err else f"{cos_prefix}/thumbs/{aid}.jpg"
        cos_preview = "" if decode_err else f"{cos_prefix}/previews/{aid}.jpg"
        gdrive_orig = f"gdrive:qubaobao-private/{x['source_rel_path'].replace(chr(92), '/')}" if scope == "private_family" else ""

        if scope == "private_family":
            ptag = private_tags.get(rep_id)
            cap_iso = x.get("capture_iso") or ""
            year_str = cap_iso[:4] if len(cap_iso) >= 4 else ""
            ym_str = cap_iso[:7] if len(cap_iso) >= 7 else ""
            folder = x["source_folder"]
            if ptag:
                scene_tags = ptag.get("scene_tags") or []
                aliases = list(dict.fromkeys([folder, year_str, ym_str, "私密", "家庭", *(ptag.get("search_aliases") or [])]))
                summary = ptag.get("summary_zh") or f"{folder}照片（{ym_str or year_str}）"
                conf = ptag.get("confidence") or "medium"
            else:
                scene_tags = ["家庭私照"]
                aliases = list(dict.fromkeys([folder, year_str, ym_str, "私密", "家庭"]))
                summary = f"{folder}私密照片（{ym_str or year_str}）"
                conf = "high"
            aliases = [a for a in aliases if a]
            media_cat = "private_family"
            brand = ""
            model = ""
            gen_year = ym_str
            kit = ""
            part_view = scene_tags
            color = ""
            standalone = False
            reason = f"私密归档目录：{folder}"
            is_active = bool(is_rep and not decode_err)
        else:
            stag = sample_tags.get(rep_id)
            if stag:
                media_cat = stag.get("media_category") or "other_irrelevant"
                brand = stag.get("brand") or ""
                model = stag.get("model") or ""
                gen_year = stag.get("generation_or_year") or ""
                kit = stag.get("kit_or_style") or ""
                part_view = stag.get("part_or_view") or []
                color = stag.get("color") or ""
                standalone = bool(stag.get("is_standalone_part", False))
                aliases = stag.get("search_aliases") or []
                summary = stag.get("summary_zh") or ""
                conf = stag.get("confidence") or ""
                reason = stag.get("reason") or ""
            else:
                media_cat = "decode_error" if decode_err else "pending"
                brand = model = gen_year = kit = color = summary = conf = reason = ""
                part_view = []
                aliases = []
                standalone = False

            # Only active car_mod_sample cluster representatives show up in default sample search!
            # (Non-sample catches like private_or_portrait / chat_screenshot from WeiXin stay recorded with is_active=False)
            is_active = bool(is_rep and not decode_err and media_cat == "car_mod_sample")

            # Add classified folder name into aliases so original manual categories always hit 100%
            if pool == "classified" and x["source_folder"]:
                aliases = list(dict.fromkeys([x["source_folder"], *aliases]))

        search_text = " ".join(
            p
            for p in [
                x["source_folder"] if pool != "weixin" else "",
                brand,
                model,
                gen_year,
                kit,
                color,
                "散件 未装车" if standalone else "",
                summary,
                *part_view,
                *aliases,
            ]
            if p
        )

        rows_for_pg.append(
            (
                aid,
                scope,
                pool,
                x["source_folder"],
                x["source_rel_path"],
                x["filename"],
                x["sha256"],
                x.get("dhash") or None,
                int(x.get("width") or 0),
                int(x.get("height") or 0),
                float(x.get("aspect_ratio") or 0),
                bool(x.get("is_long_image", False)),
                int(x.get("orig_size_bytes") or 0),
                x.get("capture_iso") or None,
                x.get("capture_src") or "",
                is_rep,
                None if is_rep else x.get("near_dup_of"),
                x.get("near_dup_hamming"),
                is_active,
                media_cat,
                brand,
                model,
                gen_year,
                kit,
                part_view,
                color,
                standalone,
                aliases,
                summary,
                conf,
                reason,
                cos_thumb,
                cos_preview,
                gdrive_orig,
                search_text,
            )
        )

        if is_active:
            export_items.append(
                {
                    "id": aid,
                    "scope": scope,
                    "pool": pool,
                    "folder": x["source_folder"] if pool != "weixin" else "",
                    "rel": x["source_rel_path"],
                    "cat": media_cat,
                    "brand": brand,
                    "model": model,
                    "year": gen_year,
                    "kit": kit,
                    "parts": part_view,
                    "color": color,
                    "standalone": standalone,
                    "aliases": aliases,
                    "summary": summary,
                    "conf": conf,
                    "w": int(x.get("width") or 0),
                    "h": int(x.get("height") or 0),
                    "cap": (x.get("capture_iso") or "")[:10],
                    "thumb": cos_thumb,
                    "preview": cos_preview,
                }
            )

    pg = load_pg_env(Path(args.pg_env))
    conninfo = (
        f"host=127.0.0.1 port=5432 dbname={pg['POSTGRES_DB']} "
        f"user={pg['POSTGRES_USER']} password={pg['POSTGRES_PASSWORD']}"
    )

    # Order reps before near-dups so FK near_dup_of resolves cleanly
    rows_for_pg.sort(key=lambda r: (0 if r[15] else 1, r[0]))

    upsert_asset_sql = """
    INSERT INTO pm_assets (
        asset_id, visibility_scope, pool, source_folder, source_rel_path, filename,
        sha256, dhash, width, height, aspect_ratio, is_long_image, orig_size_bytes,
        capture_at, capture_src, is_cluster_rep, near_dup_of, near_dup_hamming,
        is_active, media_category, brand, model, generation_or_year, kit_or_style,
        part_or_view, color, is_standalone_part, search_aliases, summary_zh,
        confidence, reason, cos_thumb_path, cos_preview_path, gdrive_orig_path,
        search_text, updated_at
    ) VALUES (
        %s, %s, %s, %s, %s, %s,
        %s, %s, %s, %s, %s, %s, %s,
        %s, %s, %s, %s, %s,
        %s, %s, %s, %s, %s, %s,
        %s, %s, %s, %s, %s,
        %s, %s, %s, %s, %s,
        %s, NOW()
    )
    ON CONFLICT (asset_id) DO UPDATE SET
        visibility_scope = EXCLUDED.visibility_scope,
        pool = EXCLUDED.pool,
        source_folder = EXCLUDED.source_folder,
        is_cluster_rep = EXCLUDED.is_cluster_rep,
        near_dup_of = EXCLUDED.near_dup_of,
        near_dup_hamming = EXCLUDED.near_dup_hamming,
        is_active = EXCLUDED.is_active,
        media_category = EXCLUDED.media_category,
        brand = EXCLUDED.brand,
        model = EXCLUDED.model,
        generation_or_year = EXCLUDED.generation_or_year,
        kit_or_style = EXCLUDED.kit_or_style,
        part_or_view = EXCLUDED.part_or_view,
        color = EXCLUDED.color,
        is_standalone_part = EXCLUDED.is_standalone_part,
        search_aliases = EXCLUDED.search_aliases,
        summary_zh = EXCLUDED.summary_zh,
        confidence = EXCLUDED.confidence,
        reason = EXCLUDED.reason,
        cos_thumb_path = EXCLUDED.cos_thumb_path,
        cos_preview_path = EXCLUDED.cos_preview_path,
        gdrive_orig_path = EXCLUDED.gdrive_orig_path,
        search_text = EXCLUDED.search_text,
        updated_at = NOW();
    """

    upsert_dup_sql = """
    INSERT INTO pm_duplicates (
        visibility_scope, pool, source_folder, source_rel_path, filename,
        size_bytes, sha256, duplicate_type, duplicate_of
    ) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
    ON CONFLICT (visibility_scope, source_rel_path) DO NOTHING;
    """

    with psycopg.connect(conninfo) as conn:
        with conn.cursor() as cur:
            cur.executemany(upsert_asset_sql, rows_for_pg)
            dup_rows = [
                (
                    d["scope"],
                    d["pool"],
                    d["source_folder"],
                    d["source_rel_path"],
                    d["filename"],
                    int(d["size_bytes"]),
                    d["sha256"],
                    d["duplicate_type"],
                    d["duplicate_of"],
                )
                for d in exact_dups
            ]
            if dup_rows:
                cur.executemany(upsert_dup_sql, dup_rows)
        conn.commit()

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT visibility_scope, media_category, is_active, COUNT(*)
                FROM pm_assets
                GROUP BY visibility_scope, media_category, is_active
                ORDER BY visibility_scope, is_active DESC, COUNT(*) DESC
                """
            )
            stats = cur.fetchall()

    print("=== PostgreSQL pm_assets breakdown ===", flush=True)
    for row in stats:
        print(" ", row, flush=True)

    # Sort export newest first within each scope
    export_items.sort(key=lambda x: (0 if x["scope"] == "sample" else 1, x["cap"]), reverse=False)
    export_items.sort(key=lambda x: x["cap"], reverse=True)

    export_payload = {
        "generated_at": __import__("datetime").datetime.now(__import__("datetime").timezone.utc).isoformat().replace("+00:00", "Z"),
        "total_active": len(export_items),
        "sample_active": sum(1 for i in export_items if i["scope"] == "sample"),
        "private_active": sum(1 for i in export_items if i["scope"] == "private_family"),
        "cross_scope_private_protected": cross_scope_skipped,
        "items": export_items,
    }
    export_path = work / "search_catalog.json"
    export_path.write_text(json.dumps(export_payload, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(
        f"Exported {export_path} ({round(export_path.stat().st_size / 1024 / 1024, 2)} MB): "
        f"sample_active={export_payload['sample_active']}, private_active={export_payload['private_active']}",
        flush=True,
    )


if __name__ == "__main__":
    main()
