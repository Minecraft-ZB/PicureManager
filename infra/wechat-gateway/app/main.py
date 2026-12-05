import base64
import hashlib
import mimetypes
import os
import time
from pathlib import Path
from typing import Literal, Optional

import httpx
from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, Field

app = FastAPI(title="QuBaoBao WeCom Gateway", version="1.0.0")

SAMPLES_ROOT = Path("/data/samples").resolve()
API_TOKEN = os.getenv("GATEWAY_API_TOKEN", "")
WECOM_WEBHOOK_URL = os.getenv("WECOM_WEBHOOK_URL", "").strip()
WECOM_CORP_ID = os.getenv("WECOM_CORP_ID", "").strip()
WECOM_CORP_SECRET = os.getenv("WECOM_CORP_SECRET", "").strip()
WECOM_AGENT_ID = os.getenv("WECOM_AGENT_ID", "").strip()
WECOM_DEFAULT_TOUSER = os.getenv("WECOM_DEFAULT_TOUSER", "@all").strip() or "@all"

_token_cache = {"access_token": None, "expires_at": 0.0}


def verify_token(x_api_token: Optional[str] = Header(default=None)):
    if not API_TOKEN or x_api_token != API_TOKEN:
        raise HTTPException(status_code=401, detail="Invalid or missing X-API-Token")


def resolve_sample_file(rel_path: str) -> Path:
    candidate = (SAMPLES_ROOT / rel_path.lstrip("/\\")).resolve()
    if SAMPLES_ROOT != candidate and SAMPLES_ROOT not in candidate.parents:
        raise HTTPException(status_code=400, detail="Invalid sample_path (path traversal blocked)")
    if not candidate.is_file():
        raise HTTPException(status_code=404, detail=f"Sample file not found: {rel_path}")
    return candidate


async def get_wecom_app_token(client: httpx.AsyncClient) -> str:
    now = time.time()
    if _token_cache["access_token"] and now < _token_cache["expires_at"] - 120:
        return _token_cache["access_token"]
    if not (WECOM_CORP_ID and WECOM_CORP_SECRET and WECOM_AGENT_ID):
        raise HTTPException(status_code=400, detail="WeCom App credentials not configured in .env")
    resp = await client.get(
        "https://qyapi.weixin.qq.com/cgi-bin/gettoken",
        params={"corpid": WECOM_CORP_ID, "corpsecret": WECOM_CORP_SECRET},
    )
    data = resp.json()
    if data.get("errcode") != 0:
        raise HTTPException(status_code=502, detail=f"WeCom gettoken failed: {data}")
    _token_cache["access_token"] = data["access_token"]
    _token_cache["expires_at"] = now + int(data.get("expires_in", 7200))
    return data["access_token"]


async def upload_wecom_app_media(client: httpx.AsyncClient, token: str, media_type: str, file_path: Path) -> str:
    mime = mimetypes.guess_type(file_path.name)[0] or "application/octet-stream"
    with file_path.open("rb") as f:
        resp = await client.post(
            "https://qyapi.weixin.qq.com/cgi-bin/media/upload",
            params={"access_token": token, "type": media_type},
            files={"media": (file_path.name, f, mime)},
            timeout=120.0,
        )
    data = resp.json()
    if data.get("errcode", 0) != 0 or not data.get("media_id"):
        raise HTTPException(status_code=502, detail=f"WeCom media upload failed: {data}")
    return data["media_id"]


class TextNotifyRequest(BaseModel):
    mode: Literal["auto", "webhook", "app"] = "auto"
    msg_type: Literal["text", "markdown"] = "markdown"
    content: str = Field(..., min_length=1, max_length=4096)
    touser: Optional[str] = None


class SamplePushRequest(BaseModel):
    mode: Literal["auto", "webhook", "app"] = "auto"
    sample_path: str = Field(..., description="Relative path inside /lhcos-data/samples")
    media_type: Literal["image", "video", "file"] = "image"
    title: Optional[str] = None
    description: Optional[str] = None
    touser: Optional[str] = None


@app.get("/health")
async def health():
    return {
        "status": "ok",
        "webhook_configured": bool(WECOM_WEBHOOK_URL),
        "wecom_app_configured": bool(WECOM_CORP_ID and WECOM_CORP_SECRET and WECOM_AGENT_ID),
        "samples_dir_ready": SAMPLES_ROOT.is_dir(),
    }


@app.get("/samples", dependencies=[Depends(verify_token)])
async def list_samples():
    files = []
    if SAMPLES_ROOT.is_dir():
        for p in sorted(SAMPLES_ROOT.rglob("*")):
            if p.is_file():
                rel = p.relative_to(SAMPLES_ROOT).as_posix()
                files.append({"path": rel, "size_bytes": p.stat().st_size})
    return {"count": len(files), "samples": files}


