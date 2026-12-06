#!/usr/bin/env python3
"""
V2 Stage-3 Pluggable Async AI Tagging Worker (Channel A: Free Ultra AGY Vision on Singapore GCP).

Zero-waste polling daemon:
- Polls Guangzhou GET /api/tagging/status every --poll-sec (default 15s)
- When pending == 0, sleeps immediately with 0 AGY calls & 0 quota usage
- When pending > 0, checks `agy usage` quota guard, claims up to --batch-size items,
  downloads crisp images / video JPEG keyframes into a temp directory, tags universal
  scenes + visible OCR text + memes/anime + automotive modification parts via AGY CLI,
  and applies results back to Guangzhou via POST /api/tagging/apply.

Configuration is loaded strictly from environment variables or --env-file (never hardcoded):
  PM_SERVER_URL      e.g. http://your-server
  PM_API_TOKEN       dedicated PM_TAGGER_TOKEN (recommended) or owner API token
  PM_TAGGER_MODEL    default: gemini-4-carbon-low
  PM_POLL_SEC        default: 15
  PM_BATCH_SIZE      default: 8
  PM_MIN_FIVE_HOUR   default: 15
  PM_MIN_WEEKLY      default: 10
  PM_WORKER_ID       default: sg-agy-v2
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

AGY_BIN = os.environ.get("AGY_BIN", "/home/ubuntu/.local/bin/agy")

TAGGING_SCHEMA = {
    "type": "object",
    "properties": {
        "items": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "task_key": {"type": "string"},
                    "category": {
                        "type": "string",
                        "enum": [
                            "car_mod_sample",
                            "meme_or_sticker",
                            "anime_or_illustration",
                            "product_or_part",
                            "chat_screenshot",
                            "document_or_receipt",
                            "portrait_or_life",
                            "scene_or_pet",
                            "other",
                        ],
                    },
                    "brand": {"type": "string"},
                    "model": {"type": "string"},
                    "year": {"type": "string"},
                    "kit": {"type": "string"},
                    "parts": {"type": "array", "items": {"type": "string"}},
                    "color": {"type": "string"},
                    "standalone": {"type": "boolean"},
                    "ocr_text": {"type": "string"},
                    "aliases": {"type": "array", "items": {"type": "string"}},
                    "summary": {"type": "string"},
                    "confidence": {"type": "string", "enum": ["high", "medium", "low"]},
                },
                "required": [
                    "task_key",
                    "category",
                    "brand",
                    "model",
                    "year",
                    "kit",
                    "parts",
                    "color",
                    "standalone",
                    "ocr_text",
                    "aliases",
                    "summary",
                    "confidence",
                ],
            },
        }
    },
    "required": ["items"],
}

UNIVERSAL_TAG_PROMPT = """你是一个通用个人云图库与豪车改装行业兼具的视觉识别与搜索打标专家。
请用 read_file 工具并行读取下方全部 {count} 张本地图片（不要遗漏任何一张），为每一张生成便于用户日常微信语音和关键词搜索的精准中文标签，并严格按照 JSON Schema 输出全部 {count} 条结果：

待识别清单：
{file_list}

核心打标要求（兼顾日常图库与汽车改装两类场景）：
1. `task_key`：必须原样抄回清单中给出的 `task_key`（不要改写）。
2. `category` 9 选 1：
   - `car_mod_sample`：整车实拍、汽车改装包围/前杠/后唇/中网/机盖/大灯/尾灯/轮毂/卡钳/饰条/内饰/方向盘/排气等汽车零部件或配件；
   - `meme_or_sticker`：表情包、梗图、带文字吐槽图、Q版可爱表情、动图表情；
   - `anime_or_illustration`：二次元动漫角色、插画、游戏立绘、手办/玩偶；
   - `product_or_part`：非汽车类商品、日用品、数码配件、工具等实物；
   - `chat_screenshot`：微信/QQ 聊天记录截图、App 界面截图、订单截图；
   - `document_or_receipt`：发票、报价单、快递单、合同、纯文字文档/海报；
   - `portrait_or_life`：人像自拍、家庭生活照、聚会合照；
   - `scene_or_pet`：风景、建筑、美食、宠物动物、街拍；
   - `other`：其它内容。
