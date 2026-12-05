#!/usr/bin/env python3
"""
Resumable, quota-guarded AGY CLI batch vision tagger for Stage-2 (Option 2: Free Ultra AGY).
Runs on Singapore GCP (/opt/apps/picturemanager/stage2).

Features:
- Batch size 20 (low overhead + chronological WeChat session context for loose parts)
- Passes folder_hint for the 21 classified folders (near-100% accuracy on loose parts)
- Auto-bisects any failing/timed-out batch into halves
- Checks `agy usage` every N batches and gracefully stops before touching the user's chat reserve
- Supports `--mode sample` (with optional `--pool classified|weixin|all`) and `--mode private`
"""
import argparse
import concurrent.futures
import json
import re
import subprocess
import sys
import time
from pathlib import Path

AGY_BIN = "/home/ubuntu/.local/bin/agy"

SAMPLE_SCHEMA = {
    "type": "object",
    "properties": {
        "items": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "asset_id": {"type": "string"},
                    "media_category": {
                        "type": "string",
                        "enum": [
                            "car_mod_sample",
                            "chat_screenshot",
                            "document_or_receipt",
                            "private_or_portrait",
                            "other_irrelevant",
                        ],
                    },
                    "brand": {"type": "string"},
                    "model": {"type": "string"},
                    "generation_or_year": {"type": "string"},
                    "kit_or_style": {"type": "string"},
                    "part_or_view": {"type": "array", "items": {"type": "string"}},
                    "color": {"type": "string"},
                    "is_standalone_part": {"type": "boolean"},
                    "search_aliases": {"type": "array", "items": {"type": "string"}},
                    "summary_zh": {"type": "string"},
                    "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                    "reason": {"type": "string"},
                },
                "required": [
                    "asset_id",
                    "media_category",
                    "brand",
                    "model",
                    "generation_or_year",
                    "kit_or_style",
                    "part_or_view",
                    "color",
                    "is_standalone_part",
                    "search_aliases",
                    "summary_zh",
                    "confidence",
                    "reason",
                ],
            },
        }
    },
    "required": ["items"],
}

PRIVATE_SCHEMA = {
    "type": "object",
    "properties": {
        "items": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "asset_id": {"type": "string"},
                    "scene_tags": {"type": "array", "items": {"type": "string"}},
                    "search_aliases": {"type": "array", "items": {"type": "string"}},
                    "summary_zh": {"type": "string"},
                    "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                },
                "required": ["asset_id", "scene_tags", "search_aliases", "summary_zh", "confidence"],
            },
        }
    },
    "required": ["items"],
}

SAMPLE_PROMPT = """你是中国豪车与汽车外观/内饰改装行业的资深视觉分拣专家。
请用 read_file 工具并行读取下面这 {count} 张本地图片（不要遗漏任何一张），逐张识别并严格按 JSON Schema 输出全部 {count} 条结果：

图片清单（按目录/微信保存时间顺序排列）：
{file_list}

关键规则：
1. `media_category` 5 选 1：
   - `car_mod_sample`：汽车改装/升级案例实拍、展厅图、车体/内饰图、未装车包围/前杠/后唇/轮毂/机盖/大灯/排气/方向盘等散件图、对比图、产品详情长图；
   - `chat_screenshot`：微信/手机聊天截图、收款转账截图、物流订单截图、App 界面截图；
   - `document_or_receipt`：快递单、报价单、合同、发票、收据、名片、纯文字广告海报；
   - `private_or_portrait`：明显属于个人/家庭生活照、人像自拍、儿童照、旅游风景宠物等与汽车业务无关的照片；
   - `other_irrelevant`：表情包、极度模糊废片或无法归类的杂图。
2. 上下文利用（极重要）：
   - 若某张图带 `folder_hint`（原人工分类目录名），将其作为强先验，尤其未装车散件或局部特写应结合原目录名归属准确的品牌/车型/套件。
   - 若无 `folder_hint`（来自 WeiXin），本批图片按微信保存时间连续排列；若某张未装车散件/局部特写与前后 3 分钟内整车图明显属于同一车款/套件，可结合同组整车上下文判断并在 `reason` 中注明“结合相邻图判断”；仍不确定才填“未知”。
3. `car_mod_sample` 字段：
   - `brand`：标准中文品牌名（劳斯莱斯/兰博基尼/保时捷/奔驰/宝马/路虎/丰田/雷克萨斯/凯迪拉克/宾利/玛莎拉蒂/雪佛兰/坦克/特斯拉/迈巴赫/法拉利/奥迪等；辨不出填“未知”）。
   - `model`：标准中文车型名（库里南/魅影/古思特/幻影/Urus/帕拉梅拉/卡宴/卫士/揽胜/G级/V级/斯宾特/赛那/埃尔法/LM/兰德酷路泽/坦克700/7系/凯雷德/欧陆/添越/莱万特/科迈罗/克尔维特/IS/Cybertruck等；辨不出填“未知”）。
   - `generation_or_year`：年代款/底盘代号/老改新特征（不确定填 ""）。
   - `kit_or_style`：改装套件或风格（如 Mansory/TopCar/巴博斯/ZR1/ZL1/LM套件/M运动/ART/穆勒/黑武士/碳纤维宽体；无则 ""）。
   - `part_or_view`：1～3 个视角/部位标签（整车前脸/整车车尾/整车侧身/前杠/中网/后杠/后唇/扩散器/轮毂/卡钳/机盖/引擎盖/侧裙/轮眉/尾翼/扰流板/大灯/尾灯/排气/尾喉/内饰/座椅/方向盘/散件未装车/对比图）。
   - `color`：主车身或主件颜色（看不出填 ""）。
   - `is_standalone_part`：是否为未装车散件/配件特写（true/false）。
   - `search_aliases`：3～8 个中国改装圈高频口语别名（大G/G63/大劳/库里南/曼索里/迈莎锐/大黄蜂/陆巡/赛那/塞纳/雷尔法/大帕/揽胜行政等）。
   - `summary_zh`：15～30 字简明中文图注；`reason`：20 字以内判断依据。
4. 非 `car_mod_sample` 时，车型相关字符串填 ""，数组填 []，`is_standalone_part` 填 false，简述画面即可。
5. 必须严格输出清单中全部 {count} 个 `asset_id`，不得漏条。
"""