@app.post("/notify/text", dependencies=[Depends(verify_token)])
async def notify_text(req: TextNotifyRequest):
    mode = req.mode
    if mode == "auto":
        mode = "app" if (WECOM_CORP_ID and WECOM_CORP_SECRET and WECOM_AGENT_ID) else "webhook"

    async with httpx.AsyncClient(timeout=30.0) as client:
        if mode == "webhook":
            if not WECOM_WEBHOOK_URL:
                raise HTTPException(status_code=400, detail="WECOM_WEBHOOK_URL not configured in .env")
            payload = (
                {"msgtype": "markdown", "markdown": {"content": req.content}}
                if req.msg_type == "markdown"
                else {"msgtype": "text", "text": {"content": req.content}}
            )
            resp = await client.post(WECOM_WEBHOOK_URL, json=payload)
            data = resp.json()
            if data.get("errcode") != 0:
                raise HTTPException(status_code=502, detail=f"WeCom webhook error: {data}")
            return {"ok": True, "mode": "webhook", "wecom": data}

        token = await get_wecom_app_token(client)
        payload = {
            "touser": req.touser or WECOM_DEFAULT_TOUSER,
            "agentid": int(WECOM_AGENT_ID),
            "msgtype": req.msg_type,
            req.msg_type: {"content": req.content},
        }
        resp = await client.post(
            "https://qyapi.weixin.qq.com/cgi-bin/message/send",
            params={"access_token": token},
            json=payload,
        )
        data = resp.json()
        if data.get("errcode") != 0:
            raise HTTPException(status_code=502, detail=f"WeCom app send error: {data}")
        return {"ok": True, "mode": "app", "wecom": data}


@app.post("/notify/sample", dependencies=[Depends(verify_token)])
async def notify_sample(req: SamplePushRequest):
    file_path = resolve_sample_file(req.sample_path)
    mode = req.mode
    if mode == "auto":
        if req.media_type == "video":
            mode = "app"
        else:
            mode = "app" if (WECOM_CORP_ID and WECOM_CORP_SECRET and WECOM_AGENT_ID) else "webhook"

    async with httpx.AsyncClient(timeout=120.0) as client:
        if mode == "webhook":
            if not WECOM_WEBHOOK_URL:
                raise HTTPException(status_code=400, detail="WECOM_WEBHOOK_URL not configured in .env")
            if req.media_type == "image":
                raw = file_path.read_bytes()
                if len(raw) > 2 * 1024 * 1024:
                    raise HTTPException(status_code=400, detail="WeCom webhook image limit is 2MB; use mode=app or compress")
                payload = {
                    "msgtype": "image",
                    "image": {
                        "base64": base64.b64encode(raw).decode("ascii"),
                        "md5": hashlib.md5(raw).hexdigest(),
                    },
                }
                resp = await client.post(WECOM_WEBHOOK_URL, json=payload)
                data = resp.json()
                if data.get("errcode") != 0:
                    raise HTTPException(status_code=502, detail=f"WeCom webhook image error: {data}")
                return {"ok": True, "mode": "webhook", "file": req.sample_path, "wecom": data}
            # Webhook file upload (supports up to 20MB files including mp4 sent as file)
            key = WECOM_WEBHOOK_URL.split("key=")[-1] if "key=" in WECOM_WEBHOOK_URL else ""
            if not key:
                raise HTTPException(status_code=400, detail="Cannot extract webhook key from WECOM_WEBHOOK_URL")
            with file_path.open("rb") as f:
                up = await client.post(
                    "https://qyapi.weixin.qq.com/cgi-bin/webhook/upload_media",
                    params={"key": key, "type": "file"},
                    files={"media": (file_path.name, f, "application/octet-stream")},
                )
            up_data = up.json()
            if up_data.get("errcode") != 0 or not up_data.get("media_id"):
                raise HTTPException(status_code=502, detail=f"WeCom webhook upload_media failed: {up_data}")
            resp = await client.post(
                WECOM_WEBHOOK_URL,
                json={"msgtype": "file", "file": {"media_id": up_data["media_id"]}},
            )
            data = resp.json()
            if data.get("errcode") != 0:
                raise HTTPException(status_code=502, detail=f"WeCom webhook file send error: {data}")
            return {"ok": True, "mode": "webhook", "file": req.sample_path, "wecom": data}

        # Mode: WeCom Custom App (native image <= 10MB, video MP4 <= 10MB, file <= 20MB)
        token = await get_wecom_app_token(client)
        media_id = await upload_wecom_app_media(client, token, req.media_type, file_path)
        body = {"media_id": media_id}
        if req.media_type == "video":
            if req.title:
                body["title"] = req.title
            if req.description:
                body["description"] = req.description
        payload = {
            "touser": req.touser or WECOM_DEFAULT_TOUSER,
            "agentid": int(WECOM_AGENT_ID),
            "msgtype": req.media_type,
            req.media_type: body,
        }
        resp = await client.post(
            "https://qyapi.weixin.qq.com/cgi-bin/message/send",
            params={"access_token": token},
            json=payload,
        )
        data = resp.json()
        if data.get("errcode") != 0:
            raise HTTPException(status_code=502, detail=f"WeCom app media send error: {data}")
        return {"ok": True, "mode": "app", "file": req.sample_path, "media_id": media_id, "wecom": data}