3. **`ocr_text`（极其重要！）**：
   - 若图片内有清晰可见的中文、英文或数字文字（尤其是表情包台词、梗图文字、截图标题、产品型号、年份等），请完整准确地抄录在 `ocr_text` 中；无文字则填空串 `""`。
4. **汽车改装字段**（仅当画面是汽车或汽车零部件时填写，否则全部填空串 `""`、`standalone: false`）：
   - `brand`：标准中文品牌名（如 劳斯莱斯/兰博基尼/保时捷/奔驰/宝马/路虎/丰田/雷克萨斯/宾利/玛莎拉蒂/雪佛兰/特斯拉/迈巴赫/奥迪/法拉利 等；看不出具体品牌时填空串 `""`）。
   - `model`：标准中文车型名（如 库里南/Urus/帕拉梅拉/卡宴/揽胜/卫士/G级/赛那/埃尔法/LM/7系/莱万特/科迈罗 等；看不出填空串 `""`）。
   - `year`：年代款或底盘代号（不确定填空串 `""`）。
   - `kit`：套件或风格（如 Mansory/TopCar/巴博斯/黑武士/碳纤维；无则填空串 `""`）。
   - `standalone`：若是未装车的拆散汽车配件/大灯总成/饰条/中网/轮毂等填 `true`，否则填 `false`。
5. **`parts`（3～6 个高区分度中文核心标签）**：
   - 汽车类填部位/类型（如 `大灯`、`车灯总成`、`碳纤维饰条`、`前杠`、`散件未装车`）；
   - 表情包/动漫/日常类填画面核心主体、动作与情绪（如 `表情包`、`紫发猫耳`、`捧书`、`蓝发女仆`、`敲键盘`、`小猪`、`端碗`、`二次元`）。
6. **`color`**：主视觉颜色（如 `黑色`、`白色`、`紫色`、`蓝色`、`橙色`、`粉色`；不明显填空串 `""`）。
7. **`aliases`（6～12 个高命中检索词）**：
   - 站在用户日常在微信发图搜索的角度，列出最容易脱口而出的中文搜索词、口语简称、图上文字里的关键词、画面动物/人物/物品名（如表情包上的关键短语、角色发色特征、`大灯`、`车灯`、`配件`、`塑料膜`、`小猪成长` 等）。
8. **`summary`（15～45 字自然中文描述）**：
   - 一句话直观说清图里是什么（若是视频帧可说明是视频画面），例如「紫发猫耳二次元表情包，捧着书本写着“如何装糖哄用户开心”」或「未装车圆形汽车大灯总成实物特写（带透明防尘包装袋）」。