PRIVATE_PROMPT = """你是家庭相册检索整理助手。请用 read_file 工具并行读取下面这 {count} 张家庭/个人照片（不要遗漏任何一张），为每张生成便于家人语音/打字搜图的简短场景标签（不编造具体真实人名，仅描述画面场景与内容），严格按 JSON Schema 输出全部 {count} 条：

图片清单：
{file_list}

字段要求：
- `scene_tags`：2～4 个简短场景词（如：合影、儿童、婴儿、户外、旅游、海边、公园、室内、聚餐、美食、夜景、自拍、车内、宠物、风景、生活照）。
- `search_aliases`：3～6 个便于家人搜图的中文词（可结合原目录名、拍摄年份/季节与画面场景）。
- `summary_zh`：12～25 字简明中文描述。
- `confidence`：high / medium / low。
必须按顺序返回全部 {count} 个 `asset_id`，不得漏条。
"""


def get_gemini_quota():
    """Return (weekly_pct, five_hour_pct) integers, or (None, None) if unavailable."""
    try:
        p = subprocess.run([AGY_BIN, "usage"], capture_output=True, text=True, timeout=30)
        wk = fh = None
        for line in p.stdout.splitlines():
            if "Gemini Models" in line and "Weekly" in line:
                m = re.search(r"(\d+)%", line)
                if m:
                    wk = int(m.group(1))
            elif "Gemini Models" in line and "Five Hour" in line:
                m = re.search(r"(\d+)%", line)
                if m:
                    fh = int(m.group(1))
        return wk, fh
    except Exception:
        return None, None


def extract_items_json(raw_stdout: str):
    text = raw_stdout.strip()
    if not text:
        raise ValueError("Empty stdout")
    obj = None
    try:
        obj = json.loads(text)
    except json.JSONDecodeError:
        for line in reversed(text.splitlines()):
            line = line.strip()
            if line.startswith("{") and line.endswith("}"):
                try:
                    obj = json.loads(line)
                    break
                except json.JSONDecodeError:
                    pass
    if obj is None:
        raise ValueError(f"Unparseable stdout: {text[:300]}")
    if isinstance(obj, dict) and isinstance(obj.get("items"), list):
        return obj["items"]
    for key in ("structured_output", "output", "response", "result", "text", "content"):
        val = obj.get(key) if isinstance(obj, dict) else None
        if isinstance(val, dict) and isinstance(val.get("items"), list):
            return val["items"]
        if isinstance(val, str):
            s = val.strip()
            m = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", s, re.S)
            if m:
                s = m.group(1)
            try:
                inner = json.loads(s)
                if isinstance(inner, dict) and isinstance(inner.get("items"), list):
                    return inner["items"]
            except json.JSONDecodeError:
                i1, i2 = s.find("{"), s.rfind("}")
                if i1 != -1 and i2 > i1:
                    inner = json.loads(s[i1 : i2 + 1])
                    if isinstance(inner, dict) and isinstance(inner.get("items"), list):
                        return inner["items"]
    raise ValueError(f"No items found in response: {text[:300]}")


