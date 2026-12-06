#!/usr/bin/env python3
"""
PictureManager V3 Zero-AGY-Quota Gemini Web Vision Tagger (GemLatch-compatible Chrome CDP Companion).

Consumes ZERO Antigravity (AGY) API/CLI quota by feeding 2x2 numbered high-res image grids
to the user's own signed-in Gemini Web Chrome profile over loopback-only Chrome DevTools Protocol
(127.0.0.1:9222), then writing structured Chinese search tags back to Guangzhou via PM_TAGGER_TOKEN.

Compliance & Safety Guardrails (identical to GemLatch):
- Loopback-only CDP (127.0.0.1 / localhost strictly enforced; rejects remote hosts)
- Never reads or exports cookies, passwords, or OAuth tokens
- Never bypasses or auto-solves login walls, CAPTCHAs, or rate-limit notices (immediately pauses
  with NEEDS_HUMAN status until the user resolves it manually via SSH-tunneled noVNC)
- Politely yields if a local GemLatch gateway (127.0.0.1:3006) has an active delegated coding task
- Gentle pacing (--cooldown-sec, --new-chat-every) to protect the user's personal Google account

Configuration via environment variables or --env-file (never hardcoded):
  PM_SERVER_URL        Guangzhou API base URL
  PM_TAGGER_TOKEN      Least-privilege token restricted to /api/tagging/*
  PM_CDP_HOST          default: 127.0.0.1 (must be loopback)
  PM_CDP_PORT          default: 9222
  PM_GEMLATCH_PORT     default: 3006 (optional busy-yield check)
  PM_GRID_SIZE         default: 4 (1..4 images per Gemini Web turn)
  PM_POLL_SEC          default: 15
  PM_COOLDOWN_SEC      default: 18
  PM_NEW_CHAT_EVERY    default: 12
  PM_TURN_TIMEOUT_SEC  default: 150
  PM_WORKER_ID         default: sg-web-v3
"""
import argparse
import base64
import contextlib
import json
import os
import re
import shutil
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

try:
    import fcntl
except ImportError:
    fcntl = None

from PIL import Image, ImageDraw, ImageFont, ImageOps

try:
    import websocket  # websocket-client
except ImportError:
    websocket = None


ALLOWED_CATEGORIES = {
    "car_mod_sample",
    "meme_or_sticker",
    "anime_or_illustration",
    "product_or_part",
    "chat_screenshot",
    "document_or_receipt",
    "portrait_or_life",
    "scene_or_pet",
    "other",
}

PROFILE_HINTS = {
    "car_mod": (
        "这组照片属于汽车改装相册：凡是整车实拍、汽车改装包围、独立拆散的汽车配件/车标/贴纸/轮毂/卡钳/大灯/内饰件，"
        "category 请统一填写 car_mod_sample（只有纯聊天截图、纯发票单据、纯家庭人像生活照或纯表情包才选其他分类）；"
        "并尽量辨认汽车品牌、车型、年代款、改装套件（如 Mansory/巴博斯/AMG/TopCar/黑武士/碳纤维等）、"
        "改装部位（前杠/中网/机盖/大灯/尾灯/轮毂/卡钳/尾翼/排气/内饰/车标等）及是否为未装车配件（standalone）。"
    ),
    "meme": (
        "这组图片属于表情包与梗图相册，请把图里清晰可见的文字完整抄到 ocr_text，"
        "并在 parts 与 aliases 里写出角色特征、动作、情绪和常用简称。"
    ),
    "universal": (
        "请辨认每张图的主要画面（如汽车/配件、表情包/插画、商品、截图、文档或生活风景），"
        "如果图里有清晰文字请完整抄录到 ocr_text。"
    ),
}

BASE_PROMPT = """请帮我识别我上传的图片{grid_desc}，按编号整理成 JSON 方便我检索自己的个人相册。

{profile_hint}

编号清单（共 {count} 张）：
{slot_list}

每条记录包含这些字段：
- slot：编号整数（1 到 {count}）
- task_key：对应上面清单里的编号标识
- category：从以下分类选一个：car_mod_sample、meme_or_sticker、anime_or_illustration、product_or_part、chat_screenshot、document_or_receipt、portrait_or_life、scene_or_pet、other
- brand / model / year / kit：画面是汽车或汽车配件时填中文品牌、车型、年份、套件名，否则填 ""
- standalone：未装车的单独汽车配件填 true，否则填 false
- parts：3 到 6 个中文关键词（配件部位或画面主体/动作/情绪）
- color：主色调中文名，不明显填 ""
- ocr_text：图中清晰可见的全部中英文或数字文字，没有则填 ""
- aliases：6 到 10 个日常搜图容易用到的中文简称或图内短语
- summary：15 到 40 字的简洁中文一句话描述
- confidence："high"、"medium" 或 "low"

请直接返回一个 ```json 代码块，顶层结构为 {{"items": [...]}}，包含全部 {count} 条结果。"""


class NeedsHumanError(RuntimeError):
    """Raised when login wall, CAPTCHA, or Gemini Web rate limit requires manual attention."""


class CdpUnavailableError(RuntimeError):
    """Raised when loopback Chrome CDP endpoint is unreachable."""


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


def assert_loopback_host(host: str):
    h = (host or "").strip().lower()
    if h not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError(f"Refusing non-loopback CDP host: {host!r}")


