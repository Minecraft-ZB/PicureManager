# PictureManager · 智能改装样品图库与微信贴边悬浮搜图助手

一套面向高频微信沟通场景（以豪车 / 汽车改装外观与配件样品为例，词典可按行业自由替换）的**自托管图库检索 + 安卓微信贴边悬浮搜图发图系统**。

## 核心亮点

- **零依赖中文谐音 & 混合字搜索引擎**（`src/search/fuzzy_search.mjs`）：
  - 支持普通话同音字与南方口音模糊音（`zh/z`、`ch/c`、`sh/s`、`n/l`、`in/ing`、`en/eng`、`an/ang`），例如 `苦力兰满锁里` 自动识别为 `库里南 + Mansory`、`轮古` 识别为 `轮毂`；
  - 支持中英数无空格连打（如 `库里南mansory前杠`、`大鸡63机盖`、`塞纳改lm`、`971topcar`）与拼音/首字母检索；
  - 毫秒级内存响应，零第三方 npm 依赖。
- **安卓微信贴边悬浮搜图助手**（`android/`，原生 Kotlin）：
  - **不强迫换掉习惯输入法**：只在微信右侧边缘缩成一个可拖动半透明小圆球，点开原地弹出半屏搜图面板；
  - **语音 + 打字 + 热门大按钮**：支持系统语音听写、谐音搜图与一键快捷标签；
  - **0 封号风控双通道发图**（绝不做无障碍模拟自动点击外挂）：
    - 单张极速：高清图写入系统最新相册，切回微信点 `+` 立刻弹出「你可能要发送的照片」气泡免选人直发；
    - 多张原图：勾选 1～9 张走微信官方原生分享页一次发送。
- **双口令权限与私密分区硬隔离**（`services/picture-api/`）：
  - 支持把私密家庭照与业务样品物理分目录隔离、同时纳入统一检索；
  - **默认仅搜业务样品**，且安卓悬浮面板空闲 5 分钟自动复位隐藏私密区防误发；
  - 支持配置独立的外部协作/客服口令（`PM_STAFF_TOKEN`）：服务端硬锁仅返回样品库、私密媒体接口返回 `403`，网页与 App 自动隐藏私密开关，方便安全分享给客服或合作方使用。

---

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `src/search/fuzzy_search.mjs` | 零依赖中文谐音、口音模糊拼音、混合字切词与领域同义词搜索引擎 |
| `services/picture-api/` | Node.js 22 零依赖搜索与鉴权图床服务（含手机/电脑自适应网页与 Docker 部署配置） |
| `android/` | 原生 Kotlin 安卓「微信贴边悬浮搜图助手」工程 |
| `infra/postgres/` | PostgreSQL 16 资产与去重表结构（`02_picture_manager_schema.sql`） |
| `scripts/` | 批量视觉分拣打标与 PostgreSQL 入库/索引导出脚本 |
| `.github/workflows/build-android-apk.yml` | GitHub Actions 自动验证后端与编译发布安卓 APK 工作流 |

---

## 快速使用

### 1. 下载安装安卓客户端（零环境编译）
推送代码或打标签（如 `v0.1.0-mvp`）后，GitHub Actions 会自动编译 `PictureManager-Android-debug.apk` 并上传至 **Actions Artifacts** 与 **GitHub Releases**。
直接下载安装到安卓手机，在首页填入你的图库服务地址和访问口令，开启「悬浮窗」与「麦克风」权限即可在微信内使用。

### 2. 部署搜索与图床后端（Docker）
```bash
cp src/search/fuzzy_search.mjs services/picture-api/fuzzy_search.mjs
cd services/picture-api
cp .env.example .env
# 编辑 .env 填入强随机口令 PM_API_TOKEN（以及可选的外部分享只读口令 PM_STAFF_TOKEN）
chmod 600 .env
docker compose up -d --build
```
将清洗生成的 `search_catalog.json` 放入宿主目录 `/opt/apps/picture-api/catalog/`，调用 `POST /api/admin/reload`（带 `X-API-Token`）即可零停机热加载索引。
