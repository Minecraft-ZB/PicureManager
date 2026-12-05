#!/usr/bin/env python3
"""
High-throughput, resumable Gemini Vision batch tagger running on Singapore GCP.
Uses google-genai SDK + GEMINI_API_KEY from /opt/apps/agy/.env (billed to GCP free credits).
Supports both:
  --mode sample   : Car modification samples (with folder_hint + chronological WeChat session context)
  --mode private  : Private family photos (lightweight scene/date indexing, kept strictly separate)
"""
import argparse
import concurrent.futures
import json
import os
import random
import sys
import time
from pathlib import Path

from google import genai
from google.genai import types

# Approximate list prices (USD per 1M tokens) for transparent live cost estimation
MODEL_PRICING_USD = {
    "gemini-2.5-flash": (0.30, 2.50),
    "gemini-2.5-flash-lite": (0.10, 0.40),
    "gemini-2.0-flash": (0.10, 0.40),
}

SAMPLE_SCHEMA = {
    "type": "OBJECT",
    "properties": {
        "items": {
            "type": "ARRAY",
            "items": {
                "type": "OBJECT",
                "properties": {
                    "asset_id": {"type": "STRING"},
                    "media_category": {
                        "type": "STRING",
                        "enum": [
                            "car_mod_sample",
                            "chat_screenshot",
                            "document_or_receipt",
                            "private_or_portrait",
                            "other_irrelevant",
                        ],
                    },
                    "brand": {"type": "STRING"},
                    "model": {"type": "STRING"},
                    "generation_or_year": {"type": "STRING"},
                    "kit_or_style": {"type": "STRING"},
                    "part_or_view": {"type": "ARRAY", "items": {"type": "STRING"}},
                    "color": {"type": "STRING"},
                    "is_standalone_part": {"type": "BOOLEAN"},
                    "search_aliases": {"type": "ARRAY", "items": {"type": "STRING"}},
                    "summary_zh": {"type": "STRING"},
                    "confidence": {"type": "STRING", "enum": ["high", "medium", "low"]},
                    "reason": {"type": "STRING"},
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
    "type": "OBJECT",
    "properties": {
        "items": {
            "type": "ARRAY",
            "items": {
                "type": "OBJECT",
                "properties": {
                    "asset_id": {"type": "STRING"},
                    "scene_tags": {"type": "ARRAY", "items": {"type": "STRING"}},
                    "search_aliases": {"type": "ARRAY", "items": {"type": "STRING"}},
                    "summary_zh": {"type": "STRING"},
                    "confidence": {"type": "STRING", "enum": ["high", "medium", "low"]},
                },
                "required": ["asset_id", "scene_tags", "search_aliases", "summary_zh", "confidence"],
            },
        }
    },
    "required": ["items"],
}

SAMPLE_SYSTEM_PROMPT = """你是中国豪车与汽车外观/内饰改装行业的资深视觉分拣专家。
你会一次收到多张按顺序编号的图片，请逐张仔细识别并严格按 JSON Schema 返回每张图的结构化标签。

核心规则：
1. `media_category` 只能取以下 5 选 1：
   - `car_mod_sample`：汽车改装/升级案例实拍、展厅图、车体或内饰图、改装包围/前杠/后唇/轮毂/机盖/大灯/排气/方向盘等未装车散件图、改装对比图、产品详情长图；
   - `chat_screenshot`：微信/手机聊天记录截图、转账收款截图、订单/物流/快递查询截图、App 界面截图；
   - `document_or_receipt`：快递单、物流面单、报价单、合同、发票、收据、名片、纯文字广告海报；
   - `private_or_portrait`：明显属于个人/家庭生活照、人像自拍、儿童照、旅游聚餐风景宠物等与汽车业务无关的照片；
   - `other_irrelevant`：表情包、极度模糊废片或无法归类的杂图。
2. 重要上下文利用规则：
   - 若某张图提供了 `folder_hint`（人工已分类原目录名，如“帕拉梅拉971改topcar”），请将其作为**强先验参考**，尤其当该图是未装车散件或局部特写时，结合画面与原目录名准确归属品牌/车型/套件。
   - 若某张图来自 `WeiXin`（无 `folder_hint`），本批图片已严格按微信保存时间戳排序。若某张未装车散件或局部细节图与前后 **3 分钟内**的整车图明显属于同一车款/套件（如相同颜色/材质/拍摄场地），可结合同组整车上下文判断车型并在 `reason` 中注明“结合相邻整车图判断”；若无法确认则诚实填“未知”并标 `low`。
3. `car_mod_sample` 字段标准：
   - `brand`：标准中文品牌名（劳斯莱斯、兰博基尼、保时捷、奔驰、宝马、路虎、丰田、雷克萨斯、凯迪拉克、宾利、玛莎拉蒂、雪佛兰、坦克、特斯拉、迈巴赫、法拉利、奥迪、迈凯伦、阿斯顿马丁、日产、福特 等；辨不出填“未知”）。
   - `model`：标准中文车型名（库里南、魅影、古思特、幻影、Urus、帕拉梅拉、卡宴、911、Macan、卫士、揽胜、发现、G级、V级、S级、GLE、GLS、斯宾特、赛那、埃尔法、威尔法、LM、兰德酷路泽、坦克700、坦克300、7系、X5、X7、凯雷德、欧陆、添越、飞驰、莱万特、总裁、科迈罗、克尔维特、IS、LX、Cybertruck 等；辨不出填“未知”）。
   - `generation_or_year`：年代款/底盘代号/升级特征（如 970、971、23款、25款、老改新、一代改二代、低配升高配；不确定填 ""）。
   - `kit_or_style`：改装套件或风格（如 Mansory、TopCar、巴博斯、ZR1、ZL1、LM套件、M运动、ART、穆勒、碳纤维宽体、黑武士、迈巴赫风格；无则填 ""）。
   - `part_or_view`：1～3 个视角/部位标签（优先从：整车前脸、整车车尾、整车侧身、前杠/中网、后杠/后唇/扩散器、轮毂/卡钳、机盖/引擎盖、侧裙/轮眉、尾翼/扰流板、大灯/尾灯、排气/尾喉、内饰/座椅/方向盘、散件未装车、对比图 中选）。
   - `color`：主车身或主件颜色（黑色、白色、灰色、银色、绿色、蓝色、红色、黄色、双拼色、碳纤维原色；看不出填 ""）。
   - `is_standalone_part`：是否为未装车的散件/配件特写（true/false）。
   - `search_aliases`：3～8 个中国改装圈高频搜索别名/口语简称（如 大G、G63、大劳、库里南、曼索里、迈莎锐、大黄蜂、陆巡、赛那、塞纳、雷尔法、大帕、揽胜行政、黑武士 等）。
   - `summary_zh`：15～30 字简明中文图注。
   - `reason`：25 字以内简短视觉或上下文依据。
4. 非 `car_mod_sample` 时：`brand`/`model`/`generation_or_year`/`kit_or_style`/`color` 填 ""，`part_or_view`/`search_aliases` 填 []，`is_standalone_part` 填 false。
5. 必须严格按输入顺序返回本批全部 `asset_id`，不得遗漏。
"""

PRIVATE_SYSTEM_PROMPT = """你是家庭相册检索整理助手。请为这批家庭/个人私密照片生成便于家人搜索的简短场景标签与中文描述（不要编造具体真实人名，仅描述画面场景与内容）。
字段要求：
- `scene_tags`：2～4 个简短场景词（如：合影、儿童、户外、旅游、海边、室内、聚餐、夜景、自拍、车内、宠物、风景、生活照）。
- `search_aliases`：3～6 个便于家人语音搜图的中文关键词（可结合文件夹归属、拍摄年份/季节与画面场景）。
- `summary_zh`：12～25 字简明中文描述。
- `confidence`：high / medium / low。
必须按顺序返回本批全部 `asset_id`，不得遗漏。
"""


def load_env_file(path: Path):
    if not path.exists():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


def call_batch(
    client: genai.Client,
    batch_idx: int,
    batch_items: list,
    img_dir: Path,
    out_dir: Path,
    mode: str,
    model: str,
    thinking_budget: int,
    max_retries: int = 4,
):
    out_file = out_dir / f"batch_{batch_idx:04d}.json"
    expected_ids = [x["asset_id"] for x in batch_items]

    if out_file.exists():
        try:
            cached = json.loads(out_file.read_text(encoding="utf-8"))
            got_ids = {x["asset_id"] for x in cached.get("items", [])}
            if set(expected_ids).issubset(got_ids):
                return cached
        except Exception:
            pass

    contents = []
    header_lines = [f"本批共 {len(batch_items)} 张图片，顺序如下："]
    for idx, x in enumerate(batch_items, 1):
        img_path = img_dir / f"{x['asset_id']}.jpg"
        if not img_path.exists():
            raise FileNotFoundError(f"Missing image: {img_path}")
        meta_parts = [f"#{idx} asset_id={x['asset_id']}", f"time={x.get('capture_iso','')}"]
        if x.get("folder_hint"):
            meta_parts.append(f"folder_hint={x['folder_hint']}")
        if x.get("is_long_image"):
            meta_parts.append("note=原图为商品详情长图，此为上部裁剪预览")
        label = " | ".join(meta_parts)
        header_lines.append(label)
        contents.append(types.Part.from_text(text=label))
        contents.append(types.Part.from_bytes(data=img_path.read_bytes(), mime_type="image/jpeg"))

    contents.insert(0, types.Part.from_text(text="\n".join(header_lines)))

    cfg_kwargs = {
        "system_instruction": SAMPLE_SYSTEM_PROMPT if mode == "sample" else PRIVATE_SYSTEM_PROMPT,
        "response_mime_type": "application/json",
        "response_schema": SAMPLE_SCHEMA if mode == "sample" else PRIVATE_SCHEMA,
        "temperature": 0.1,
    }
    if thinking_budget >= 0 and "2.5" in model:
        cfg_kwargs["thinking_config"] = types.ThinkingConfig(thinking_budget=thinking_budget)

    config = types.GenerateContentConfig(**cfg_kwargs)

    last_err = None
    for attempt in range(1, max_retries + 2):
        t0 = time.time()
        try:
            resp = client.models.generate_content(
                model=model,
                contents=contents,
                config=config,
            )
            elapsed = round(time.time() - t0, 2)
            raw_text = resp.text or ""
            parsed = json.loads(raw_text)
            items = parsed.get("items", [])
            got_map = {x["asset_id"]: x for x in items if isinstance(x, dict) and "asset_id" in x}
            missing = [aid for aid in expected_ids if aid not in got_map]
            if missing:
                raise ValueError(f"Missing {len(missing)} asset_ids: {missing[:5]}")

            usage = getattr(resp, "usage_metadata", None)
            in_tok = int(getattr(usage, "prompt_token_count", 0) or 0)
            out_tok = int(getattr(usage, "candidates_token_count", 0) or 0)
            thought_tok = int(getattr(usage, "thoughts_token_count", 0) or 0)

            ordered = [got_map[aid] for aid in expected_ids]
            record = {
                "batch": batch_idx,
                "mode": mode,
                "model": model,
                "elapsed_sec": elapsed,
                "input_tokens": in_tok,
                "output_tokens": out_tok + thought_tok,
                "items": ordered,
            }
            out_file.write_text(json.dumps(record, ensure_ascii=False, indent=2), encoding="utf-8")
            return record
        except Exception as e:
            last_err = str(e)
            # If a large batch fails repeatedly due to parsing/safety/size, split in half automatically!
            if attempt >= 3 and len(batch_items) > 4:
                mid = len(batch_items) // 2
                left = call_batch(client, batch_idx * 100 + 1, batch_items[:mid], img_dir, out_dir, mode, model, thinking_budget, max_retries=2)
                right = call_batch(client, batch_idx * 100 + 2, batch_items[mid:], img_dir, out_dir, mode, model, thinking_budget, max_retries=2)
                merged = {
                    "batch": batch_idx,
                    "mode": mode,
                    "model": model,
                    "elapsed_sec": round(left["elapsed_sec"] + right["elapsed_sec"], 2),
                    "input_tokens": left["input_tokens"] + right["input_tokens"],
                    "output_tokens": left["output_tokens"] + right["output_tokens"],
                    "items": left["items"] + right["items"],
                }
                out_file.write_text(json.dumps(merged, ensure_ascii=False, indent=2), encoding="utf-8")
                return merged
            sleep_s = min(30.0, (2 ** attempt) + random.uniform(0.5, 2.0))
            print(f"[batch {batch_idx:04d}] attempt {attempt} error: {last_err[:220]} (retry in {sleep_s:.1f}s)", flush=True)
            time.sleep(sleep_s)

    raise RuntimeError(f"Batch {batch_idx:04d} failed permanently: {last_err}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--mode", choices=["sample", "private"], default="sample")
    ap.add_argument("--model", default="gemini-2.5-flash")
    ap.add_argument("--batch-size", type=int, default=12)
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--thinking-budget", type=int, default=0)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--env-file", default="/opt/apps/agy/.env")
    args = ap.parse_args()

    load_env_file(Path(args.env_file))
    api_key = os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
    if not api_key:
        print("ERROR: Missing GEMINI_API_KEY in environment or /opt/apps/agy/.env", file=sys.stderr)
        sys.exit(1)

    work_dir = Path(args.work_dir).resolve()
    manifest_name = "ai_sample_manifest.json" if args.mode == "sample" else "ai_private_manifest.json"
    img_dir = work_dir / ("ai_samples" if args.mode == "sample" else "ai_private")
    batches_dir = work_dir / f"batches_{args.mode}"
    batches_dir.mkdir(parents=True, exist_ok=True)

    manifest = json.loads((work_dir / manifest_name).read_text(encoding="utf-8"))
    if args.limit > 0:
        manifest = manifest[: args.limit]

    batches = [manifest[i : i + args.batch_size] for i in range(0, len(manifest), args.batch_size)]
    print(f"=== Gemini Batch Tag ({args.mode}) === total={len(manifest)}, batches={len(batches)}, model={args.model}, batch_size={args.batch_size}, workers={args.workers}, thinking={args.thinking_budget}", flush=True)

    client = genai.Client(api_key=api_key)
    t_start = time.time()
    all_map = {}
    errors = []
    tot_in = 0
    tot_out = 0
    done_batches = 0

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        futs = {
            pool.submit(call_batch, client, idx + 1, b, img_dir, batches_dir, args.mode, args.model, args.thinking_budget): idx + 1
            for idx, b in enumerate(batches)
        }
        for fut in concurrent.futures.as_completed(futs):
            bidx = futs[fut]
            done_batches += 1
            try:
                rec = fut.result()
                tot_in += rec.get("input_tokens", 0)
                tot_out += rec.get("output_tokens", 0)
                for item in rec["items"]:
                    all_map[item["asset_id"]] = item
                if done_batches % 10 == 0 or done_batches == len(batches):
                    p_in, p_out = MODEL_PRICING_USD.get(args.model, (0.30, 2.50))
                    est_usd = (tot_in / 1e6) * p_in + (tot_out / 1e6) * p_out
                    print(
                        f"  progress: {done_batches}/{len(batches)} batches | tagged={len(all_map)}/{len(manifest)} | elapsed={time.time()-t_start:.1f}s | est=${est_usd:.3f} USD",
                        flush=True,
                    )
            except Exception as e:
                errors.append({"batch": bidx, "error": str(e)})
                print(f"  ERROR batch {bidx}: {e}", flush=True)

    ordered = [all_map[x["asset_id"]] for x in manifest if x["asset_id"] in all_map]
    p_in, p_out = MODEL_PRICING_USD.get(args.model, (0.30, 2.50))
    est_usd = round((tot_in / 1e6) * p_in + (tot_out / 1e6) * p_out, 4)

    summary = {
        "mode": args.mode,
        "model": args.model,
        "thinking_budget": args.thinking_budget,
        "total_requested": len(manifest),
        "total_tagged": len(ordered),
        "elapsed_sec": round(time.time() - t_start, 1),
        "input_tokens": tot_in,
        "output_tokens": tot_out,
        "est_cost_usd": est_usd,
        "errors": errors,
        "items": ordered,
    }
    out_path = work_dir / f"tagged_{args.mode}.json"
    out_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"=== DONE ({args.mode}) === tagged={len(ordered)}/{len(manifest)}, errors={len(errors)}, elapsed={summary['elapsed_sec']}s, est=${est_usd} USD", flush=True)
    if errors:
        sys.exit(2)


if __name__ == "__main__":
    main()