def http_json(url: str, token: str = "", method: str = "GET", payload=None, timeout: int = 25):
    headers = {"User-Agent": "qbb-web-tagger/1.0"}
    if token:
        headers["X-API-Token"] = token
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def download_media(url: str, token: str, dest_base: Path, timeout: int = 40) -> Path:
    req = urllib.request.Request(url, headers={"X-API-Token": token, "User-Agent": "qbb-web-tagger/1.0"})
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


def is_gemlatch_busy(gemlatch_port: int) -> bool:
    if gemlatch_port <= 0:
        return False
    try:
        st = http_json(f"http://127.0.0.1:{gemlatch_port}/local/task/status", timeout=2)
        active = st.get("active_task") or st.get("task")
        if isinstance(active, dict) and active.get("status") in ("pending", "running", "in_progress"):
            return True
    except Exception:
        pass
    return False


def _load_badge_font(size: int):
    for fp in (
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc",
        "C:\\Windows\\Fonts\\arialbd.ttf",
    ):
        if Path(fp).exists():
            try:
                return ImageFont.truetype(fp, size)
            except Exception:
                pass
    return ImageFont.load_default()


def compose_batch_grid(image_paths: list, out_path: Path) -> Path:
    """
    Composes 1..4 images into a crisp numbered JPEG for single-turn Gemini Web vision tagging.
    - 1 image: single resized image (max 1536px) with no watermark overlap
    - 2 images: 2x1 horizontal split (2048x1048) with #1 / #2 red-white corner pills
    - 3..4 images: 2x2 grid (2048x2048) with #1..#4 red-white corner pills
    """
    n = len(image_paths)
    if n <= 0 or n > 4:
        raise ValueError(f"compose_batch_grid expects 1..4 images, got {n}")

    imgs = []
    for p in image_paths:
        with Image.open(p) as im:
            im = ImageOps.exif_transpose(im)
            if im.mode != "RGB":
                bg = Image.new("RGB", im.size, (18, 20, 26))
                rgba = im.convert("RGBA")
                bg.paste(rgba, mask=rgba.split()[3])
                im = bg
            imgs.append(im.copy())

    if n == 1:
        im = imgs[0]
        max_side = 1536
        if max(im.size) > max_side:
            im.thumbnail((max_side, max_side), Image.Resampling.LANCZOS)
        im.save(out_path, format="JPEG", quality=90, optimize=True)
        return out_path

    cols = 2
    rows = 1 if n == 2 else 2
    pad = 14
    tile = 700
    canvas_w = cols * tile + (cols + 1) * pad
    canvas_h = rows * tile + (rows + 1) * pad
    canvas = Image.new("RGB", (canvas_w, canvas_h), (14, 16, 22))
    draw = ImageDraw.Draw(canvas)
    font = _load_badge_font(42)

    for idx, im in enumerate(imgs):
        r = idx // cols
        c = idx % cols
        x0 = pad + c * (tile + pad)
        y0 = pad + r * (tile + pad)
        draw.rectangle([x0 - 2, y0 - 2, x0 + tile + 1, y0 + tile + 1], outline=(56, 68, 92), width=2)
        fit = im.copy()
        fit.thumbnail((tile, tile), Image.Resampling.LANCZOS)
        ox = x0 + (tile - fit.width) // 2
        oy = y0 + (tile - fit.height) // 2
        canvas.paste(fit, (ox, oy))

        label = f"#{idx + 1}"
        bx0, by0 = x0 + 10, y0 + 10
        bx1, by1 = bx0 + 86, by0 + 58
        draw.rounded_rectangle([bx0, by0, bx1, by1], radius=12, fill=(220, 38, 38), outline=(255, 255, 255), width=3)
        draw.text((bx0 + 15, by0 + 6), label, fill=(255, 255, 255), font=font)

    canvas.save(out_path, format="JPEG", quality=86, optimize=True)
    return out_path