"""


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


def http_json(url: str, token: str, method: str = "GET", payload=None, timeout: int = 25):
    headers = {"X-API-Token": token, "User-Agent": "qbb-v2-tagger/1.0"}
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def download_media(url: str, token: str, dest_base: Path, timeout: int = 35) -> Path:
    req = urllib.request.Request(url, headers={"X-API-Token": token, "User-Agent": "qbb-v2-tagger/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        ctype = (resp.headers.get("Content-Type") or "image/jpeg").lower().split(";")[0].strip()
        ext = {
            "image/jpeg": ".jpg",
            "image/jpg": ".jpg",
            "image/png": ".png",
            "image/webp": ".webp",
            "image/gif": ".gif",
        }.get(ctype, ".jpg")
        dest = dest_base.with_suffix(ext)
        dest.write_bytes(resp.read())
        return dest


def get_gemini_quota():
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
        raise ValueError("Empty stdout from agy")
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
        raise ValueError(f"Unparseable stdout: {text[:260]}")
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
    raise ValueError(f"No items array found: {text[:260]}")


def invoke_agy_batch(tasks: list, tmp_dir: Path, schema_path: Path, model: str, timeout_s: int = 150) -> dict:
    lines = []
    for idx, t in enumerate(tasks, 1):
        kind_note = {
            "video": "视频抽帧缩略图（请识别视频画面内容与配件/场景）",
            "gif": "GIF动图缩略图（请识别表情包角色、动作与文字）",
        }.get(t["media_kind"], "图片")
        lines.append(
            f"- #{idx} task_key={t['task_key']} | file={t['local_file']} | type={kind_note} "
            f"| folder={t.get('folder') or '未分类'} | orig_name={t.get('orig_name') or ''}"
        )

    prompt = UNIVERSAL_TAG_PROMPT.format(count=len(tasks), file_list="\n".join(lines))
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
        str(tmp_dir),
        "--disable-slash-commands",
        "--dangerously-skip-permissions",
        "--print-timeout",
        f"{timeout_s}s",
    ]
    t0 = time.time()
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout_s + 25, cwd=str(tmp_dir))
    elapsed = round(time.time() - t0, 1)
    if proc.returncode != 0:
        raise RuntimeError(f"agy rc={proc.returncode} err={proc.stderr[:220]} out={proc.stdout[:180]}")
    items = extract_items_json(proc.stdout)
    out_map = {}
    for it in items:
        if isinstance(it, dict) and it.get("task_key"):
            out_map[str(it["task_key"])] = it
    print(f"[v2-tagger] agy OK in {elapsed}s: got {len(out_map)}/{len(tasks)} items", flush=True)
    return out_map


def process_one_cycle(server_url: str, token: str, model: str, batch_size: int, worker_id: str, min_fh: int, min_wk: int) -> int:
    status = http_json(f"{server_url}/api/tagging/status", token)
    pending = int(status.get("pending", 0))
    if pending <= 0:
        return 0

    wk, fh = get_gemini_quota()
    if (fh is not None and fh < min_fh) or (wk is not None and wk < min_wk):
        print(f"[v2-tagger] QUOTA GUARD active (wk={wk}%, 5h={fh}%), deferring {pending} pending items.", flush=True)
        return 0

    claim_resp = http_json(
        f"{server_url}/api/tagging/claim",
        token,
        method="POST",
        payload={"limit": batch_size, "worker_id": worker_id},
    )
    claimed = claim_resp.get("items") or []
    if not claimed:
        return 0

    print(f"[v2-tagger] Claimed {len(claimed)} item(s) (pending={pending}, quota wk={wk}% 5h={fh}%)", flush=True)
    tmp_dir = Path(tempfile.mkdtemp(prefix="qbb_v2_tag_"))
    try:
        schema_path = tmp_dir / "schema.json"
        schema_path.write_text(json.dumps(TAGGING_SCHEMA, ensure_ascii=False), encoding="utf-8")

        ready_tasks = []
        results = []
        for idx, item in enumerate(claimed):
            task_key = f"{item['library_id']}::{item['id']}"
            media_url = f"{server_url}{item['media_url']}"
            try:
                local_file = download_media(media_url, token, tmp_dir / f"item_{idx}_{item['id']}")
                if local_file.stat().st_size < 32:
                    raise ValueError("Downloaded media file too small")
                ready_tasks.append({**item, "task_key": task_key, "local_file": str(local_file)})
            except Exception as e:
                print(f"[v2-tagger] Media download failed for {task_key}: {e}", flush=True)
                results.append({"library_id": item["library_id"], "id": item["id"], "status": "failed", "error": f"download: {e}"})

        if ready_tasks:
            try:
                tagged_map = invoke_agy_batch(ready_tasks, tmp_dir, schema_path, model)
            except Exception as e:
                print(f"[v2-tagger] Batch failed ({e}); bisecting or falling back per-item...", flush=True)
                tagged_map = {}
                for single in ready_tasks:
                    try:
                        sub = invoke_agy_batch([single], tmp_dir, schema_path, model, timeout_s=90)
                        tagged_map.update(sub)
                    except Exception as se:
                        print(f"[v2-tagger] Single item failed {single['task_key']}: {se}", flush=True)
                        results.append({
                            "library_id": single["library_id"],
                            "id": single["id"],
                            "status": "failed",
                            "error": str(se)[:180],
                        })

            failed_keys = {f"{r['library_id']}::{r['id']}" for r in results}
            for t in ready_tasks:
                tk = t["task_key"]
                if tk in failed_keys:
                    continue
                res_obj = tagged_map.get(tk)
                if not res_obj:
                    results.append({
                        "library_id": t["library_id"],
                        "id": t["id"],
                        "status": "failed",
                        "error": "missing in model output",
                    })
                    continue
                results.append({
                    "library_id": t["library_id"],
                    "id": t["id"],
                    "status": "done",
                    "category": res_obj.get("category", "other"),
                    "brand": res_obj.get("brand", ""),
                    "model": res_obj.get("model", ""),
                    "year": res_obj.get("year", ""),
                    "kit": res_obj.get("kit", ""),
                    "parts": res_obj.get("parts") or [],
                    "color": res_obj.get("color", ""),
                    "standalone": bool(res_obj.get("standalone", False)),
                    "ocr_text": res_obj.get("ocr_text", ""),
                    "aliases": res_obj.get("aliases") or [],
                    "summary": res_obj.get("summary", ""),
                    "confidence": res_obj.get("confidence", "medium"),
                })

        if results:
            apply_resp = http_json(
                f"{server_url}/api/tagging/apply",
                token,
                method="POST",
                payload={"model": model, "results": results},
            )
            print(f"[v2-tagger] Applied results: {apply_resp}", flush=True)
        return len(claimed)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description="PictureManager V2 Stage-3 Async AI Tagging Worker")
    ap.add_argument("--env-file", default="/opt/apps/picturemanager/v2_tagger/.env")
    ap.add_argument("--once", action="store_true", help="Run until queue is empty once and exit")
    args = ap.parse_args()

    load_env_file(Path(args.env_file))
    server_url = (os.environ.get("PM_SERVER_URL") or "").strip().rstrip("/")
    token = (os.environ.get("PM_TAGGER_TOKEN") or os.environ.get("PM_API_TOKEN") or "").strip()
    model = (os.environ.get("PM_TAGGER_MODEL") or "gemini-4-carbon-low").strip()
    poll_sec = max(5, int(os.environ.get("PM_POLL_SEC") or 15))
    batch_size = max(1, min(20, int(os.environ.get("PM_BATCH_SIZE") or 8)))
    min_fh = int(os.environ.get("PM_MIN_FIVE_HOUR") or 15)
    min_wk = int(os.environ.get("PM_MIN_WEEKLY") or 10)
    worker_id = (os.environ.get("PM_WORKER_ID") or "sg-agy-v2").strip()

    if not server_url or not token:
        print("FATAL: PM_SERVER_URL and PM_TAGGER_TOKEN (or PM_API_TOKEN) must be configured.", file=sys.stderr)
        sys.exit(2)

    print(f"[v2-tagger] Started worker={worker_id} model={model} poll={poll_sec}s batch={batch_size} once={args.once}", flush=True)

    while True:
        try:
            processed = process_one_cycle(server_url, token, model, batch_size, worker_id, min_fh, min_wk)
            if args.once:
                if processed == 0:
                    break
                continue
            time.sleep(2 if processed > 0 else poll_sec)
        except urllib.error.HTTPError as he:
            print(f"[v2-tagger] HTTP error {he.code}: {he.reason}", flush=True)
            if args.once:
                sys.exit(1)
            time.sleep(max(poll_sec, 20))
        except Exception as e:
            print(f"[v2-tagger] Loop error: {e}", flush=True)
            if args.once:
                sys.exit(1)
            time.sleep(max(poll_sec, 20))


if __name__ == "__main__":
    main()
