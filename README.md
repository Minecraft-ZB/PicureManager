<div align="center">

# PictureManager · 趣宝宝找图

**自托管多账号云端图库 · 微信贴边悬浮极速找图 · 应用内 AI 深搜 · 全球图床外链与网页上传门户**

[![Android CI](https://github.com/Minecraft-ZB/PicureManager/actions/workflows/build-android-apk.yml/badge.svg)](https://github.com/Minecraft-ZB/PicureManager/actions/workflows/build-android-apk.yml)
[![Latest Release](https://img.shields.io/github/v/release/Minecraft-ZB/PicureManager?label=Android%20APK&color=4F46E5)](https://github.com/Minecraft-ZB/PicureManager/releases/latest)
[![Backend](https://img.shields.io/badge/Backend-Node.js%2022%20%7C%20SQLite%20%7C%20Zero%20Deps-10B981)](#-服务端部署docker)
[![Client](https://img.shields.io/badge/Android-Kotlin%20%7C%20API%2026%2B-0A84FF)](#-快速上手)

面向高频微信发图与素材管理场景（内置豪车改装外观/配件词库，词典可按行业自由替换），<br/>
在保证 **0 外挂风控** 与 **私密分区硬隔离** 的前提下，打通 **手机无损同步与原图自选相册下载 → AI 自动打标 → 微信极速找图发图 → 自然语言 AI 深搜 → 全球 CDN 图床与独立网页上传** 全链路。

[核心功能](#-核心功能) · [全球图床与网页门户](#-全球图床与网页上传门户) · [架构与服务器需求](#-架构与服务器需求) · [安卓权限清单](#-安卓端权限清单与隐私说明) · [快速上手](#-快速上手) · [服务端部署](#-服务端部署docker) · [目录结构](#-目录结构)

</div>

---

## ✨ 核心功能

### 1. 微信贴边悬浮极速搜图（专注高频发图，零外挂风控）
- **贴边小圆球，不抢输入法**：仅在屏幕边缘停靠半透明圆球，点开原地展开半屏/全屏搜图面板，保留你原本的键盘习惯。
- **中文谐音 + 混合字 + 底盘号检索引擎**（`src/search/fuzzy_search.mjs`）：
  - 容错普通话同音字与南方模糊音（`zh/z`、`ch/c`、`sh/s`、`n/l`、`in/ing`、`an/ang`），如 `苦力兰满锁里` → `库里南 + Mansory`、`轮古` → `轮毂`；
  - 支持中英数无空格连打（`971topcar`、`大鸡63机盖`、`塞纳改lm`）与双底盘斜杠组合（`w463/464前杠`）；
  - 快捷标签栏支持**点击累加多词、再次点击单独取消**，纯毫秒级内存响应。
- **微信输入框只读联想（可选）**：开启无障碍后仅只读感应微信输入框关键词，自动弹出轻量联想条；**绝不做任何模拟点击或自动发送操作**。
- **三通道发图**：单图落系统最新相册触发微信 `+` 快捷气泡、1–9 张官方原生多图分享、以及原字节零压缩原文件转发。

### 2. 应用内原生相册、原图自选相册下载与多账号协作
- **多账号与分权协作**：支持管理员口令、邮箱注册与邀请码开户；每个账号可建多个独立图库，按读/写权限共享给团队成员；支持客服只读口令（`PM_STAFF_TOKEN`）硬锁仅看样品库。
- **私密相册硬隔离**：业务样品与私密家庭照物理分目录存储，搜索默认只返回样品，私密权限与媒体接口独立鉴权。
- **原生相册体验与无损原图下载**：
  - 支持 2–5 列双指捏合缩放、上滑沉浸式自动隐藏顶/底栏、6 种独立排序（拍摄时间最新/最早、上传时间、文件大→小/小→大、近期常发优先）+ 纯筛选胶囊（收藏 / 视频 / GIF / 未打标）、连拍相似图首屏自动打散与 30 天回收站；
  - **原图自选相册无损下载**：支持全屏大图底栏 **`⬇️ 原图`** 单张保存及多选 **`⬇️ 批量下载`**，自动扫描手机现有系统相册（`Pictures/`、`DCIM/`、`Movies/`）并支持**新建自定义/多级文件夹**、自动记住上次目录、移除自定义快捷目录及 MIME 扩展名校验；云端冷归档原图自动回源拉取，通过 Android `MediaStore` `IS_PENDING` 原子写入（100% 零权限扩张）。
- **本地无损同步与自动瘦身**：支持白名单相册自动同步图片/GIF/大视频（16 MiB 分片断点续传，最大支持 12 GiB）及全局 SHA-256 秒传去重；可选「上传云端并 AI 打标完成后自动隐藏或清理手机本地文件」。

### 3. 🤖 应用内 AI 深度搜图（双方案 + 多方案命名保存）
- 遇到记不清配件名、只能用抽象口语描述的场景（如 *"装在大G车顶上像方盒子一样的黑色越野装备"*），可在应用内「图库」页点击 **`✨ AI`** 触发两阶段深度搜索：
  1. **语义扩词**：由模型理解抽象意图并生成多路检索词；
  2. **宽召回 + 语义精排**：在当前账号有权限的图库范围内宽召回候选图，由模型结合标签与摘要精排并给出中文筛选理由（精排异常时自动优雅回退，不白屏）。
- **双模式自由切换，支持命名保存多套配置**：
  - **方案一（自定义 OpenAI 兼容 API）**：在设置页填入 API 地址、API 密钥与选填模型即可使用，内置 **DeepSeek / 通义千问 / 硅基流动 / OpenAI / OpenRouter** 一键预设、剪贴板一键粘贴密钥与连通性测试；
  - **方案二（自建免费 Gemini Web 桥接）**：对接可选海外节点的免费 Gemini Web 通道（0 API 费用，与后台打标自动加锁互斥）。
- 为避免在微信里高频点标签时误触打断，AI 深搜入口仅保留在应用内「图库」搜索栏，悬浮窗保持纯粹极速体验。

### 4. 🌐 全球图床外链与独立网页上传（概览）
- **双端协同出链**：既可在安卓 App 大图/多选中将已有图库素材一键生成图床短链，也可通过独立的深色网页上传门户（`/imagehost`）直接拖拽或 `Ctrl + V` 粘贴截图生成外链，详见下方[全球图床与网页上传门户](#-全球图床与网页上传门户)。

---

## 🌐 全球图床与网页上传门户

### 1. App 端图床外链生成与管理
- **全屏大图三等分底栏 & 批量出链**：大图浏览页底栏提供 `⬇️ 原图` | `🔗 图床外链` | `📤 发微信`；多选模式下支持 `🔗 批量出外链`（单次最多 50 张）。
- **双画质 + 有效期 + 双线路切换**：
  - **画质版本**：可选 **高清图（秒开省流，图库预览图）** 或 **无损原图（热盘直出，冷归档原图自动回源/流式代理）**；
  - **有效期与缓存**：支持 **永久**（`max-age=31536000, immutable`）、**30 天**、**7 天**（短链最长支持 3650 天）；未生成外链的图片无法公开访问，未分享、无效或已撤销/过期的短码（`/i/<code>` 或 `/i/<code>.<ext>`）直接返回 `404`；
  - **双线路与一键复制**：同时返回 **🌐 全球 HTTPS CDN**（`PM_PUBLIC_IMAGE_BASE_URL`，如 `https://img.example.com/i/<code>.<ext>`）与 **⚡ 源站直连**（`PM_CN_IMAGE_BASE_URL`，如 `http://your-server-ip/i/<code>.<ext>`），支持 2×2 一键复制 **直链 / Markdown / HTML `<img>` / BBCode**。
- **私密防护与外链管理器**：
  - 对私密/家庭图库图片生成外链前强制弹出二次确认（后端强制校验 `confirm_private: true`）；只读口令（`PM_STAFF_TOKEN`）、打标与冷桥令牌一律拒绝创建或管理外链（`403`）；
  - 设置页内置 **「🔗 图床外链管理」**，展示缩略图、访问计数（仅 `GET` 计次）与到期状态，支持随时一键撤销（撤销后源站与代理立即 `404`，图库原图保留不受影响；删除图库原图时外链亦会自动联动失效）。

### 2. 独立网页上传门户（无需安装 App）
- **独立交互式暗色工作台**（`services/picture-api/public/imagehost.html`，源站路径 `/imagehost`，隔离代理对外映射 `/` 与 `/upload`）：
  - 支持点击选图、拖拽文件、多图并发上传及 **`Ctrl + V` 直接粘贴剪贴板截图**，前端自动生成缩略图并上传；
  - 支持选择有效期（永久 / 30 天 / 7 天）、切换复制线路（全球 HTTPS / 源站直连）、批量一键复制 4 种格式，以及可搜索的历史外链网格与一键撤销；
  - 仅开放安全图片格式：`JPG / PNG / WebP / GIF / AVIF / BMP`，服务端自动拒绝 `.html`、`.svg` 等非图片或潜在脚本格式（`415`），默认单张上限 `30 MiB`（`PM_IMAGEHOST_MAX_BYTES`）。
- **邮箱账号隔离与「🌐 公共图床」自动收纳**：
  - **严格鉴权**：仅限已注册图库**邮箱账号**登录或凭管理员邀请码注册（基于 `HttpOnly` Session Cookie 隔离各账号外链与撤销权限），拒绝匿名免密上传，且不接受只读/旧版纯口令（`403`）；
  - **专属图库隔离**：账号首次通过网页上传时，系统自动创建专属 **「🌐 公共图床」** 图库，并强制保持 **微信悬浮搜图关闭（`enabled=false`）**、**微信自动联想关闭（`auto_suggest_enabled=false`）** 与 **AI 自动打标关闭（`ai_auto_classify=false`、`tag_profile='manual_only'`）**——在 App 图库内清晰可见可管理，同时完全不会污染微信日常搜图或消耗 AI 打标额度。

### 3. 隔离代理最小白名单安全设计（`scripts/storage/sg_public_img_proxy.py`）
- 面向公网暴露图床域名时，推荐通过独立隔离代理进程（默认监听 `127.0.0.1:18100`）接入 Cloudflare Tunnel，**仅转发图床所需最小路径集合**：
  - `GET /`、`/upload`、`/imagehost` → 仅转发至源站 `/imagehost`（强制 `Cache-Control: no-store`，绝不暴露源站主页 `/`）；
  - `GET / HEAD / OPTIONS /i/<code>[.<ext>]` → 公开 CDN 缓存图床分发（自动附带 `Access-Control-Allow-Origin: *` 与 `X-Content-Type-Options: nosniff`）；
  - `POST /api/imagehost/{login,register,logout}`、`GET /api/imagehost/me`、`POST /api/imagehost/{upload,thumb}`、`GET /api/imagehost/shares`、`DELETE /api/imagehost/shares/<code>` → 仅邮箱图床接口；
  - `GET /health` → 代理自身健康状态。
- **其余一切路径**（`/api/search`、`/api/libraries`、`/api/auth/*`、`/api/login`、`/login`、`/media/*`、`/api/trash`、`/api/cold/*`、`/api/tagging/*` 等）均在代理层直接返回 `404` 不回源，彻底隔离私人图库与后台管理接口。

---

## 🖥 架构与服务器需求

系统采用 **「单机可跑、按需扩展」** 的模块化设计，**最少只需 1 台普通 Linux 服务器** 即可完整运行核心搜图、多账号同步、原图下载与方案一 AI 深度搜图；如需公网 HTTPS 图床 CDN 与海外冷存储，可按需叠加代理与海外节点。

```mermaid
flowchart LR
    Client["Android 客户端 / 主 Web 端"] -->|"HTTP(S) + Token / Session"| Main["主业务服务器（必选）\nNode.js 22 + SQLite + SSD 热图库"]
    Browser["外部浏览器 / 外链访客"] -->|"HTTPS（img.example.com）"| CF["Cloudflare CDN + Tunnel（可选）\n边缘缓存 /i/* 与网页入口"]
    CF -->|"Tunnel 回源"| ImgProxy["独立图床隔离代理（可选）\nsg_public_img_proxy.py 最小白名单"]
    ImgProxy -->|"仅转发 /imagehost · /api/imagehost/* · /i/*"| Main
    Main -->|"方案一：自定义 API"| ExtLLM["第三方 OpenAI 兼容大模型（可选）\nDeepSeek / 通义千问 / OpenAI"]
    Main -.->|"SSH 反向隧道（可选）"| Worker["海外协作节点（可选）\nrclone 冷桥 + 异步打标 + Gemini Web"]
    Worker -.->|"归档 / 回源 / 每日备份"| Drive["Google Drive 冷存储（可选）\n无损原图分片 & SQLite 快照"]
```

### 服务器配置清单

| 角色 | 是否必选 | 建议配置 | 负责能力 |
| :--- | :---: | :--- | :--- |
| **主业务服务器** | **必选** | Linux 1核 2GB 内存起<br/>Docker + 20GB+ SSD<br/>（推荐离手机近的区域以获毫秒级延迟） | 承载 `services/picture-api`：核心搜索、多账号与 SQLite 元数据、缩略图/预览热图床、上传去重、图床外链与网页门户 API、应用内 OTA 更新、方案一 AI 深搜编排。**零第三方 npm 依赖，内存占用极低。** |
| **第三方大模型 API** | 可选 | 任意 OpenAI 兼容接口 Key | 用于 App 内「方案一」AI 深度搜图（按量计费，无需额外自建海外机器）。 |
| **独立图床隔离代理** | 可选 | Python 3 + Cloudflare Tunnel<br/>（可部署在边缘/海外节点） | 运行 `scripts/storage/sg_public_img_proxy.py`（`127.0.0.1:18100`），配合 Cloudflare CDN 与 Tunnel 对外提供 `https://img.example.com` 全球加速图床与独立网页上传入口，并严格隔离主站与私密接口。 |
| **海外协作节点** | 可选 | Linux 2核 2GB 内存起<br/>Python 3 + `rclone` (+ Chrome CDP) | 仅当需要以下扩展能力时部署：<br/>1. 对接 Google Drive 归档海量无损原图与自动冷回源（`sg_gdrive_bridge.py`）；<br/>2. 后台自动视觉打标（`scripts/tagger/`）；<br/>3. 0 费用「方案二：免费 Gemini Web」AI 深搜通道；<br/>4. 每日自动拉取主库 `metadata.sqlite` 备份至云盘。 |
| **Google Drive / 对象存储** | 可选 | `rclone` 支持的网盘空间 | 存放海量原图 `.pack` 分片、私密原图与每日数据库快照，大幅节省主服务器 SSD 成本。 |

---

## 🔐 安卓端权限清单与隐私说明

安卓端（Android 8.0+ / API 26+）严格遵循按需授权原则，未授可选权限时仅关闭对应单项能力，不影响主体功能：

| 权限 | 系统声明 | 是否必选 | 用途说明 | 不开启的影响 |
| :--- | :--- | :---: | :--- | :--- |
| **网络访问** | `INTERNET` / `ACCESS_NETWORK_STATE` | **必选** | 连接你的自托管图库服务器、拉取缩略图/原图、区分 Wi-Fi 同步 | 无法连网使用 |
| **悬浮窗权限** | `SYSTEM_ALERT_WINDOW` | **核心推荐** | 在微信边缘显示可拖动悬浮搜图球与半屏搜图面板 | 无法在微信内悬浮搜图（仍可在 App 内使用图库） |
| **通知与前台服务** | `POST_NOTIFICATIONS` / `FOREGROUND_SERVICE` | **推荐** | 维持悬浮球与后台同步任务存活不被系统误杀 | 后台易被系统回收 |
| **忽略电池优化** | `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | 推荐 | 减少小米/华为等系统切后台时杀掉悬浮球或断联无障碍 | 长时间待机后需手动重开悬浮球 |
| **相册读写权限** | `READ_MEDIA_IMAGES` / `READ_MEDIA_VIDEO` / `ACCESS_MEDIA_LOCATION` | 按需 | 本地相册无损同步上传（`ACCESS_MEDIA_LOCATION` 用于保留真实 EXIF 拍摄时间与防原图哈希失真）及保存图片到系统相册 | 无法自动同步本地相册 |
| **所有文件访问** | `MANAGE_EXTERNAL_STORAGE` | 可选 | 仅在开启「上传打标后自动隐藏/彻底清除本地原图」时用于静默移入应用隐藏区或清理原文件 | 未开启时自动降级为系统相册回收站弹窗确认 |
| **无障碍服务（只读）** | `BIND_ACCESSIBILITY_SERVICE` | 可选 | 仅用于**只读感应**微信输入框关键词并弹出搜图联想条，以及识别切换聊天自动清框 | 无微信边打字自动联想，手动点悬浮球搜图不受影响 |
| **麦克风录音** | `RECORD_AUDIO` | 可选 | 悬浮面板内「🎤 说话」语音搜图 | 仍可打字或使用系统输入法自带语音 |
| **安装应用包** | `REQUEST_INSTALL_PACKAGES` | 可选 | 支持在 App「设置」中一键下载安装自托管 OTA 新版本 APK | 需手动通过浏览器下载安装新版本 |

> [!TIP]
> **Android 13–15 / 小米澎湃 OS（HyperOS）开启无障碍提示**：通过 GitHub Releases 或 OTA 侧载安装的 APK，系统默认会以「受限设置」保护拦截无障碍开关。若需启用微信只读联想，请先打开手机 **系统设置 → 应用设置 → 应用管理 → 取宝宝找图 → 右上角 `⋮`（或底部更多）→ 允许受限设置**，验证锁屏密码后再返回开启无障碍服务。

> [!IMPORTANT]
> **隐私与安全边界**：
> - 无障碍服务仅声明只读读取界面文本，**不包含任何模拟点击、手势注入或自动发消息代码**；
> - 方案一填写的第三方 `API 密钥` 仅加密/私有保存在手机本地 `SharedPreferences`，服务端转发请求时不落盘日志、错误响应严禁回显密钥原文，并内置 SSRF 内网/回环地址拦截；
> - 公开仓库与 CI 流程不含任何真实服务器地址、私有域名、口令、邮箱、隧道/Zone ID 或个人密钥。

---

## 📱 快速上手

### 客户端上手
1. **获取安装包**：前往 [GitHub Releases](https://github.com/Minecraft-ZB/PicureManager/releases/latest) 下载最新的 `PictureManager-Android-debug.apk` 并安装到安卓手机（支持后续在 App 内一键检查 OTA 更新）。
2. **连接服务器**：打开 App，在「设置 → 账号与云端连接」填入你的服务端地址（如 `http://<your-api-host>`），使用管理员口令、邮箱密码或邀请码登录。
3. **按需开启权限**：在「首页」按卡片引导开启悬浮窗权限，点击 **「开启微信悬浮搜图球」** 即可切到微信边聊边搜图。
4. **使用原图下载、AI 深搜与图床外链**：
   - 在「图库」点击图片进入全屏预览，底栏可直接使用 **`⬇️ 原图`**（自选或新建相册保存）、**`🔗 图床外链`**（生成高清/原图双线路短链）或 **`📤 发微信`**，设置页「🔗 图床外链管理」可统一查看访问次数与撤销外链；
   - 进入「设置 → ✨ AI 深度搜图方案 → ＋ 新增方案」，选择方案一（点选 DeepSeek / 通义千问等一键预设并粘贴你的 API 密钥，点 `⚡ 测试连通性`）或方案二，保存后在「图库」顶部搜索栏输入自然语言描述点 **`✨ AI`** 即可使用。

### 网页图床门户上手（无需安装 App）
1. 在浏览器打开你的独立图床地址（如 `https://img.example.com/`，或直连源站 `http://<your-api-host>/imagehost`）。
2. 使用已注册的图库邮箱账号密码登录（如 `name@example.com`），或切换到「邀请码注册」填入管理员发放的邀请码开户。
3. 点击选图、拖拽图片或直接 `Ctrl + V` 粘贴截图上传，即可即时复制全球 HTTPS / 源站直连外链及 Markdown / HTML / BBCode；上传文件自动归入你的 `🌐 公共图床` 图库且不干扰微信搜图。

---

## 🚀 服务端部署（Docker）

### 1. 准备与启动主服务
```bash
# 同步最新词库引擎到服务目录
cp src/search/fuzzy_search.mjs services/picture-api/fuzzy_search.mjs

# 配置环境变量（设置强随机口令）
cd services/picture-api
cp .env.example .env
# 编辑 .env 填入强随机口令与图床根域名，并收紧权限
chmod 600 .env

# 启动容器（默认映射宿主机 80 -> 容器 8088）
docker compose up -d --build
```

### 2. 核心环境变量说明（`services/picture-api/.env`）

| 变量名 | 必选 | 默认值 / 示例 | 说明 |
| :--- | :---: | :--- | :--- |
| `PM_API_TOKEN` | **是** | — | 主管理员访问口令（至少 8 位强随机字符，可用 `openssl rand -hex 16` 生成） |
| `PORT` | 否 | `8088` | 容器内部监听端口 |
| `PM_PUBLIC_IMAGE_BASE_URL` | 否 | `https://img.example.com` | 全球 HTTPS 图床 CDN 对外根地址（未配置时回退当前请求 Origin） |
| `PM_CN_IMAGE_BASE_URL` | 否 | `http://your-server-ip` | 源站/国内直连图床备用根地址（未配置时回退当前请求 Origin） |
| `PM_IMAGEHOST_MAX_BYTES` | 否 | `31457280`（30 MiB） | 独立网页图床单张图片上传大小上限（受 `PM_SINGLE_UPLOAD_MAX_BYTES` 封顶） |
| `PM_STAFF_TOKEN` | 否 | — | 外部协作/客服只读口令：硬锁仅返回业务样品，私密与图床外链接口强制返回 `403` |
| `PM_TAGGER_TOKEN` | 否 | — | 后台异步打标 Worker 最小权限令牌（仅允许访问 `/api/tagging/*`） |
| `PM_COLD_TOKEN` | 否 | — | 冷存储归档与备份最小权限令牌（仅允许访问 `/api/cold/*`） |
| `PM_COLD_BRIDGE_URL` | 否 | `http://172.17.0.1:18099` | 可选海外冷桥隧道地址，用于冷原图回源及方案二免费 Gemini Web |
| `PM_COLD_BRIDGE_TOKEN` | 否 | 回退 `PM_COLD_TOKEN` | 与海外冷桥通信的共享鉴权令牌 |
| `PM_VISION_API_URL` / `PM_VISION_API_KEY` / `PM_VISION_MODEL` | 否 | — | 可选服务端直连 OpenAI 兼容视觉模型的接口地址、密钥与模型名 |
| `PM_SINGLE_UPLOAD_MAX_BYTES` | 否 | `134217728`（128 MiB） | 单次直传请求上限，超过后客户端自动走分片断点续传 |
| `MAX_UPLOAD_BYTES` | 否 | `12884901888`（12 GiB） | 单文件/大视频最大允许上传大小 |
| `PM_USER_QUOTA_BYTES` / `PM_OWNER_QUOTA_BYTES` | 否 | `200 GiB` / `10 TiB` | 普通邮箱账号与主账号默认存储配额 |

#### 可选：独立图床隔离代理环境变量（`scripts/storage/sg_public_img_proxy.py`）

| 变量名 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `PM_PUBLIC_IMG_BIND` | `127.0.0.1` | 隔离代理监听地址（推荐仅绑定回环地址交由 Cloudflare Tunnel 接入） |
| `PM_PUBLIC_IMG_PORT` | `18100` | 隔离代理监听端口 |
| `PM_PUBLIC_IMG_ORIGIN` | `http://127.0.0.1:8088` | 上游主业务服务器源站地址（如 `http://your-server-ip`） |
| `PM_PUBLIC_IMG_TIMEOUT` | `45` | 回源请求超时时间（秒） |
| `PM_PUBLIC_IMG_MAX_UPLOAD` | `33554432`（32 MiB） | 代理层单次请求最大上传体限制（匹配 Cloudflare 免费版 100 MB 限额并留足余量） |

启动示例（配合 systemd 与 Cloudflare Tunnel 将 `https://img.example.com` 指向 `http://127.0.0.1:18100`）：
```bash
PM_PUBLIC_IMG_ORIGIN="http://your-server-ip" python3 scripts/storage/sg_public_img_proxy.py
```

### 3. 数据目录挂载与验证
默认 `docker-compose.yml` 挂载宿主机 `/opt/apps/picture-api/` 下的 `users-data`（SQLite 与上传热缓存）、`media/samples`、`media/private-media`、`catalog` 与 `apk`（OTA 分发目录）。
启动后可检查健康状态：
```bash
curl -s http://127.0.0.1/health
```
本地修改后端代码后，可直接运行自动化回归测试套件（Node 22+，零依赖）：
```bash
node tests/test_v3_stage2_tagging.mjs
node tests/test_v3_stage3_sorting.mjs
node tests/test_v3_stage35_ai_search.mjs
node tests/test_v3_stage36_image_host.mjs
```

---

## 📂 目录结构

| 路径 | 说明 |
| :--- | :--- |
| `src/search/fuzzy_search.mjs` | 零依赖中文谐音、模糊音、底盘号组合与领域同义词检索引擎 |
| `services/picture-api/` | Node.js 22 后端核心（`server.mjs`、`ai_search.mjs`、`storage_db.mjs`、`users_store.mjs`、`public/index.html`、`public/imagehost.html`、`Dockerfile`、`docker-compose.yml`） |
| `android/` | 原生 Kotlin 安卓客户端（悬浮搜图、原生相册与无损原图下载、图床外链管理、多账号同步、AI 方案管理与 OTA 更新） |
| `scripts/storage/` | 可选海外节点服务与存储工具：`sg_public_img_proxy.py`（图床最小白名单隔离代理）、`sg_gdrive_bridge.py`（Google Drive 分片回源、每日备份与免费 Gemini Web 代理）等 |
| `scripts/tagger/` | 可选后台异步视觉打标 Worker 脚本 |
| `tests/` | 覆盖搜索词库、多账号 ACL、分片上传、冷热存储、排序、AI 深搜及全球图床/独立网页门户的自动化测试套件 |
| `.github/workflows/build-android-apk.yml` | GitHub Actions 自动校验后端语法/测试并编译发布 Android APK |
| `docs/` | 分阶段架构设计与演进蓝图（`BLUEPRINT_V2.md`、`BLUEPRINT_V3.md`） |