def extract_items_json(raw_text: str, tasks: list) -> dict:
    """Extracts and normalizes { 'items': [...] } from Gemini Web's markdown/plain reply."""
    text = (raw_text or "").strip()
    if not text:
        raise ValueError("Empty Gemini Web response")

    candidates = []
    for m in re.finditer(r"```(?:json)?\s*(\{.*?\})\s*```", text, re.S | re.I):
        candidates.append(m.group(1))
    i1, i2 = text.find("{"), text.rfind("}")
    if i1 != -1 and i2 > i1:
        candidates.append(text[i1 : i2 + 1])

    parsed = None
    for cand in candidates:
        try:
            obj = json.loads(cand)
            if isinstance(obj, dict) and isinstance(obj.get("items"), list):
                parsed = obj["items"]
                break
        except json.JSONDecodeError:
            continue

    if parsed is None:
        raise ValueError(f"No valid items JSON found in reply: {text[:240]}")

    valid_keys = {t["task_key"] for t in tasks}
    slot_to_key = {idx + 1: t["task_key"] for idx, t in enumerate(tasks)}
    out_map = {}

    for pos, raw_item in enumerate(parsed):
        if not isinstance(raw_item, dict):
            continue
        tk = str(raw_item.get("task_key") or "").strip()
        if tk not in valid_keys:
            slot = raw_item.get("slot")
            if isinstance(slot, str) and slot.lstrip("#").isdigit():
                slot = int(slot.lstrip("#"))
            if isinstance(slot, int) and slot in slot_to_key:
                tk = slot_to_key[slot]
            elif len(parsed) == len(tasks) and (pos + 1) in slot_to_key:
                tk = slot_to_key[pos + 1]
            else:
                continue

        cat = str(raw_item.get("category") or "other").strip()
        if cat not in ALLOWED_CATEGORIES:
            cat = "other"
        conf = str(raw_item.get("confidence") or "medium").strip().lower()
        if conf not in ("high", "medium", "low"):
            conf = "medium"

        parts = raw_item.get("parts")
        if not isinstance(parts, list):
            parts = []
        aliases = raw_item.get("aliases")
        if not isinstance(aliases, list):
            aliases = []

        out_map[tk] = {
            "task_key": tk,
            "category": cat,
            "brand": str(raw_item.get("brand") or "").strip(),
            "model": str(raw_item.get("model") or "").strip(),
            "year": str(raw_item.get("year") or "").strip(),
            "kit": str(raw_item.get("kit") or "").strip(),
            "parts": [str(x).strip() for x in parts if str(x).strip()][:12],
            "color": str(raw_item.get("color") or "").strip(),
            "standalone": bool(raw_item.get("standalone", False)),
            "ocr_text": str(raw_item.get("ocr_text") or "").strip(),
            "aliases": [str(x).strip() for x in aliases if str(x).strip()][:20],
            "summary": str(raw_item.get("summary") or "").strip(),
            "confidence": conf,
        }
    return out_map