def run_batch(
    batch_key: str,
    batch_items: list,
    img_dir: Path,
    schema_path: Path,
    out_dir: Path,
    mode: str,
    model: str,
    timeout_s: int = 180,
):
    out_file = out_dir / f"b_{batch_key}.json"
    expected_ids = [x["asset_id"] for x in batch_items]

    if out_file.exists():
        try:
            cached = json.loads(out_file.read_text(encoding="utf-8"))
            got = {x["asset_id"] for x in cached.get("items", [])}
            if set(expected_ids).issubset(got):
                return cached["items"], True
        except Exception:
            pass

    lines = []
    for idx, x in enumerate(batch_items, 1):
        p = img_dir / f"{x['asset_id']}.jpg"
        extra = []
        if x.get("capture_iso"):
            extra.append(f"time={x['capture_iso'][:19]}")
        if x.get("folder_hint"):
            extra.append(f"folder_hint={x['folder_hint']}")
        if x.get("is_long_image"):
            extra.append("note=原图为长图，此为上部裁剪预览")
        lines.append(f"- #{idx} asset_id={x['asset_id']} | file={p} | {' | '.join(extra)}")

    tmpl = SAMPLE_PROMPT if mode == "sample" else PRIVATE_PROMPT
    prompt = tmpl.format(count=len(batch_items), file_list="\n".join(lines))

    last_err = None
    for attempt in range(1, 3):
        t0 = time.time()
        cmd = [
            AGY_BIN,
            "-p",
            prompt,
            "--model",
            model,
            "--output-format",
            "json",
            "--json-schema",
            str(schema_path),
            "--add-dir",
            str(img_dir),
            "--disable-slash-commands",
            "--dangerously-skip-permissions",
            "--print-timeout",
            f"{timeout_s}s",
        ]
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout_s + 25, cwd=str(img_dir))
            elapsed = round(time.time() - t0, 1)
            if proc.returncode != 0:
                raise RuntimeError(f"rc={proc.returncode} err={proc.stderr[:220]} out={proc.stdout[:180]}")
            items = extract_items_json(proc.stdout)
            got_map = {x["asset_id"]: x for x in items if isinstance(x, dict) and "asset_id" in x}
            missing = [aid for aid in expected_ids if aid not in got_map]
            if missing:
                raise ValueError(f"Missing {len(missing)} ids: {missing[:4]}")
            ordered = [got_map[aid] for aid in expected_ids]
            out_file.write_text(
                json.dumps({"batch": batch_key, "mode": mode, "model": model, "elapsed_sec": elapsed, "items": ordered}, ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
            print(f"[{mode} {batch_key}] OK in {elapsed}s ({len(ordered)} imgs)", flush=True)
            return ordered, False
        except Exception as e:
            last_err = str(e)
            print(f"[{mode} {batch_key}] attempt {attempt} failed: {last_err[:200]}", flush=True)
            if "quota" in last_err.lower() or "limit" in last_err.lower() or "429" in last_err:
                raise RuntimeError(f"QUOTA_HIT: {last_err[:200]}")
            time.sleep(3)

    # Auto-bisect once if batch > 5
    if len(batch_items) > 5:
        mid = len(batch_items) // 2
        print(f"[{mode} {batch_key}] bisecting {len(batch_items)} -> {mid} + {len(batch_items)-mid}", flush=True)
        left, _ = run_batch(f"{batch_key}_a", batch_items[:mid], img_dir, schema_path, out_dir, mode, model, timeout_s)
        right, _ = run_batch(f"{batch_key}_b", batch_items[mid:], img_dir, schema_path, out_dir, mode, model, timeout_s)
        merged = left + right
        out_file.write_text(
            json.dumps({"batch": batch_key, "mode": mode, "model": model, "bisected": True, "items": merged}, ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
        return merged, False

    raise RuntimeError(f"Batch {batch_key} permanently failed: {last_err}")


def save_merged_output(work_dir: Path, mode: str, model: str, full_manifest: list, batches_dir: Path):
    all_map = {}
    for bf in sorted(batches_dir.glob("b_*.json")):
        try:
            data = json.loads(bf.read_text(encoding="utf-8"))
            for item in data.get("items", []):
                if isinstance(item, dict) and "asset_id" in item:
                    all_map[item["asset_id"]] = item
        except Exception:
            pass
    ordered = [all_map[x["asset_id"]] for x in full_manifest if x["asset_id"] in all_map]
    out_path = work_dir / f"tagged_{mode}.json"
    out_path.write_text(
        json.dumps(
            {
                "mode": mode,
                "model": model,
                "updated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "total_manifest": len(full_manifest),
                "total_tagged": len(ordered),
                "items": ordered,
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )
    return len(ordered)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work-dir", default="/opt/apps/picturemanager/stage2")
    ap.add_argument("--mode", choices=["sample", "private"], required=True)
    ap.add_argument("--pool", choices=["all", "classified", "weixin"], default="all")
    ap.add_argument("--model", default="gemini-4-carbon-low")
    ap.add_argument("--batch-size", type=int, default=20)
    ap.add_argument("--workers", type=int, default=3)
    ap.add_argument("--limit", type=int, default=0, help="Max NEW images to process this run (0=all)")
    ap.add_argument("--min-five-hour", type=int, default=20, help="Stop gracefully when 5h quota drops below this %")
    ap.add_argument("--min-weekly", type=int, default=15, help="Stop gracefully when weekly quota drops below this %")
    args = ap.parse_args()

    work_dir = Path(args.work_dir).resolve()
    manifest_name = "ai_sample_manifest.json" if args.mode == "sample" else "ai_private_manifest.json"
    img_dir = work_dir / ("ai_samples" if args.mode == "sample" else "ai_private")
    batches_dir = work_dir / f"agy_batches_{args.mode}"
    batches_dir.mkdir(parents=True, exist_ok=True)

    schema_path = work_dir / f"schema_{args.mode}.json"
    schema_path.write_text(
        json.dumps(SAMPLE_SCHEMA if args.mode == "sample" else PRIVATE_SCHEMA, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )

    full_manifest = json.loads((work_dir / manifest_name).read_text(encoding="utf-8"))
    if args.mode == "sample" and args.pool != "all":
        target_manifest = [x for x in full_manifest if x.get("pool") == args.pool]
    else:
        target_manifest = list(full_manifest)

    # Filter out already-tagged items across existing batch files so resuming is instant
    already = set()
    for bf in batches_dir.glob("b_*.json"):
        try:
            for item in json.loads(bf.read_text(encoding="utf-8")).get("items", []):
                if isinstance(item, dict) and "asset_id" in item:
                    already.add(item["asset_id"])
        except Exception:
            pass

    pending = [x for x in target_manifest if x["asset_id"] not in already]
    if args.limit > 0:
        pending = pending[: args.limit]

    wk, fh = get_gemini_quota()
    print(
        f"=== AGY Stage2 ({args.mode}/{args.pool}) === total={len(target_manifest)}, already={len(already)}, "
        f"pending_this_run={len(pending)}, batch={args.batch_size}, workers={args.workers}, quota=(wk={wk}%, 5h={fh}%)",
        flush=True,
    )

    if not pending:
        n = save_merged_output(work_dir, args.mode, args.model, full_manifest, batches_dir)
        print(f"Nothing pending. Merged total_tagged={n}/{len(full_manifest)}", flush=True)
        return

    # Group pending into batches with stable keys based on first asset_id
    batches = []
    for i in range(0, len(pending), args.batch_size):
        chunk = pending[i : i + args.batch_size]
        bkey = f"{chunk[0]['asset_id']}_{len(chunk)}"
        batches.append((bkey, chunk))

    # Process in waves of (workers * 3) batches so we can check quota cleanly between waves
    wave_size = max(args.workers * 3, 6)
    t_start = time.time()
    errors = 0
    stopped_by_quota = False

    for w_start in range(0, len(batches), wave_size):
        wk, fh = get_gemini_quota()
        if (fh is not None and fh <= args.min_five_hour) or (wk is not None and wk <= args.min_weekly):
            print(f"QUOTA_GUARD triggered: weekly={wk}% (min {args.min_weekly}%), 5h={fh}% (min {args.min_five_hour}%). Stopping cleanly.", flush=True)
            stopped_by_quota = True
            break

        wave = batches[w_start : w_start + wave_size]
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
            futs = {
                pool.submit(run_batch, bk, ch, img_dir, schema_path, batches_dir, args.mode, args.model): bk
                for bk, ch in wave
            }
            for fut in concurrent.futures.as_completed(futs):
                bk = futs[fut]
                try:
                    fut.result()
                except Exception as e:
                    errors += 1
                    print(f"[{args.mode} {bk}] ERROR: {e}", flush=True)
                    if "QUOTA_HIT" in str(e):
                        stopped_by_quota = True

        n_done = save_merged_output(work_dir, args.mode, args.model, full_manifest, batches_dir)
        print(
            f"--- Wave done: tagged={n_done}/{len(full_manifest)} | elapsed={time.time()-t_start:.1f}s | quota=(wk={wk}%, 5h={fh}%) ---",
            flush=True,
        )
        if stopped_by_quota:
            break

    n_final = save_merged_output(work_dir, args.mode, args.model, full_manifest, batches_dir)
    wk, fh = get_gemini_quota()
    print(
        f"=== FINISHED ({args.mode}/{args.pool}) === tagged={n_final}/{len(full_manifest)}, errors={errors}, "
        f"stopped_by_quota={stopped_by_quota}, final_quota=(wk={wk}%, 5h={fh}%), elapsed={time.time()-t_start:.1f}s",
        flush=True,
    )


if __name__ == "__main__":
    main()