class GeminiWebCdpSession:
    """Minimal loopback-only Chrome CDP driver for native Gemini Web vision tagging."""

    def __init__(self, host: str = "127.0.0.1", port: int = 9222):
        assert_loopback_host(host)
        if websocket is None:
            raise RuntimeError("Missing python3-websocket (websocket-client)")
        self.host = host
        self.port = int(port)
        self.base_http = f"http://{self.host}:{self.port}"
        self.ws = None
        self._msg_id = 0
        self._events = []

    def _list_targets(self) -> list:
        try:
            with urllib.request.urlopen(f"{self.base_http}/json/list", timeout=5) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as e:
            raise CdpUnavailableError(f"Cannot reach Chrome CDP at {self.base_http}: {e}") from e

    def _open_new_tab(self, url: str) -> dict:
        enc = urllib.parse.quote(url, safe=":/?&=%")
        req = urllib.request.Request(f"{self.base_http}/json/new?{enc}", method="PUT")
        try:
            with urllib.request.urlopen(req, timeout=8) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception:
            with urllib.request.urlopen(f"{self.base_http}/json/new?{enc}", timeout=8) as resp:
                return json.loads(resp.read().decode("utf-8"))

    def connect(self, ensure_gemini_tab: bool = True):
        targets = self._list_targets()
        page = None
        for t in targets:
            if t.get("type") == "page" and "gemini.google.com" in (t.get("url") or ""):
                page = t
                break
        if page is None and ensure_gemini_tab:
            page = self._open_new_tab("https://gemini.google.com/app")
            time.sleep(3.0)
        if page is None:
            for t in targets:
                if t.get("type") == "page" and t.get("webSocketDebuggerUrl"):
                    page = t
                    break
        if not page or not page.get("webSocketDebuggerUrl"):
            raise CdpUnavailableError("No attachable Chrome page tab found")

        ws_url = page["webSocketDebuggerUrl"]
        parsed = urllib.parse.urlparse(ws_url)
        assert_loopback_host(parsed.hostname or "")
        self.close()
        self.ws = websocket.create_connection(ws_url, timeout=20, suppress_origin=True)
        self.call("Page.enable")
        self.call("Runtime.enable")
        self.call("DOM.enable")
        return page

    def close(self):
        if self.ws is not None:
            try:
                self.ws.close()
            except Exception:
                pass
            self.ws = None

    def call(self, method: str, params: dict = None, timeout: float = 20.0) -> dict:
        if self.ws is None:
            raise CdpUnavailableError("CDP WebSocket not connected")
        self._msg_id += 1
        mid = self._msg_id
        self.ws.settimeout(timeout)
        self.ws.send(json.dumps({"id": mid, "method": method, "params": params or {}}))
        deadline = time.time() + timeout
        while time.time() < deadline:
            raw = self.ws.recv()
            msg = json.loads(raw)
            if msg.get("id") == mid:
                if "error" in msg:
                    raise RuntimeError(f"CDP {method} failed: {msg['error']}")
                return msg.get("result") or {}
            elif "method" in msg:
                self._events.append(msg)
                if len(self._events) > 200:
                    self._events = self._events[-100:]
        raise TimeoutError(f"CDP call {method} timed out")

    def eval_js(self, expr: str, await_promise: bool = False):
        res = self.call(
            "Runtime.evaluate",
            {
                "expression": expr,
                "returnByValue": True,
                "awaitPromise": await_promise,
            },
        )
        if "exceptionDetails" in res:
            raise RuntimeError(f"JS exception: {res['exceptionDetails']}")
        return (res.get("result") or {}).get("value")

    def probe(self) -> dict:
        js = r"""(() => {
            const url = location.href || '';
            const title = document.title || '';
            const readyState = document.readyState || '';
            const bodyText = (document.body && document.body.innerText || '').slice(0, 4000);
            const lower = bodyText.toLowerCase();
            const inputSel = [
                'div.ql-editor[contenteditable="true"]',
                'rich-textarea [contenteditable="true"]',
                'div[role="textbox"][contenteditable="true"]'
            ];
            let hasInput = false;
            for (const s of inputSel) {
                const el = document.querySelector(s);
                if (el && el.offsetParent !== null) { hasInput = true; break; }
            }
            const signInBtn = Array.from(document.querySelectorAll('a,button')).some(el => {
                const t = (el.innerText || el.getAttribute('aria-label') || '').trim().toLowerCase();
                return (t === 'sign in' || t === '登录') && el.offsetParent !== null;
            });
            const isAuthUrl = url.includes('accounts.google.com') || url.includes('consent.google.com');
            const captcha = /recaptcha|verify you are human|unusual traffic|confirm you.re not a robot|人机身份验证/.test(lower)
                || !!document.querySelector('iframe[src*="recaptcha"], iframe[src*="challenge"]');
            const rateLimited = /reached your limit|you.ve reached|too many requests|try again later|temporarily unavailable|达到上限|请求过于频繁/.test(lower);
            const modelBtn = document.querySelector('button[data-test-id="bard-mode-menu-button"], button[aria-label*="mode picker"]');
            const modelText = modelBtn ? (modelBtn.innerText || '').trim().replace(/\s+/g, ' ') : '';
            const responses = document.querySelectorAll('model-response, message-content, .model-response-text').length;
            const stopVisible = !!Array.from(document.querySelectorAll('button')).find(b => {
                const a = (b.getAttribute('aria-label') || '').toLowerCase();
                return b.offsetParent !== null && (a.includes('stop') || a.includes('停止'));
            });
            return {
                url, title, readyState, hasInput, signInBtn, isAuthUrl, captcha,
                rateLimited, modelText, responses, stopVisible,
                loggedIn: url.includes('gemini.google.com') && !isAuthUrl && !signInBtn && hasInput
            };
        })()"""
        info = self.eval_js(js) or {}
        needs_human = ""
        if info.get("captcha"):
            needs_human = "CAPTCHA / human verification detected"
        elif info.get("isAuthUrl") or info.get("signInBtn"):
            needs_human = "Google account sign-in required"
        elif info.get("rateLimited"):
            needs_human = "Gemini Web rate limit banner detected"
        elif "gemini.google.com" in (info.get("url") or "") and not info.get("hasInput"):
            needs_human = "Gemini input box not ready (check login or welcome dialog)"
        info["needs_human"] = needs_human
        return info

    def open_fresh_chat(self, preferred_models: list = None):
        self.call("Page.navigate", {"url": "https://gemini.google.com/app"})
        for _ in range(25):
            time.sleep(0.6)
            p = self.probe()
            if p.get("captcha") or p.get("isAuthUrl") or p.get("signInBtn"):
                raise NeedsHumanError(p.get("needs_human") or "Login/CAPTCHA required")
            if p.get("loggedIn") and p.get("hasInput"):
                time.sleep(1.0)
                if preferred_models:
                    self.ensure_web_model(preferred_models)
                return
        p = self.probe()
        raise NeedsHumanError(p.get("needs_human") or f"Gemini fresh chat did not become ready ({p.get('url')})")

    def ensure_web_model(self, preferred_models: list) -> str:
        """Selects the first matching fast multimodal model (e.g. Hydrogen) if not already active."""
        wanted = [m.strip().lower() for m in (preferred_models or []) if m and m.strip()]
        if not wanted:
            return ""
        cur = (self.probe().get("modelText") or "").lower()
        for w in wanted:
            if w in cur:
                return cur

        opened = self.eval_js(
            r"""(() => {
                const b = document.querySelector('button[data-test-id="bard-mode-menu-button"], button[aria-label*="mode picker"]');
                if (!b || b.offsetParent === null) return false;
                b.click();
                return true;
            })()"""
        )
        if not opened:
            return cur
        time.sleep(0.8)

        chosen = self.eval_js(
            f"""(() => {{
                const wanted = {json.dumps(wanted)};
                const sels = '[data-test-id^="bard-mode-option-"], gem-menu-item, [role="menuitemradio"], [role="menuitem"]';
                const items = Array.from(document.querySelectorAll(sels)).filter(el => {{
                    const r = el.getBoundingClientRect();
                    return r.width > 10 && r.height > 10;
                }});
                for (const w of wanted) {{
                    const hit = items.find(el => (el.innerText || '').toLowerCase().includes(w));
                    if (hit) {{
                        hit.click();
                        return (hit.innerText || '').trim().replace(/\\s+/g, ' ');
                    }}
                }}
                return '';
            }})()"""
        ) or ""
        if not chosen:
            self.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": "Escape", "code": "Escape", "windowsVirtualKeyCode": 27})
            self.call("Input.dispatchKeyEvent", {"type": "keyUp", "key": "Escape", "code": "Escape", "windowsVirtualKeyCode": 27})
            return cur
        time.sleep(0.8)
        print(f"[web-tagger] Switched Gemini Web model -> {chosen}", flush=True)
        return chosen

    def _wait_upload_settled(self, max_wait_sec: float = 15.0):
        deadline = time.time() + max_wait_sec
        time.sleep(2.2)
        while time.time() < deadline:
            vis_progs = self.eval_js(
                r"""(() => {
                    const progs = Array.from(document.querySelectorAll('[role="progressbar"], mat-progress-spinner, mat-spinner, mat-progress-bar'));
                    return progs.filter(e => e.offsetParent !== null).length;
                })()"""
            )
            if not vis_progs:
                time.sleep(0.5)
                return
            time.sleep(0.5)

    def _has_attachment_preview(self) -> bool:
        js = r"""(() => {
            const sels = [
                'uploader-file-preview',
                'img[src^="blob:"]',
                'img[src^="data:image"]',
                '[data-test-id*="image-preview"]',
                '[data-test-id*="file-preview"]',
                '.file-preview-container img',
                'button[aria-label*="Remove file"]',
                'button[aria-label*="Remove image"]',
                'button[aria-label*="移除"]'
            ];
            for (const s of sels) {
                const els = document.querySelectorAll(s);
                for (const el of els) {
                    const rect = el.getBoundingClientRect();
                    if (rect.width > 12 && rect.height > 12) return true;
                }
            }
            return false;
        })()"""
        return bool(self.eval_js(js))

    def attach_image(self, image_path: Path):
        """
        Attaches a local JPEG to Gemini Web's composer and verifies thumbnail preview appears.
        Tries native ClipboardEvent paste first (zero file-chooser dialog), then falls back to
        CDP DOM.setFileInputFiles on <input type="file"> / intercepted file chooser.
        """
        raw_b64 = base64.b64encode(image_path.read_bytes()).decode("ascii")
        fname = image_path.name

        # Method 1: Native paste event with real JPEG File onto rich-textarea editor
        paste_js = f"""(() => {{
            const editor = document.querySelector('div.ql-editor[contenteditable="true"], rich-textarea [contenteditable="true"], div[role="textbox"][contenteditable="true"]');
            if (!editor) return 'no_editor';
            editor.focus();
            const b64 = {json.dumps(raw_b64)};
            const bin = atob(b64);
            const u8 = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i);
            const file = new File([u8], {json.dumps(fname)}, {{ type: 'image/jpeg', lastModified: Date.now() }});
            const dt = new DataTransfer();
            dt.items.add(file);
            const ev = new ClipboardEvent('paste', {{ clipboardData: dt, bubbles: true, cancelable: true }});
            editor.dispatchEvent(ev);
            return 'dispatched';
        }})()"""
        self.eval_js(paste_js)

        for _ in range(12):
            time.sleep(0.5)
            if self._has_attachment_preview():
                self._wait_upload_settled()
                return "paste"

        # Method 2: Direct CDP DOM.setFileInputFiles on any existing <input type="file">
        doc = self.call("DOM.getDocument", {"depth": -1, "pierce": True})
        root_id = (doc.get("root") or {}).get("nodeId")
        if root_id:
            q = self.call("DOM.querySelectorAll", {"nodeId": root_id, "selector": 'input[type="file"]'})
            node_ids = q.get("nodeIds") or []
            if node_ids:
                self.call("DOM.setFileInputFiles", {"nodeId": node_ids[-1], "files": [str(image_path)]})
                for _ in range(12):
                    time.sleep(0.5)
                    if self._has_attachment_preview():
                        return "file_input"

        # Method 3: Intercept file chooser, click "+" / Upload button, inject backendNodeId
        self._events.clear()
        self.call("Page.setInterceptFileChooserDialog", {"enabled": True})
        try:
            click_js = r"""(() => {
                const btns = Array.from(document.querySelectorAll('button, [role="button"], [role="menuitem"]'));
                const pick = btns.find(b => {
                    if (b.offsetParent === null) return false;
                    const s = ((b.getAttribute('aria-label') || '') + ' ' + (b.innerText || '')).toLowerCase();
                    return s.includes('upload') || s.includes('add files') || s.includes('open upload') || s.includes('上传');
                });
                if (pick) { pick.click(); return 'clicked_primary'; }
                return 'not_found';
            })()"""
            self.eval_js(click_js)
            time.sleep(0.8)
            # If clicking "+" opened a menu, click "Upload files" item inside the menu
            menu_js = r"""(() => {
                const items = Array.from(document.querySelectorAll('[role="menuitem"], button'));
                const pick = items.find(b => {
                    if (b.offsetParent === null) return false;
                    const s = ((b.getAttribute('aria-label') || '') + ' ' + (b.innerText || '')).toLowerCase();
                    return s.includes('upload file') || s.includes('upload image') || s.includes('上传文件') || s.includes('上传图片');
                });
                if (pick) { pick.click(); return 'clicked_menu'; }
                return 'none';
            })()"""
            self.eval_js(menu_js)
            time.sleep(1.0)
            # Drain any pending CDP event
            try:
                self.eval_js("1")
            except Exception:
                pass
            for ev in reversed(self._events):
                if ev.get("method") == "Page.fileChooserOpened":
                    bnid = (ev.get("params") or {}).get("backendNodeId")
                    if bnid:
                        self.call("DOM.setFileInputFiles", {"backendNodeId": bnid, "files": [str(image_path)]})
                        for _ in range(14):
                            time.sleep(0.5)
                            if self._has_attachment_preview():
                                return "file_chooser"
        finally:
            try:
                self.call("Page.setInterceptFileChooserDialog", {"enabled": False})
            except Exception:
                pass

        raise RuntimeError("Failed to confirm image attachment preview in Gemini Web composer")

    def _snapshot_responses(self) -> tuple:
        js = r"""(() => {
            const nodes = Array.from(document.querySelectorAll('model-response'));
            const texts = nodes.map(n => (n.innerText || '').trim());
            const stopBtn = Array.from(document.querySelectorAll('button')).some(b => {
                if (b.offsetParent === null) return false;
                const a = (b.getAttribute('aria-label') || '').toLowerCase();
                return a.includes('stop') || a.includes('停止');
            });
            return { count: nodes.length, lastText: texts.length ? texts[texts.length - 1] : '', stopBtn };
        })()"""
        r = self.eval_js(js) or {}
        return int(r.get("count", 0)), str(r.get("lastText") or ""), bool(r.get("stopBtn", False))

    def send_prompt_and_wait(self, prompt: str, timeout_sec: int = 150) -> str:
        before_count, _, _ = self._snapshot_responses()

        # Focus editor and insert prompt cleanly via CDP Input.insertText
        focused = self.eval_js(
            r"""(() => {
                const ed = document.querySelector('div.ql-editor[contenteditable="true"], rich-textarea [contenteditable="true"], div[role="textbox"][contenteditable="true"]');
                if (!ed) return false;
                ed.focus();
                return true;
            })()"""
        )
        if not focused:
            raise NeedsHumanError("Gemini input editor disappeared before typing")

        self.call("Input.insertText", {"text": prompt})
        time.sleep(0.6)

        # Click Send button (wait briefly for attachment upload to finish enabling Send)
        sent = False
        for _ in range(20):
            click_res = self.eval_js(
                r"""(() => {
                    const sels = [
                        'button[aria-label*="Send"]',
                        'button[aria-label*="发送"]',
                        'button[data-test-id="send-button"]',
                        'button.send-button'
                    ];
                    for (const s of sels) {
                        const b = document.querySelector(s);
                        if (b && b.offsetParent !== null && !b.disabled && b.getAttribute('aria-disabled') !== 'true') {
                            b.click();
                            return 'clicked';
                        }
                    }
                    return 'waiting';
                })()"""
            )
            if click_res == "clicked":
                sent = True
                break
            time.sleep(0.5)
        if not sent:
            # Fallback: press Enter key
            self.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13})
            self.call("Input.dispatchKeyEvent", {"type": "keyUp", "key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13})

        # Wait for new model-response to appear and stabilize
        deadline = time.time() + timeout_sec
        last_seen = ""
        stable_since = None
        saw_new = False

        while time.time() < deadline:
            time.sleep(1.0)
            p = self.probe()
            if p.get("captcha") or p.get("isAuthUrl") or p.get("signInBtn") or p.get("rateLimited"):
                raise NeedsHumanError(p.get("needs_human") or "Gemini Web requires human action")

            cnt, txt, stop_vis = self._snapshot_responses()
            if cnt > before_count:
                saw_new = True
            if saw_new and txt:
                if txt != last_seen:
                    last_seen = txt
                    stable_since = time.time()
                elif not stop_vis and stable_since and (time.time() - stable_since >= 2.5):
                    return txt
        raise TimeoutError(f"Gemini Web response timed out after {timeout_sec}s (last_len={len(last_seen)})")


def build_tagging_prompt(tasks: list, profile: str = "universal") -> str:
    n = len(tasks)
    grid_desc = (
        "（单张原图）"
        if n == 1
        else f"（已按顺序拼成带红底白字编号 #1 ~ #{n} 的高清网格拼图，请逐格仔细辨认）"
    )
    lines = []
    for idx, t in enumerate(tasks, 1):
        kind_note = {"gif": "GIF动图封面", "image": "静态图片"}.get(t.get("media_kind", "image"), "图片")
        lines.append(
            f"- 编号 #{idx} => task_key=\"{t['task_key']}\" | 类型={kind_note} "
            f"| 目录={t.get('folder') or '未分类'} | 原文件名={t.get('orig_name') or ''}"
        )
    profile_hint = PROFILE_HINTS.get(profile, PROFILE_HINTS["universal"])
    return BASE_PROMPT.format(
        grid_desc=grid_desc,
        count=n,
        profile_hint=profile_hint,
        slot_list="\n".join(lines),
    )


CDP_LOCK_PATH = "/tmp/qbb_gemini_cdp.lock"


@contextlib.contextmanager
def cdp_exclusive_lock(lock_path: str = CDP_LOCK_PATH):
    """Cross-process exclusive lock so live phone tagging & legacy WeiXin backfill never collide on the Chrome tab."""
    if fcntl is None:
        yield
        return
    fp = open(lock_path, "a+")
    try:
        fcntl.flock(fp.fileno(), fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fp.fileno(), fcntl.LOCK_UN)
        finally:
            fp.close()


def tag_batch_via_web(
    cdp: GeminiWebCdpSession,
    tasks: list,
    tmp_dir: Path,
    turn_timeout: int,
    fresh_chat: bool,
    preferred_models: list = None,
) -> dict:
    grid_path = tmp_dir / f"grid_{int(time.time() * 1000)}.jpg"
    compose_batch_grid([Path(t["local_file"]) for t in tasks], grid_path)

    with cdp_exclusive_lock():
        if fresh_chat:
            cdp.open_fresh_chat(preferred_models=preferred_models)
        else:
            p = cdp.probe()
            if p.get("needs_human"):
                raise NeedsHumanError(p["needs_human"])
            if not p.get("loggedIn"):
                cdp.open_fresh_chat(preferred_models=preferred_models)
            elif preferred_models:
                cdp.ensure_web_model(preferred_models)

        attach_mode = cdp.attach_image(grid_path)
        profile = tasks[0].get("tag_profile") or "universal"
        prompt = build_tagging_prompt(tasks, profile=profile)
        t0 = time.time()
        reply = cdp.send_prompt_and_wait(prompt, timeout_sec=turn_timeout)
        elapsed = round(time.time() - t0, 1)
    parsed = extract_items_json(reply, tasks)
    print(
        f"[web-tagger] Gemini Web OK in {elapsed}s (attach={attach_mode}): parsed {len(parsed)}/{len(tasks)} item(s)",
        flush=True,
    )
    return parsed


def process_one_cycle(
    cdp: GeminiWebCdpSession,
    server_url: str,
    token: str,
    grid_size: int,
    worker_id: str,
    turn_timeout: int,
    gemlatch_port: int,
    turn_counter: list,
    new_chat_every: int,
    preferred_models: list = None,
) -> int:
    if is_gemlatch_busy(gemlatch_port):
        print("[web-tagger] GemLatch coding task active; yielding cleanly.", flush=True)
        return 0

    status = http_json(f"{server_url}/api/tagging/status", token)
    pending = int(status.get("pending", 0))
    if pending <= 0:
        return 0

    # Pre-check Chrome CDP + Gemini login BEFORE claiming from Guangzhou so we don't lock leases if login expired!
    p = cdp.probe()
    if p.get("needs_human"):
        raise NeedsHumanError(p["needs_human"])

    claim_resp = http_json(
        f"{server_url}/api/tagging/claim",
        token,
        method="POST",
        payload={"limit": grid_size, "worker_id": worker_id},
    )
    claimed = claim_resp.get("items") or []
    if not claimed:
        return 0

    model_label = p.get("modelText") or "gemini-web"
    print(f"[web-tagger] Claimed {len(claimed)} item(s) (pending={pending}, web_model={model_label})", flush=True)

    tmp_dir = Path(tempfile.mkdtemp(prefix="qbb_web_tag_"))
    try:
        ready_tasks = []
        results = []
        for idx, item in enumerate(claimed):
            task_key = f"{item['library_id']}::{item['id']}"
            media_url = f"{server_url}{item['media_url']}"
            try:
                local_file = download_media(media_url, token, tmp_dir / f"item_{idx}_{item['id']}")
                if local_file.stat().st_size < 32:
                    raise ValueError("Downloaded media too small")
                ready_tasks.append({**item, "task_key": task_key, "local_file": str(local_file)})
            except Exception as e:
                print(f"[web-tagger] Media download failed for {task_key}: {e}", flush=True)
                results.append({"library_id": item["library_id"], "id": item["id"], "status": "failed", "error": f"download: {e}"})

        if ready_tasks:
            fresh = (turn_counter[0] == 0) or (turn_counter[0] % max(1, new_chat_every) == 0)
            tagged_map = {}
            try:
                tagged_map = tag_batch_via_web(
                    cdp, ready_tasks, tmp_dir, turn_timeout, fresh_chat=fresh, preferred_models=preferred_models
                )
                turn_counter[0] += 1
            except NeedsHumanError:
                raise
            except Exception as e:
                print(f"[web-tagger] Grid turn failed ({e}); falling back to single-image turns...", flush=True)
                for single in ready_tasks:
                    try:
                        sub = tag_batch_via_web(
                            cdp, [single], tmp_dir, turn_timeout, fresh_chat=True, preferred_models=preferred_models
                        )
                        tagged_map.update(sub)
                        turn_counter[0] += 1
                    except NeedsHumanError:
                        raise
                    except Exception as se:
                        print(f"[web-tagger] Single image failed {single['task_key']}: {se}", flush=True)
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
                        "error": "missing in Gemini Web output",
                    })
                    continue
                results.append({
                    "library_id": t["library_id"],
                    "id": t["id"],
                    "status": "done",
                    "category": res_obj["category"],
                    "brand": res_obj["brand"],
                    "model": res_obj["model"],
                    "year": res_obj["year"],
                    "kit": res_obj["kit"],
                    "parts": res_obj["parts"],
                    "color": res_obj["color"],
                    "standalone": res_obj["standalone"],
                    "ocr_text": res_obj["ocr_text"],
                    "aliases": res_obj["aliases"],
                    "summary": res_obj["summary"],
                    "confidence": res_obj["confidence"],
                })

        if results:
            apply_resp = http_json(
                f"{server_url}/api/tagging/apply",
                token,
                method="POST",
                payload={"model": f"gemini-web:{model_label}", "results": results},
            )
            print(f"[web-tagger] Applied results: {apply_resp}", flush=True)
        return len(claimed)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description="PictureManager V3 Zero-AGY Gemini Web Vision Tagger")
    ap.add_argument("--env-file", default="/opt/apps/picturemanager/web_tagger/.env")
    ap.add_argument("--probe", action="store_true", help="Probe Chrome CDP & Gemini Web readiness and exit")
    ap.add_argument("--smoke-image", default="", help="Test tagging a single local image via live Gemini Web")
    ap.add_argument("--once", action="store_true", help="Drain pending Guangzhou queue once and exit")
    args = ap.parse_args()

    load_env_file(Path(args.env_file))
    cdp_host = (os.environ.get("PM_CDP_HOST") or "127.0.0.1").strip()
    cdp_port = int(os.environ.get("PM_CDP_PORT") or 9222)
    gemlatch_port = int(os.environ.get("PM_GEMLATCH_PORT") or 3006)
    turn_timeout = max(30, int(os.environ.get("PM_TURN_TIMEOUT_SEC") or 180))
    preferred_models = [m.strip() for m in (os.environ.get("PM_WEB_MODEL") or "Hydrogen,Fast").split(",") if m.strip()]

    cdp = GeminiWebCdpSession(host=cdp_host, port=cdp_port)

    if args.probe:
        try:
            cdp.connect(ensure_gemini_tab=False)
            info = cdp.probe()
            print(json.dumps({"ok": not bool(info.get("needs_human")), **info}, ensure_ascii=False, indent=2))
            if info.get("needs_human"):
                sys.exit(4)
            sys.exit(0)
        except CdpUnavailableError as e:
            print(json.dumps({"ok": False, "error": str(e)}, ensure_ascii=False))
            sys.exit(12)
        finally:
            cdp.close()

    if args.smoke_image:
        img_p = Path(args.smoke_image)
        if not img_p.exists():
            print(f"FATAL: smoke image not found: {img_p}", file=sys.stderr)
            sys.exit(1)
        tmp_dir = Path(tempfile.mkdtemp(prefix="qbb_web_smoke_"))
        try:
            cdp.connect(ensure_gemini_tab=True)
            fake_task = [{
                "task_key": "smoke::1",
                "local_file": str(img_p),
                "media_kind": "image",
                "folder": "Smoke",
                "orig_name": img_p.name,
                "tag_profile": "universal",
            }]
            out = tag_batch_via_web(cdp, fake_task, tmp_dir, turn_timeout, fresh_chat=True, preferred_models=preferred_models)
            print(json.dumps({"ok": True, "result": out}, ensure_ascii=False, indent=2))
            sys.exit(0)
        except NeedsHumanError as nh:
            print(json.dumps({"ok": False, "status": "needs_human", "error": str(nh)}, ensure_ascii=False))
            sys.exit(4)
        finally:
            cdp.close()
            shutil.rmtree(tmp_dir, ignore_errors=True)

    server_url = (os.environ.get("PM_SERVER_URL") or "").strip().rstrip("/")
    token = (os.environ.get("PM_TAGGER_TOKEN") or os.environ.get("PM_API_TOKEN") or "").strip()
    grid_size = max(1, min(4, int(os.environ.get("PM_GRID_SIZE") or 4)))
    poll_sec = max(5, int(os.environ.get("PM_POLL_SEC") or 15))
    cooldown_sec = max(5, int(os.environ.get("PM_COOLDOWN_SEC") or 18))
    new_chat_every = max(1, int(os.environ.get("PM_NEW_CHAT_EVERY") or 12))
    worker_id = (os.environ.get("PM_WORKER_ID") or "sg-web-v3").strip()

    if not server_url or not token:
        print("FATAL: PM_SERVER_URL and PM_TAGGER_TOKEN must be configured.", file=sys.stderr)
        sys.exit(2)

    print(
        f"[web-tagger] Started worker={worker_id} cdp={cdp_host}:{cdp_port} grid={grid_size} "
        f"poll={poll_sec}s cooldown={cooldown_sec}s new_chat_every={new_chat_every} once={args.once}",
        flush=True,
    )

    turn_counter = [0]
    while True:
        try:
            if cdp.ws is None:
                cdp.connect(ensure_gemini_tab=True)
            processed = process_one_cycle(
                cdp=cdp,
                server_url=server_url,
                token=token,
                grid_size=grid_size,
                worker_id=worker_id,
                turn_timeout=turn_timeout,
                gemlatch_port=gemlatch_port,
                turn_counter=turn_counter,
                new_chat_every=new_chat_every,
                preferred_models=preferred_models,
            )
            if args.once:
                if processed == 0:
                    break
                time.sleep(cooldown_sec)
                continue
            time.sleep(cooldown_sec if processed > 0 else poll_sec)
        except NeedsHumanError as nh:
            print(f"[web-tagger] NEEDS_HUMAN (pausing 120s — manual Chrome check required): {nh}", flush=True)
            if args.once:
                sys.exit(4)
            time.sleep(120)
        except CdpUnavailableError as ce:
            print(f"[web-tagger] CDP unavailable (retrying in 20s): {ce}", flush=True)
            cdp.close()
            if args.once:
                sys.exit(12)
            time.sleep(20)
        except Exception as e:
            print(f"[web-tagger] Cycle warning: {e}", flush=True)
            cdp.close()
            if args.once:
                sys.exit(1)
            time.sleep(max(poll_sec, 25))


if __name__ == "__main__":
    main()
