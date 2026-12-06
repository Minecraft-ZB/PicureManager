import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  EXT_MIME_MAP,
  LIB_LEGACY_PRIVATE,
  LIB_LEGACY_SAMPLES,
  TRASH_RETENTION_DAYS,
  UsersStore,
  indexCatalogRow,
  resolveSafeMediaFormat,
} from './users_store.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const fuzzyMod = await import(
  fs.existsSync(path.join(__dirname, 'fuzzy_search.mjs'))
    ? './fuzzy_search.mjs'
    : '../../src/search/fuzzy_search.mjs'
);
const { normalizeText, parseQuery, scoreItemAgainstQuery } = fuzzyMod;

const PORT = Number(process.env.PORT || 8088);
const API_TOKEN = (process.env.PM_API_TOKEN || '').trim();
const STAFF_TOKEN = (process.env.PM_STAFF_TOKEN || '').trim();
const TAGGER_TOKEN = (process.env.PM_TAGGER_TOKEN || '').trim();
const VISION_API_URL = (process.env.PM_VISION_API_URL || '').trim();
const VISION_API_KEY = (process.env.PM_VISION_API_KEY || '').trim();
const VISION_MODEL = (process.env.PM_VISION_MODEL || '').trim();
const DIRECT_VISION_ENABLED = Boolean(VISION_API_URL && VISION_API_KEY && VISION_MODEL);
const SAMPLES_ROOT = path.resolve(process.env.SAMPLES_ROOT || '/data/samples');
const PRIVATE_ROOT = path.resolve(process.env.PRIVATE_ROOT || '/data/private-media');
const APK_ROOT = path.resolve(process.env.APK_ROOT || '/data/apk');
const USERS_ROOT = path.resolve(process.env.USERS_ROOT || '/data/users');
const CATALOG_PATH = path.resolve(process.env.CATALOG_PATH || '/data/catalog/search_catalog.json');
const INDEX_HTML_PATH = path.join(__dirname, 'public', 'index.html');
const MAX_UPLOAD_BYTES = Number(process.env.MAX_UPLOAD_BYTES || 100 * 1024 * 1024);
const MAX_THUMB_BYTES = 1024 * 1024;

if (!API_TOKEN || API_TOKEN.length < 8) {
  console.error('FATAL: PM_API_TOKEN must be set (>= 8 chars)');
  process.exit(1);
}

const SESSION_COOKIE_NAME = 'pm_session';
const SESSION_SIG_ADMIN = crypto.createHmac('sha256', API_TOKEN).update('pm-session-admin-v1').digest('hex');
const SESSION_SIG_STAFF = STAFF_TOKEN
  ? crypto.createHmac('sha256', STAFF_TOKEN).update('pm-session-staff-v1').digest('hex')
  : '';

const usersStore = new UsersStore(USERS_ROOT);
// Hourly automatic sweep for expired 30-day Recycle Bin entries (.unref() so short-lived scripts/tests exit cleanly)
const trashPurgeTimer = setInterval(() => {
  try {
    const res = usersStore.purgeExpiredTrash();
    if (res.purged_count > 0) {
      console.log(`[trash] auto-purged ${res.purged_count} expired item(s)`);
    }
  } catch (err) {
    console.warn('[trash] auto-purge warning:', err.message);
  }
}, 60 * 60 * 1000);
if (typeof trashPurgeTimer.unref === 'function') trashPurgeTimer.unref();

let state = {
  loadedAt: null,
  totalActive: 0,
  sampleActive: 0,
  privateActive: 0,
  sampleItems: [],
  privateItems: [],
  brandCounts: [],
};

function computeBrandCounts(items) {
  const brandMap = new Map();
  for (const row of items) {
    if (row.scope === 'sample' && row.brand && row.brand !== '未知') {
      brandMap.set(row.brand, (brandMap.get(row.brand) || 0) + 1);
    }
  }
  return [...brandMap.entries()]
    .sort((a, b) => b[1] - a[1])
    .slice(0, 20)
    .map(([brand, count]) => ({ brand, count }));
}

const COLOR_ONLY_CONCEPTS = new Set(['black', 'white', 'gray', 'silver', 'red', 'blue', 'green', 'yellow']);
const CHAT_SHORT_STOPWORDS = new Set([
  '好的', '收到', '谢谢', '感谢', '可以', '没有', '不是', '怎么', '什么', '哪里', '为什么',
  '你好', '您好', '早上好', '晚上好', '晚安', '拜拜', '再见', '辛苦', '麻烦', '稍等', '马上',
  '吃饭', '睡觉', '上班', '下班', '开会', '休息', '回家', '出发', '到了', '在吗', '干嘛',
  '今天', '明天', '昨天', '现在', '刚才', '一会', '以后', '之前', '最近', '今年', '明年',
  '这里', '那里', '我们', '你们', '他们', '自己', '大家', '别人', '朋友', '老板', '客户',
  '已经', '正在', '一下', '这个', '那个', '一个', '一些', '很多', '比较', '非常', '特别',
  '变化', '工作', '学习', '生活', '东西', '问题', '时间', '地方', '喜欢', '开心', '高兴',
  '图片', '照片', '视频', '录像', '动图', '测试', '表情', '文件', '女孩', '男孩', '女生', '男生',
  '手机', '电脑', '微信', '群里', '发给', '看看', '发来', '过来', '过去', '回来', '出来',
]);
const WECHAT_FILLER_PREFIX_RE = /^(请|帮我|给我|发我|发个|发一张|发张|发一下|来个|来一张|来张|找个|找一张|找张|找一下|搜个|搜一下|看看|有没有|要个|要张|想要)+/;
const WECHAT_FILLER_SUFFIX_RE = /(的图|的图片|的表情|的表情包|的动图|的视频|照片|图片|动图|视频|一下|吧|呀|啊|呢|嘛|哦|哈|咯)+$/;

function escapeRegExp(s) {
  return String(s).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function matchDynamicSentenceItems(rawQ, scopedItems) {
  const cleanQ = normalizeText(rawQ);
  const compactQ = cleanQ.replace(/\s+/g, '');
  if (compactQ.length < 2) {
    return { matched: [], suggestedQuery: '', notes: [] };
  }

  const hasSentencePunct = /[，。！？、；：,.!?]/.test(String(rawQ || ''));
  const strippedCore = compactQ
    .replace(WECHAT_FILLER_PREFIX_RE, '')
    .replace(WECHAT_FILLER_SUFFIX_RE, '');
  const coreQ = strippedCore.length >= 2 ? strippedCore : compactQ;
  const coreIsCjk = /[\u4e00-\u9fff]/.test(coreQ);
  const allowShortPartial =
    !hasSentencePunct &&
    compactQ.length <= 10 &&
    coreQ.length >= 2 &&
    coreQ.length <= 6 &&
    !/^\d+$/.test(coreQ) &&
    !CHAT_SHORT_STOPWORDS.has(coreQ) &&
    (coreIsCjk || coreQ.length >= 3);

  const matched = [];

  for (const item of scopedItems) {
    const tags = item._autoTags;
    if (!Array.isArray(tags) || tags.length === 0) continue;

    // Rule 1: Full semantic tag appears inside the WeChat sentence (works for short & long chat messages)
    const directHits = [];
    for (const tag of tags) {
      let hit = false;
      if (tag.isCjk) {
        hit = compactQ.includes(tag.norm);
      } else {
        hit = new RegExp(`(?<![a-z0-9])${escapeRegExp(tag.norm)}(?![a-z0-9])`).test(cleanQ);
      }
      if (hit) {
        if (!directHits.some((prev) => prev.norm.includes(tag.norm))) {
          directHits.push(tag);
        }
      }
    }

    if (directHits.length > 0) {
      let score = 0;
      const reasons = [];
      for (const h of directHits) {
        score += 34 + Math.min(h.norm.length, 10) * 4;
        if (h.norm === compactQ || h.norm === coreQ) score += 10;
        reasons.push(`${h.display}(AI标签)`);
      }
      matched.push({ item, score, reasons, hitTerms: directHits.map((h) => h.norm) });
      continue;
    }

    // Rule 2: Focused short keyword inside concise entity tags (e.g., "小猪" -> "粉色小猪", "发个女仆" -> "蓝发女仆")
    if (allowShortPartial) {
      let bestTag = null;
      for (const tag of tags) {
        if (tag.norm.length > 8) continue;
        if (tag.norm.includes(coreQ)) {
          if (!bestTag || tag.norm.length < bestTag.norm.length) {
            bestTag = tag;
          }
        }
      }
      if (bestTag) {
        const startsBonus = bestTag.norm.startsWith(coreQ) ? 6 : 0;
        const score = 24 + coreQ.length * 3 + startsBonus;
        matched.push({
          item,
          score,
          reasons: [`${coreQ}→${bestTag.display}(标签联想)`],
          hitTerms: [coreQ],
        });
      }
    }
  }

  if (matched.length === 0) {
    return { matched: [], suggestedQuery: '', notes: [] };
  }

  matched.sort((a, b) => b.score - a.score || (b.item.cap || '').localeCompare(a.item.cap || ''));
  const topTerms = matched[0].hitTerms
    .filter((t, i, arr) => !arr.some((other, j) => j !== i && other.length > t.length && other.includes(t)))
    .slice(0, 2);
  const suggestedQuery = topTerms.join(' ');
  const notes = topTerms.map((t) => `${t}（AI标签联想）`);
  return { matched, suggestedQuery, notes };
}

function loadCatalog() {
  if (!fs.existsSync(CATALOG_PATH)) {
    console.warn('Catalog file not found yet:', CATALOG_PATH);
    return;
  }
  const t0 = Date.now();
  const raw = JSON.parse(fs.readFileSync(CATALOG_PATH, 'utf8'));
  const sampleItems = [];
  const privateItems = [];

  for (const row of raw.items || []) {
    const isPriv = row.scope === 'private_family';
    const libId = isPriv ? LIB_LEGACY_PRIVATE : LIB_LEGACY_SAMPLES;
    const libName = isPriv ? '历史私密家庭库' : '历史改装样品库';
    const indexed = indexCatalogRow(
      { ...row, media_origin: 'legacy', ext: 'jpg', mime: 'image/jpeg', media_kind: 'image' },
      'owner',
      libId,
      libName
    );
    if (isPriv) privateItems.push(indexed);
    else sampleItems.push(indexed);
  }

  state = {
    loadedAt: new Date().toISOString(),
    totalActive: sampleItems.length + privateItems.length,
    sampleActive: sampleItems.length,
    privateActive: privateItems.length,
    sampleItems,
    privateItems,
    brandCounts: computeBrandCounts(sampleItems),
  };
  console.log(
    `[catalog] loaded ${state.totalActive} legacy items (sample=${state.sampleActive}, private=${state.privateActive}) in ${Date.now() - t0}ms`
  );
}

loadCatalog();

function getActiveLegacyCounts() {
  let sample = 0;
  const sampleCovers = [];
  for (const it of state.sampleItems) {
    if (!usersStore.isLegacyItemDeleted(it.id)) {
      sample++;
      if (sampleCovers.length < 4) sampleCovers.push(`/media/samples/thumbs/${it.id}.jpg`);
    }
  }
  let priv = 0;
  const privateCovers = [];
  for (const it of state.privateItems) {
    if (!usersStore.isLegacyItemDeleted(it.id)) {
      priv++;
      if (privateCovers.length < 4) privateCovers.push(`/media/private/thumbs/${it.id}.jpg`);
    }
  }
  return { sample, private: priv, sampleCovers, privateCovers };
}

function parseCookies(req) {
  const hdr = req.headers.cookie || '';
  const out = {};
  for (const part of hdr.split(';')) {
    const idx = part.indexOf('=');
    if (idx > 0) {
      out[part.slice(0, idx).trim()] = decodeURIComponent(part.slice(idx + 1).trim());
    }
  }
  return out;
}

function safeEq(a, b) {
  const ba = Buffer.from(String(a || ''));
  const bb = Buffer.from(String(b || ''));
  if (ba.length !== bb.length) return false;
  return crypto.timingSafeEqual(ba, bb);
}

function safeDecodeHeader(val) {
  const s = String(val || '').trim();
  if (!s) return '';
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
}

function extractBearerOrTokenCandidates(req, urlObj) {
  const candidates = [];
  const auth = req.headers.authorization || '';
  if (auth.startsWith('Bearer ')) candidates.push(auth.slice(7).trim());
  const xTok = req.headers['x-api-token'];
  if (xTok) candidates.push(String(xTok).trim());
  const qTok = urlObj.searchParams.get('token');
  if (qTok) candidates.push(qTok.trim());
  const cookies = parseCookies(req);
  const ck = cookies[SESSION_COOKIE_NAME] || '';
  if (ck) candidates.push(ck);
  return { candidates, cookieVal: ck };
}

function resolveAuth(req, urlObj) {
  const { candidates, cookieVal } = extractBearerOrTokenCandidates(req, urlObj);

  for (const tok of candidates) {
    if (!tok) continue;
    if (safeEq(tok, API_TOKEN)) {
      const owner = usersStore.getUser('owner');
      return {
        userId: 'owner',
        role: 'admin',
        isOwner: true,
        canAccessPrivate: true,
        email: owner?.email || '',
        displayName: owner?.display_name || '主管理员',
        quotaMaxItems: owner?.quota_max_items || 100000,
        quotaMaxBytes: usersStore.getUserQuotaBytes('owner'),
        authType: 'legacy_token',
        rawSessionToken: '',
      };
    }
    if (TAGGER_TOKEN && safeEq(tok, TAGGER_TOKEN)) {
      return {
        userId: 'tagger_worker',
        role: 'tagger',
        isOwner: false,
        isTagger: true,
        canAccessPrivate: false,
        email: '',
        displayName: 'AI打标服务',
        quotaMaxItems: 0,
        quotaMaxBytes: 0,
        authType: 'tagger_token',
        rawSessionToken: '',
      };
    }
    if (STAFF_TOKEN && safeEq(tok, STAFF_TOKEN)) {
      return {
        userId: 'owner',
        role: 'staff',
        isOwner: false,
        canAccessPrivate: false,
        email: '',
        displayName: '外部只读',
        quotaMaxItems: 0,
        quotaMaxBytes: 0,
        authType: 'legacy_token',
        rawSessionToken: '',
      };
    }
    if (tok.startsWith('pmu_')) {
      const resolved = usersStore.resolveSessionToken(tok);
      if (resolved) {
        const u = resolved.user;
        const isOwner = u.role === 'owner';
        return {
          userId: u.id,
          role: isOwner ? 'admin' : 'user',
          isOwner,
          canAccessPrivate: true,
          email: u.email || '',
          displayName: u.display_name || u.id,
          quotaMaxItems: u.quota_max_items || 10000,
          quotaMaxBytes: usersStore.getUserQuotaBytes(u.id),
          authType: 'session',
          rawSessionToken: tok,
        };
      }
    }
  }

  if (cookieVal && safeEq(cookieVal, SESSION_SIG_ADMIN)) {
    const owner = usersStore.getUser('owner');
    return {
      userId: 'owner',
      role: 'admin',
      isOwner: true,
      canAccessPrivate: true,
      email: owner?.email || '',
      displayName: owner?.display_name || '主管理员',
      quotaMaxItems: owner?.quota_max_items || 100000,
      quotaMaxBytes: usersStore.getUserQuotaBytes('owner'),
      authType: 'cookie',
      rawSessionToken: '',
    };
  }
  if (SESSION_SIG_STAFF && cookieVal && safeEq(cookieVal, SESSION_SIG_STAFF)) {
    return {
      userId: 'owner',
      role: 'staff',
      isOwner: false,
      canAccessPrivate: false,
      email: '',
      displayName: '外部只读',
      quotaMaxItems: 0,
      quotaMaxBytes: 0,
      authType: 'cookie',
      rawSessionToken: '',
    };
  }
  return null;
}

/**
 * Gathers all visible items across the user's currently ENABLED accessible libraries
 * (strictly respecting library isolation, per-user enable/disable toggles, and deleted tombstones).
 */
function linkOrCopyFile(srcPath, dstPath) {
  if (fs.existsSync(dstPath)) return;
  fs.mkdirSync(path.dirname(dstPath), { recursive: true });
  try {
    fs.linkSync(srcPath, dstPath);
  } catch {
    fs.copyFileSync(srcPath, dstPath);
  }
}

function findLegacyItemMeta(libId, itemId) {
  const clean = String(itemId || '').trim().toLowerCase();
  const pool = libId === LIB_LEGACY_PRIVATE ? state.privateItems : libId === LIB_LEGACY_SAMPLES ? state.sampleItems : null;
  if (!pool) return null;
  return pool.find((it) => String(it.id).toLowerCase() === clean) || null;
}

function findLegacyItemWithPaths(libId, itemId) {
  const meta = findLegacyItemMeta(libId, itemId);
  if (!meta) return null;
  const root = libId === LIB_LEGACY_PRIVATE ? PRIVATE_ROOT : SAMPLES_ROOT;
  return {
    meta,
    origPath: path.join(root, 'previews', `${meta.id}.jpg`),
    thumbPath: path.join(root, 'thumbs', `${meta.id}.jpg`),
  };
}

function getEnabledItemsForAuth(auth, filterLibId = '') {
  const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
  const out = [];

  for (const lib of libs) {
    if (filterLibId && lib.id !== filterLibId) continue;
    if (!filterLibId && !lib.enabled) continue;

    // Equal rights: ALL libraries may contain newly uploaded/copied disk items (newest first!)
    const diskItems = usersStore.getCustomLibItems(lib.id);
    for (const it of diskItems) out.push(it);

    if (lib.kind === 'legacy_sample') {
      for (const it of state.sampleItems) {
        if (!usersStore.isLegacyItemDeleted(it.id)) {
          out.push(it.library_name === lib.name ? it : { ...it, library_name: lib.name });
        }
      }
    } else if (lib.kind === 'legacy_private') {
      if (auth.canAccessPrivate && usersStore.canUserReadLibrary(auth, LIB_LEGACY_PRIVATE)) {
        for (const it of state.privateItems) {
          if (!usersStore.isLegacyItemDeleted(it.id)) {
            out.push(it.library_name === lib.name ? it : { ...it, library_name: lib.name });
          }
        }
      }
    }
  }

  return out;
}

function normalizeFolderName(raw) {
  const s = String(raw || '').trim();
  return s || '未分类';
}

function listFoldersForItems(items, scope) {
  const map = new Map();
  let total = 0;
  for (const item of items) {
    if (scope === 'sample' && item.scope !== 'sample') continue;
    if (scope === 'private' && item.scope !== 'private_family') continue;
    total += 1;
    const name = normalizeFolderName(item.folder);
    const cur = map.get(name);
    if (cur) {
      cur.count += 1;
      if (item.scope === 'private_family') cur.has_private = true;
    } else {
      map.set(name, {
        name,
        count: 1,
        has_private: item.scope === 'private_family',
      });
    }
  }
  const folders = [...map.values()].sort((a, b) => b.count - a.count || a.name.localeCompare(b.name, 'zh-CN'));
  return { total, folders };
}

function formatApiItem(auth, item, score = 0, reasons = []) {
  const isPriv = item.scope === 'private_family';
  const ext = item.ext || 'jpg';
  const mime = item.mime || EXT_MIME_MAP[ext] || 'image/jpeg';
  const mediaKind = item.media_kind || 'image';
  const libId = item.library_id || (isPriv ? LIB_LEGACY_PRIVATE : LIB_LEGACY_SAMPLES);
  const libObj = usersStore.getLibrary(libId);
  const libName = libObj?.name || item.library_name || '';
  const perm = usersStore.getUserLibraryPermission(auth, libId);
  const canDelete = perm === 'owner' || (perm === 'write' && libObj?.kind === 'custom');

  let thumbUrl;
  let previewUrl;
  let originalUrl;
  if (item.media_origin === 'lib') {
    thumbUrl = `/media/lib/${libId}/thumbs/${item.id}.jpg`;
    originalUrl = `/media/lib/${libId}/originals/${item.id}.${ext}`;
    previewUrl = originalUrl;
  } else {
    const mediaPrefix = isPriv ? '/media/private' : '/media/samples';
    thumbUrl = `${mediaPrefix}/thumbs/${item.id}.jpg`;
    previewUrl = `${mediaPrefix}/previews/${item.id}.jpg`;
    originalUrl = previewUrl;
  }

  return {
    id: item.id,
    library_id: libId,
    library_name: libName,
    can_delete: canDelete,
    scope: item.scope,
    is_private: isPriv,
    pool: item.pool,
    folder: item.folder || '',
    orig_name: item.orig_name || '',
    ext,
    mime,
    media_kind: mediaKind,
    size_bytes: Number(item.size_bytes || 0),
    duration_ms: Number(item.duration_ms || 0),
    tag_status: item.tag_status || 'done',
    brand: item.brand || '',
    model: item.model || '',
    year: item.year || '',
    kit: item.kit || '',
    parts: item.parts || [],
    color: item.color || '',
    standalone: Boolean(item.standalone),
    summary: item.summary || '',
    ocr_text: item.ocr_text || '',
    conf: item.conf || 0,
    w: item.w || 0,
    h: item.h || 0,
    cap: item.cap || '',
    score,
    match_reasons: reasons,
    thumb_url: thumbUrl,
    preview_url: previewUrl,
    original_url: originalUrl,
  };
}

function sendJson(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

function readBody(req, maxBytes = 65536) {
  return new Promise((resolve, reject) => {
    let data = '';
    req.on('data', (chunk) => {
      data += chunk;
      if (data.length > maxBytes) {
        reject(new Error('Body too large'));
        req.destroy();
      }
    });
    req.on('end', () => resolve(data));
    req.on('error', reject);
  });
}

function streamRequestToTempFile(req, tmpPath, maxBytes) {
  return new Promise((resolve, reject) => {
    fs.mkdirSync(path.dirname(tmpPath), { recursive: true });
    const out = fs.createWriteStream(tmpPath, { mode: 0o640 });
    const hash = crypto.createHash('sha256');
    let bytes = 0;
    let settled = false;

    function fail(err) {
      if (settled) return;
      settled = true;
      try { out.destroy(); } catch {}
      try { if (fs.existsSync(tmpPath)) fs.unlinkSync(tmpPath); } catch {}
      reject(err);
    }

    req.on('data', (chunk) => {
      if (settled) return;
      bytes += chunk.length;
      if (bytes > maxBytes) {
        const err = new Error('LIMIT_EXCEEDED');
        err.code = 'LIMIT_EXCEEDED';
        req.pause();
        fail(err);
        return;
      }
      hash.update(chunk);
      if (!out.write(chunk)) {
        req.pause();
        out.once('drain', () => {
          if (!settled) req.resume();
        });
      }
    });

    req.on('aborted', () => fail(new Error('CLIENT_ABORTED')));
    req.on('error', fail);
    out.on('error', fail);

    req.on('end', () => {
      if (settled) return;
      out.end(() => {
        if (settled) return;
        settled = true;
        resolve({ bytes, sha256: hash.digest('hex') });
      });
    });
  });
}

function serveValidatedFile(req, res, full, allowedRootDir, cacheControl = 'private, max-age=2592000, immutable') {
  const resolvedRoot = path.resolve(allowedRootDir);
  const resolvedFull = path.resolve(full);
  if (!resolvedFull.startsWith(resolvedRoot + path.sep) || !fs.existsSync(resolvedFull)) {
    return sendJson(res, 404, { error: 'Media file not found' });
  }
  const ext = path.extname(resolvedFull).replace(/^\./, '').toLowerCase();
  const contentType = EXT_MIME_MAP[ext] || 'application/octet-stream';
  const stat = fs.statSync(resolvedFull);
  const totalSize = stat.size;
  const rangeHdr = req.headers.range;

  if (rangeHdr && /^bytes=\d*-\d*$/.test(rangeHdr.trim())) {
    const [rawStart, rawEnd] = rangeHdr.trim().replace(/^bytes=/, '').split('-');
    let start = rawStart ? Number(rawStart) : 0;
    let end = rawEnd ? Number(rawEnd) : totalSize - 1;
    if (!rawStart && rawEnd) {
      const suffix = Number(rawEnd);
      start = Math.max(0, totalSize - suffix);
      end = totalSize - 1;
    }
    if (Number.isNaN(start) || Number.isNaN(end) || start > end || start >= totalSize) {
      res.writeHead(416, { 'Content-Range': `bytes */${totalSize}` });
      return res.end();
    }
    end = Math.min(end, totalSize - 1);
    const chunkLen = end - start + 1;
    res.writeHead(206, {
      'Content-Type': contentType,
      'Content-Range': `bytes ${start}-${end}/${totalSize}`,
      'Accept-Ranges': 'bytes',
      'Content-Length': chunkLen,
      'X-Content-Type-Options': 'nosniff',
      'Cache-Control': cacheControl,
    });
    if (req.method === 'HEAD') return res.end();
    return fs.createReadStream(resolvedFull, { start, end }).pipe(res);
  }

  res.writeHead(200, {
    'Content-Type': contentType,
    'Content-Length': totalSize,
    'Accept-Ranges': 'bytes',
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': cacheControl,
  });
  if (req.method === 'HEAD') return res.end();
  fs.createReadStream(resolvedFull).pipe(res);
}

function resolveTaggingMediaFile(libId, assetId, variant = 'auto') {
  const root = usersStore.getCustomLibMediaRoot(libId);
  if (!root) return null;
  const row = usersStore.getCustomLibItems(libId).find((it) => it.id === assetId);
  if (!row) return null;

  const thumbPath = path.join(root, 'thumbs', `${assetId}.jpg`);
  const origPath = path.join(root, 'originals', `${assetId}.${row.ext}`);
  const hasThumb = fs.existsSync(thumbPath);
  const hasOrig = fs.existsSync(origPath);

  if (variant === 'thumb') {
    if (hasThumb) return { filePath: thumbPath, rootDir: root, mime: 'image/jpeg' };
    if (hasOrig && row.media_kind !== 'video') return { filePath: origPath, rootDir: root, mime: row.mime || 'image/jpeg' };
    return null;
  }
  if (variant === 'original') {
    if (hasOrig) return { filePath: origPath, rootDir: root, mime: row.mime || 'application/octet-stream' };
    return null;
  }

  // auto: crisp original for static images <= 4MB (maximizes OCR/detail accuracy), JPEG thumb for videos/GIFs/large files
  const supportedDirectImage = row.media_kind === 'image' && ['jpg', 'jpeg', 'png', 'webp'].includes(String(row.ext || '').toLowerCase());
  if (supportedDirectImage && hasOrig) {
    try {
      if (fs.statSync(origPath).size <= 4 * 1024 * 1024) {
        return { filePath: origPath, rootDir: root, mime: row.mime || 'image/jpeg' };
      }
    } catch {}
  }
  if (hasThumb) return { filePath: thumbPath, rootDir: root, mime: 'image/jpeg' };
  if (hasOrig && row.media_kind !== 'video') return { filePath: origPath, rootDir: root, mime: row.mime || 'image/jpeg' };
  return null;
}

const DIRECT_VISION_PROMPT = `你是图库智能视觉分类与标签助手。请分析这张图片（若是视频则为视频关键帧）并只输出严格 JSON：
{
  "category": "car_mod_sample|meme_or_sticker|anime_or_illustration|product_or_part|chat_screenshot|document_or_receipt|portrait_or_life|scene_or_pet|other",
  "brand": "若为汽车/改装件填标准中文品牌，否则空串",
  "model": "若为汽车/改装件填标准中文车型，否则空串",
  "year": "年代款或底盘代号，无则空串",
  "kit": "改装套件风格，无则空串",
  "parts": ["3到6个核心中文标签或车体部位，如 大灯、碳纤维饰条、猫耳女仆、表情包、小猪"],
  "color": "主色调，无则空串",
  "standalone": false,
  "ocr_text": "完整抄录图片里清晰可见的中文或英文文字，无文字填闭空串",
  "aliases": ["6到12个便于日常中文语音与关键字检索的同义词/短语/台词关键词"],
  "summary": "15到45字自然简洁的中文画面描述",
  "confidence": "high|medium|low"
}`;

async function maybeRunDirectVisionForItem(libId, assetId) {
  if (!DIRECT_VISION_ENABLED) return;
  const media = resolveTaggingMediaFile(libId, assetId, 'auto');
  if (!media) return;
  try {
    const claimed = usersStore.claimPendingTaggingItems(1, 'direct-vision-api', { skipThumbGrace: true });
    const hit = claimed.find((c) => c.library_id === libId && c.id === assetId);
    if (!hit) return;
    const b64 = fs.readFileSync(media.filePath).toString('base64');
    const dataUrl = `data:${media.mime};base64,${b64}`;
    const resp = await fetch(VISION_API_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${VISION_API_KEY}`,
      },
      body: JSON.stringify({
        model: VISION_MODEL,
        temperature: 0.1,
        response_format: { type: 'json_object' },
        messages: [
          {
            role: 'user',
            content: [
              { type: 'text', text: `${DIRECT_VISION_PROMPT}\n目录名：${hit.folder}\n原文件名：${hit.orig_name}` },
              { type: 'image_url', image_url: { url: dataUrl } },
            ],
          },
        ],
      }),
    });
    if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
    const data = await resp.json();
    const raw = data?.choices?.[0]?.message?.content || '';
    const m = raw.match(/\{[\s\S]*\}/);
    if (!m) throw new Error('Non-JSON vision reply');
    const parsed = JSON.parse(m[0]);
    usersStore.applyTaggingResults([{ ...parsed, library_id: libId, id: assetId, status: 'done' }], VISION_MODEL);
  } catch (err) {
    console.warn(`[direct-vision] failed for ${libId}/${assetId}:`, err.message);
    usersStore.applyTaggingResults([{ library_id: libId, id: assetId, status: 'failed', error: err.message }], VISION_MODEL);
  }
}

function serveMediaFile(req, res, rootDir, kind, filename) {
  if (kind !== 'thumbs' && kind !== 'previews' && kind !== 'originals') {
    return sendJson(res, 400, { error: 'Invalid media kind' });
  }
  if (!/^[0-9a-f]{16,64}\.(jpg|jpeg|png|webp|heic|heif|gif|bmp|avif|mp4|mov|mkv|webm|3gp|m4v)$/i.test(filename)) {
    return sendJson(res, 400, { error: 'Invalid asset filename' });
  }
  const full = path.join(rootDir, kind, filename);
  return serveValidatedFile(req, res, full, rootDir);
}

const LOGIN_HTML = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>取宝宝图库 · 邮箱 / 口令登录</title>
<style>
  body { margin:0; min-height:100vh; display:flex; align-items:center; justify-content:center; background:#0b0f17; color:#e6edf7; font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif; }
  .box { width:92%; max-width:380px; background:#131926; border:1px solid #263147; border-radius:14px; padding:24px; }
  h1 { margin:0 0 6px; font-size:19px; }
  p { margin:0 0 14px; font-size:13px; color:#94a3b8; }
  .tabs { display:flex; gap:8px; margin-bottom:14px; }
  .tab { flex:1; padding:8px; border-radius:8px; border:1px solid #334155; background:#0b0f17; color:#94a3b8; font-weight:600; cursor:pointer; font-size:13px; }
  .tab.active { background:#1e3a8a; border-color:#38bdf8; color:#fff; }
  input { width:100%; box-sizing:border-box; padding:11px 12px; border-radius:8px; border:1px solid #334155; background:#0b0f17; color:#fff; font-size:14px; margin-bottom:10px; }
  button.submit { width:100%; padding:11px; border:0; border-radius:8px; background:#38bdf8; color:#082f49; font-weight:700; font-size:15px; cursor:pointer; }
  .err { color:#f87171; font-size:12px; margin-top:10px; min-height:18px; }
  .hidden { display:none; }
</style>
</head>
<body>
<div class="box">
  <h1>取宝宝智能图库</h1>
  <p>支持邮箱独立账号登录，或使用内部口令进入</p>
  <div class="tabs">
    <button type="button" class="tab active" id="tEmail">邮箱登录</button>
    <button type="button" class="tab" id="tToken">口令登录</button>
  </div>
  <form id="fEmail">
    <input type="email" id="em" placeholder="输入已绑定的邮箱" autocomplete="email" required />
    <input type="password" id="pw" placeholder="输入登录密码" autocomplete="current-password" required />
    <button type="submit" class="submit">邮箱登录</button>
  </form>
  <form id="fToken" class="hidden">
    <input type="password" id="tok" placeholder="输入内部访问口令" autocomplete="current-password" required />
    <button type="submit" class="submit">口令进入</button>
  </form>
  <div class="err" id="err"></div>
</div>
<script>
const tEmail = document.getElementById('tEmail'), tToken = document.getElementById('tToken');
const fEmail = document.getElementById('fEmail'), fToken = document.getElementById('fToken');
const err = document.getElementById('err');
tEmail.onclick = () => { tEmail.classList.add('active'); tToken.classList.remove('active'); fEmail.classList.remove('hidden'); fToken.classList.add('hidden'); err.textContent=''; };
tToken.onclick = () => { tToken.classList.add('active'); tEmail.classList.remove('active'); fToken.classList.remove('hidden'); fEmail.classList.add('hidden'); err.textContent=''; };
fEmail.addEventListener('submit', async (e) => {
  e.preventDefault();
  err.textContent = '';
  const r = await fetch('/api/auth/login', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({ email: document.getElementById('em').value.trim(), password: document.getElementById('pw').value }) });
  const j = await r.json().catch(() => ({}));
  if (r.ok) location.href = '/';
  else err.textContent = j.error || '邮箱或密码不正确';
});
fToken.addEventListener('submit', async (e) => {
  e.preventDefault();
  err.textContent = '';
  const r = await fetch('/api/login', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({ token: document.getElementById('tok').value.trim() }) });
  if (r.ok) location.href = '/';
  else err.textContent = '口令不正确，请重试';
});
</script>
</body>
</html>`;

export function createAppServer() {
  return http.createServer(async (req, res) => {
    try {
      const urlObj = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
      const pathname = urlObj.pathname;

      if (pathname === '/health') {
        const legacy = getActiveLegacyCounts();
        return sendJson(res, 200, {
          status: 'ok',
          version: 'v2-stage3-tagging',
          loaded_at: state.loadedAt,
          sample_active: legacy.sample,
          private_active: legacy.private,
          max_upload_bytes: MAX_UPLOAD_BYTES,
        });
      }

      if (pathname === '/login' && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
        return res.end(LOGIN_HTML);
      }

      if (pathname === '/api/login' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req)) || '{}');
        const supplied = String(body.token || '').trim();
        let cookieVal = '';
        if (safeEq(supplied, API_TOKEN)) cookieVal = SESSION_SIG_ADMIN;
        else if (STAFF_TOKEN && safeEq(supplied, STAFF_TOKEN)) cookieVal = SESSION_SIG_STAFF;
        else return sendJson(res, 401, { ok: false, error: 'Invalid token' });

        res.writeHead(200, {
          'Content-Type': 'application/json; charset=utf-8',
          'Set-Cookie': `${SESSION_COOKIE_NAME}=${cookieVal}; Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000`,
        });
        return res.end(JSON.stringify({ ok: true }));
      }

      if (pathname === '/api/auth/register' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req)) || '{}');
        const result = usersStore.registerUser({
          email: body.email,
          password: body.password,
          inviteCode: body.invite_code,
          displayName: body.display_name,
          deviceLabel: body.device_label || 'Client',
        });
        if (!result.ok) {
          return sendJson(res, result.status, { ok: false, error: result.error });
        }
        res.writeHead(result.status, {
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
          'Set-Cookie': `${SESSION_COOKIE_NAME}=${result.token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000`,
        });
        return res.end(JSON.stringify({ ok: true, token: result.token, user: result.user }));
      }

      if (pathname === '/api/auth/login' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req)) || '{}');
        const result = usersStore.loginWithEmail({
          email: body.email,
          password: body.password,
          deviceLabel: body.device_label || 'Client',
        });
        if (!result.ok) {
          return sendJson(res, result.status, { ok: false, error: result.error });
        }
        res.writeHead(200, {
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
          'Set-Cookie': `${SESSION_COOKIE_NAME}=${result.token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000`,
        });
        return res.end(JSON.stringify({ ok: true, token: result.token, user: result.user }));
      }

      if ((pathname === '/api/logout' || pathname === '/api/auth/logout') && req.method === 'POST') {
        const auth = resolveAuth(req, urlObj);
        if (auth?.rawSessionToken) {
          usersStore.revokeSessionToken(auth.rawSessionToken);
        }
        res.writeHead(200, {
          'Content-Type': 'application/json; charset=utf-8',
          'Set-Cookie': `${SESSION_COOKIE_NAME}=; Path=/; HttpOnly; Max-Age=0`,
        });
        return res.end(JSON.stringify({ ok: true }));
      }

      // Authenticated routes
      const auth = resolveAuth(req, urlObj);
      if (!auth) {
        if (pathname === '/' || pathname === '/index.html') {
          res.writeHead(302, { Location: '/login' });
          return res.end();
        }
        return sendJson(res, 401, { error: 'Authentication required' });
      }
      const canAccessPrivate = auth.canAccessPrivate;

      if ((pathname === '/' || pathname === '/index.html') && req.method === 'GET') {
        const html = fs.readFileSync(INDEX_HTML_PATH, 'utf8');
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
        return res.end(html);
      }

      // Least-privilege lock: dedicated PM_TAGGER_TOKEN may ONLY access /api/tagging/*
      if (auth.role === 'tagger' && !pathname.startsWith('/api/tagging/')) {
        return sendJson(res, 403, { error: 'Forbidden: tagger token is restricted to /api/tagging/*' });
      }

      if (pathname === '/api/auth/me' && req.method === 'GET') {
        const legacy = getActiveLegacyCounts();
        const libs = usersStore.listAccessibleLibraries(auth, legacy);
        const enabledItems = getEnabledItemsForAuth(auth);
        const uploadTargets = libs.filter((l) => l.is_upload_target);
        const usedBytes = usersStore.getUserUsedBytes(auth.userId);
        return sendJson(res, 200, {
          user_id: auth.userId,
          email: auth.email,
          email_bound: Boolean(auth.email),
          display_name: auth.displayName,
          role: auth.role,
          is_owner: auth.isOwner,
          can_access_private: canAccessPrivate,
          auth_type: auth.authType,
          total_items: enabledItems.length,
          enabled_library_count: libs.filter((l) => l.enabled).length,
          total_library_count: libs.length,
          upload_library_count: uploadTargets.length,
          upload_library_ids: uploadTargets.map((l) => l.id),
          upload_library_names: uploadTargets.map((l) => l.name),
          upload_library_id: uploadTargets[0]?.id || '',
          upload_library_name: uploadTargets.map((l) => l.name).join('、'),
          trash_count: auth.role === 'staff' ? 0 : usersStore.getTrashCountForUser(auth),
          trash_retention_days: TRASH_RETENTION_DAYS,
          used_bytes: usedBytes,
          quota_max_bytes: auth.quotaMaxBytes,
          quota_max_items: auth.quotaMaxItems,
        });
      }

      if (pathname === '/api/auth/bind-email' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读分享口令无法绑定邮箱，请用邀请码注册独立账号' });
        }
        const body = JSON.parse((await readBody(req)) || '{}');
        const result = usersStore.bindEmailForUser(auth.userId, {
          email: body.email,
          password: body.password,
          currentPassword: body.current_password,
          displayName: body.display_name,
          bypassCurrentPwd: auth.isOwner && auth.authType === 'legacy_token',
        });
        if (!result.ok) {
          return sendJson(res, result.status, { ok: false, error: result.error });
        }
        return sendJson(res, 200, { ok: true, token: result.token, user: result.user });
      }

      if (pathname === '/api/admin/invites' && req.method === 'GET') {
        if (!auth.isOwner) return sendJson(res, 403, { error: 'Owner role required' });
        return sendJson(res, 200, usersStore.listInvites());
      }
      if (pathname === '/api/admin/invites' && req.method === 'POST') {
        if (!auth.isOwner) return sendJson(res, 403, { error: 'Owner role required' });
        const body = JSON.parse((await readBody(req)) || '{}');
        const invite = usersStore.createInvite(auth.userId, body.note || '', body.max_uses || 1);
        return sendJson(res, 201, { ok: true, invite });
      }

      if (pathname === '/api/admin/reload' && req.method === 'POST') {
        if (!auth.isOwner) return sendJson(res, 403, { error: 'Admin role required' });
        loadCatalog();
        const legacy = getActiveLegacyCounts();
        return sendJson(res, 200, { ok: true, sample_active: legacy.sample, private_active: legacy.private });
      }

      // ==================== First-Class Multi-Library Management API ====================

      if (pathname === '/api/libraries' && req.method === 'GET') {
        const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
        return sendJson(res, 200, { ok: true, libraries: libs });
      }

      if (pathname === '/api/libraries' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req)) || '{}');
        const resCreate = usersStore.createLibrary(auth, {
          name: body.name,
          enabled: body.enabled !== false,
          isUploadTarget: body.is_upload_target !== undefined ? Boolean(body.is_upload_target) : Boolean(body.set_upload_target),
          shareable: body.shareable !== false,
          aiAutoClassify: body.ai_auto_classify !== false,
        });
        if (!resCreate.ok) return sendJson(res, resCreate.status, { ok: false, error: resCreate.error });
        const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
        return sendJson(res, 201, {
          ok: true,
          library: libs.find((l) => l.id === resCreate.library.id),
          libraries: libs,
        });
      }

      // Share a library to another email account: POST /api/libraries/:libId/shares
      const mLibShares = pathname.match(/^\/api\/libraries\/(lib_[a-z0-9_]+)\/shares$/i);
      if (mLibShares && req.method === 'POST') {
        const body = JSON.parse((await readBody(req)) || '{}');
        const resShare = usersStore.shareLibrary(auth, mLibShares[1], {
          email: body.email,
          permission: body.permission || 'read',
        });
        if (!resShare.ok) return sendJson(res, resShare.status, { ok: false, error: resShare.error });
        const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
        return sendJson(res, 200, { ok: true, share: resShare.share, libraries: libs });
      }

      // Revoke share: DELETE /api/libraries/:libId/shares/:targetUid
      const mRevokeShare = pathname.match(/^\/api\/libraries\/(lib_[a-z0-9_]+)\/shares\/(owner|u_[0-9a-f]{8,16})$/i);
      if (mRevokeShare && req.method === 'DELETE') {
        const resRev = usersStore.revokeShare(auth, mRevokeShare[1], mRevokeShare[2]);
        if (!resRev.ok) return sendJson(res, resRev.status, { ok: false, error: resRev.error });
        const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
        return sendJson(res, 200, { ok: true, libraries: libs });
      }

      // Soft-delete single item (30-day Recycle Bin retention): DELETE /api/libraries/:libId/items/:itemId
      const mDelItem = pathname.match(/^\/api\/libraries\/(lib_[a-z0-9_]+)\/items\/([0-9a-f]{16,64})$/i);
      if (mDelItem && req.method === 'DELETE') {
        const legacyMeta = findLegacyItemMeta(mDelItem[1], mDelItem[2]);
        const resDel = usersStore.deleteItemFromLibrary(auth, mDelItem[1], mDelItem[2], legacyMeta);
        if (!resDel.ok) return sendJson(res, resDel.status, { ok: false, error: resDel.error });
        return sendJson(res, 200, resDel);
      }

      // Batch soft-delete items (30-day Recycle Bin retention): POST /api/items/delete
      if (pathname === '/api/items/delete' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, 128 * 1024)) || '{}');
        const list = Array.isArray(body.items) ? body.items.slice(0, 50) : [];
        let deleted = 0;
        let failed = 0;
        const errors = [];
        const trashIds = [];
        for (const entry of list) {
          const legacyMeta = findLegacyItemMeta(entry?.library_id, entry?.item_id);
          const r = usersStore.deleteItemFromLibrary(auth, entry?.library_id, entry?.item_id, legacyMeta);
          if (r.ok) {
            deleted++;
            if (r.trash_id) trashIds.push(r.trash_id);
          } else {
            failed++;
            errors.push(r.error);
          }
        }
        return sendJson(res, deleted > 0 || failed === 0 ? 200 : 403, {
          ok: deleted > 0,
          deleted,
          failed,
          mode: 'moved_to_trash',
          retention_days: TRASH_RETENTION_DAYS,
          trash_ids: trashIds,
          error: errors[0] || '',
        });
      }

      // Cross-library lossless Copy / Move: POST /api/items/transfer
      if (pathname === '/api/items/transfer' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, 256 * 1024)) || '{}');
        const targetIds = Array.isArray(body.target_library_ids)
          ? body.target_library_ids
          : body.target_library_id
            ? [body.target_library_id]
            : [];
        const resTransfer = usersStore.transferItems(auth, {
          action: body.action === 'move' ? 'move' : 'copy',
          items: Array.isArray(body.items) ? body.items : [],
          targetLibraryIds: targetIds,
          legacyLookup: findLegacyItemWithPaths,
        });
        return sendJson(res, resTransfer.status, resTransfer);
      }

      // ==================== 30-Day Recycle Bin (回收站 / 一个月滞留期限) ====================

      if (pathname === '/api/trash' && req.method === 'GET') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法访问回收站' });
        }
        const info = usersStore.listTrash(auth);
        return sendJson(res, 200, { ok: true, ...info });
      }

      if (pathname === '/api/trash/restore-batch' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法恢复回收站内容' });
        }
        const body = JSON.parse((await readBody(req, 128 * 1024)) || '{}');
        let ids = Array.isArray(body.trash_ids) ? body.trash_ids.slice(0, 100) : [];
        if (body.all === true) {
          ids = usersStore.listTrash(auth).items.map((x) => x.trash_id);
        }
        let restored = 0;
        let failed = 0;
        for (const tid of ids) {
          const r = usersStore.restoreTrashItem(auth, tid);
          if (r.ok) restored++;
          else failed++;
        }
        return sendJson(res, 200, { ok: restored > 0 || ids.length === 0, restored, failed });
      }

      if (pathname === '/api/trash/empty' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法清空回收站' });
        }
        const r = usersStore.emptyTrash(auth);
        return sendJson(res, 200, r);
      }

      const mTrashRestore = pathname.match(/^\/api\/trash\/(tr_[0-9a-f]{12,24})\/restore$/i);
      if (mTrashRestore && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法恢复回收站内容' });
        }
        const r = usersStore.restoreTrashItem(auth, mTrashRestore[1]);
        if (!r.ok) return sendJson(res, r.status, { ok: false, error: r.error });
        return sendJson(res, 200, r);
      }

      const mTrashMedia = pathname.match(/^\/api\/trash\/(tr_[0-9a-f]{12,24})\/(thumb|original)$/i);
      if (mTrashMedia && (req.method === 'GET' || req.method === 'HEAD')) {
        const entry = usersStore.getTrashEntry(mTrashMedia[1]);
        if (!entry) return sendJson(res, 404, { error: 'Trash item not found' });
        if (!usersStore.canUserAccessTrashEntry(auth, entry)) {
          return sendJson(res, 403, { error: 'Forbidden' });
        }
        const kind = mTrashMedia[2];
        if (entry.is_legacy) {
          const root = entry.legacy_scope === 'private_family' ? PRIVATE_ROOT : SAMPLES_ROOT;
          const sub = kind === 'thumb' ? 'thumbs' : 'previews';
          return serveMediaFile(req, res, root, sub, `${entry.item_id}.jpg`);
        }
        const trashDir = usersStore.getTrashItemDir(entry.trash_id);
        if (!trashDir || !fs.existsSync(trashDir)) {
          return sendJson(res, 404, { error: 'Trash file missing' });
        }
        if (kind === 'thumb') {
          if (entry.thumb_filename && fs.existsSync(path.join(trashDir, entry.thumb_filename))) {
            return serveValidatedFile(req, res, path.join(trashDir, entry.thumb_filename), trashDir, 'private, max-age=3600');
          }
          if (entry.orig_filename && entry.item?.media_kind !== 'video' && fs.existsSync(path.join(trashDir, entry.orig_filename))) {
            return serveValidatedFile(req, res, path.join(trashDir, entry.orig_filename), trashDir, 'private, max-age=3600');
          }
          return sendJson(res, 404, { error: 'No thumbnail available' });
        }
        if (entry.orig_filename && fs.existsSync(path.join(trashDir, entry.orig_filename))) {
          return serveValidatedFile(req, res, path.join(trashDir, entry.orig_filename), trashDir, 'private, max-age=3600');
        }
        return sendJson(res, 404, { error: 'Original file missing' });
      }

      const mTrashOne = pathname.match(/^\/api\/trash\/(tr_[0-9a-f]{12,24})$/i);
      if (mTrashOne && req.method === 'DELETE') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法操作回收站' });
        }
        const r = usersStore.permanentlyDeleteTrashItem(auth, mTrashOne[1]);
        if (!r.ok) return sendJson(res, r.status, { ok: false, error: r.error });
        return sendJson(res, 200, r);
      }

      // Update / Delete / Leave a library: PATCH|DELETE /api/libraries/:libId
      const mLibOne = pathname.match(/^\/api\/libraries\/(lib_[a-z0-9_]+)$/i);
      if (mLibOne && req.method === 'PATCH') {
        const body = JSON.parse((await readBody(req)) || '{}');
        const uploadFlag = body.is_upload_target !== undefined
          ? Boolean(body.is_upload_target)
          : body.set_upload_target !== undefined
            ? Boolean(body.set_upload_target)
            : undefined;
        const resUpd = usersStore.updateLibrary(auth, mLibOne[1], {
          name: body.name,
          enabled: body.enabled,
          isUploadTarget: uploadFlag,
          shareable: body.shareable,
          aiAutoClassify: body.ai_auto_classify,
        });
        if (!resUpd.ok) return sendJson(res, resUpd.status, { ok: false, error: resUpd.error });
        const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
        return sendJson(res, 200, {
          ok: true,
          library: libs.find((l) => l.id === mLibOne[1]),
          libraries: libs,
        });
      }
      if (mLibOne && req.method === 'DELETE') {
        const resDel = usersStore.deleteOrLeaveLibrary(auth, mLibOne[1]);
        if (!resDel.ok) return sendJson(res, resDel.status, { ok: false, error: resDel.error });
        const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
        return sendJson(res, 200, { ok: true, action: resDel.action, libraries: libs });
      }

      // ==================== Lossless Multi-Format Multi-Target Sync Endpoints ====================

      if (pathname === '/api/sync/check-hashes' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持上传同步' });
        }
        const body = JSON.parse((await readBody(req, 256 * 1024)) || '{}');
        const reqIds = Array.isArray(body.library_ids)
          ? body.library_ids
          : body.library_id
            ? [body.library_id]
            : [];
        const targetLibs = usersStore.resolveWritableTargetLibs(auth, reqIds);
        if (targetLibs.length === 0) {
          return sendJson(res, 400, { ok: false, error: '尚未勾选「上传仓库」，请先在图片仓库管理中勾选至少 1 个上传仓库' });
        }
        const hashes = Array.isArray(body.hashes) ? body.hashes.slice(0, 500) : [];
        const targetIds = targetLibs.map((l) => l.id);
        const existing = usersStore.checkExistingHashesAcrossLibs(targetIds, hashes);
        const ownerQuota = usersStore.getUserQuotaBytes(auth.userId);
        const ownerUsed = usersStore.getUserUsedBytes(auth.userId);
        return sendJson(res, 200, {
          ok: true,
          library_ids: targetIds,
          library_names: targetLibs.map((l) => l.name),
          library_id: targetIds[0],
          library_name: targetLibs.map((l) => l.name).join('、'),
          existing,
          used_bytes: ownerUsed,
          quota_max_bytes: ownerQuota,
          max_upload_bytes: MAX_UPLOAD_BYTES,
        });
      }

      if (pathname === '/api/sync/upload' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持上传同步' });
        }
        const rawIdsHdr = String(
          req.headers['x-library-ids'] ||
            req.headers['x-library-id'] ||
            urlObj.searchParams.get('library_ids') ||
            urlObj.searchParams.get('library_id') ||
            ''
        ).trim();
        const reqIds = rawIdsHdr ? rawIdsHdr.split(',').map((s) => s.trim()).filter(Boolean) : [];
        const targetLibs = usersStore.resolveWritableTargetLibs(auth, reqIds);
        if (targetLibs.length === 0) {
          return sendJson(res, 403, { ok: false, error: '尚未勾选可写的「上传仓库」，请先在仓库管理中勾选' });
        }

        const origName = safeDecodeHeader(req.headers['x-filename']) || 'upload.jpg';
        const folder = safeDecodeHeader(req.headers['x-folder']) || '手机相册';
        const mimeHdr = String(req.headers['x-mime-type'] || req.headers['content-type'] || '').trim();
        const expectedSha = String(req.headers['x-file-sha256'] || '').trim().toLowerCase();
        const width = Math.max(0, Number(req.headers['x-width'] || 0));
        const height = Math.max(0, Number(req.headers['x-height'] || 0));
        const durationMs = Math.max(0, Number(req.headers['x-duration-ms'] || 0));
        const takenAtMs = Number(req.headers['x-taken-at'] || 0);

        const fmt = resolveSafeMediaFormat(origName, mimeHdr);
        if (!fmt) {
          return sendJson(res, 415, { ok: false, error: `不支持的媒体格式：${origName}` });
        }

        const primaryLib = targetLibs[0];
        const ownerUsed = usersStore.getUserUsedBytes(primaryLib.owner_id);
        const ownerQuota = usersStore.getUserQuotaBytes(primaryLib.owner_id);
        const remainingQuota = ownerQuota - ownerUsed;
        if (remainingQuota <= 0) {
          return sendJson(res, 413, { ok: false, error: '仓库所属账号存储空间已满' });
        }
        const contentLen = Number(req.headers['content-length'] || 0);
        if (contentLen > MAX_UPLOAD_BYTES) {
          return sendJson(res, 413, { ok: false, error: `单个文件超过上限（最大 ${Math.round(MAX_UPLOAD_BYTES / 1024 / 1024)} MB）` });
        }
        if (contentLen > 0 && contentLen > remainingQuota) {
          return sendJson(res, 413, { ok: false, error: '剩余存储空间不足以容纳此文件' });
        }

        const primaryDir = usersStore.ensureCustomLibDirs(primaryLib.id);
        const tmpPath = path.join(primaryDir, 'originals', `.tmp_${process.pid}_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`);

        let streamed;
        try {
          streamed = await streamRequestToTempFile(req, tmpPath, Math.min(MAX_UPLOAD_BYTES, remainingQuota));
        } catch (err) {
          if (err?.code === 'LIMIT_EXCEEDED') {
            return sendJson(res, 413, { ok: false, error: '文件超出单文件限制或剩余空间' });
          }
          return sendJson(res, 400, { ok: false, error: `上传中断：${err.message}` });
        }

        if (streamed.bytes === 0) {
          try { fs.unlinkSync(tmpPath); } catch {}
          return sendJson(res, 400, { ok: false, error: '不能上传空文件' });
        }
        if (expectedSha && /^[0-9a-f]{64}$/.test(expectedSha) && expectedSha !== streamed.sha256) {
          try { fs.unlinkSync(tmpPath); } catch {}
          return sendJson(res, 400, { ok: false, error: 'SHA-256 校验不一致，请重试' });
        }

        const assetId = streamed.sha256.slice(0, 16);
        const primaryOrigPath = path.join(primaryDir, 'originals', `${assetId}.${fmt.ext}`);
        if (fs.existsSync(primaryOrigPath)) {
          try { fs.unlinkSync(tmpPath); } catch {}
        } else {
          fs.renameSync(tmpPath, primaryOrigPath);
        }

        const capDate = takenAtMs > 946684800000
          ? new Date(takenAtMs).toISOString().slice(0, 10)
          : new Date().toISOString().slice(0, 10);

        const assetPayload = {
          id: assetId,
          sha256: streamed.sha256,
          folder,
          orig_name: origName,
          ext: fmt.ext,
          mime: fmt.mime,
          media_kind: fmt.mediaKind,
          size_bytes: streamed.bytes,
          duration_ms: durationMs,
          w: width,
          h: height,
          cap: capDate,
        };

        // Fan out to ALL selected upload target libraries via zero-extra-bandwidth hardlink/copy
        let allDedup = true;
        const resultItems = [];
        for (let i = 0; i < targetLibs.length; i++) {
          const lib = targetLibs[i];
          if (i > 0) {
            const libDir = usersStore.ensureCustomLibDirs(lib.id);
            const dstOrigPath = path.join(libDir, 'originals', `${assetId}.${fmt.ext}`);
            linkOrCopyFile(primaryOrigPath, dstOrigPath);
          }
          const resUpsert = usersStore.upsertUploadedAsset(lib, auth.userId, assetPayload);
          if (!resUpsert.deduplicated) allDedup = false;
          resultItems.push(formatApiItem(auth, resUpsert.item));
        }

        const targetIds = targetLibs.map((l) => l.id);
        if (DIRECT_VISION_ENABLED && fmt.mediaKind !== 'video') {
          for (const lib of targetLibs) {
            if (lib.ai_auto_classify !== false) {
              setImmediate(() => maybeRunDirectVisionForItem(lib.id, assetId));
            }
          }
        }
        return sendJson(res, allDedup ? 200 : 201, {
          ok: true,
          deduplicated: allDedup,
          id: assetId,
          library_id: targetIds[0],
          library_ids: targetIds,
          sha256: streamed.sha256,
          thumb_upload_url: `/api/sync/thumb?id=${assetId}&library_ids=${targetIds.join(',')}`,
          item: resultItems[0],
          items: resultItems,
        });
      }

      if (pathname === '/api/sync/thumb' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持上传同步' });
        }
        const assetId = String(urlObj.searchParams.get('id') || '').trim().toLowerCase();
        if (!/^[0-9a-f]{16}$/.test(assetId)) {
          return sendJson(res, 400, { ok: false, error: 'Invalid asset id' });
        }
        const rawIds = String(
          urlObj.searchParams.get('library_ids') ||
            urlObj.searchParams.get('library_id') ||
            req.headers['x-library-ids'] ||
            req.headers['x-library-id'] ||
            ''
        ).trim();
        const reqIds = rawIds ? rawIds.split(',').map((s) => s.trim()).filter(Boolean) : [];
        const targetLibs = usersStore.resolveWritableTargetLibs(auth, reqIds);
        if (targetLibs.length === 0) {
          return sendJson(res, 403, { ok: false, error: 'Invalid or read-only target library' });
        }
        const primaryDir = usersStore.ensureCustomLibDirs(targetLibs[0].id);
        const tmpThumb = path.join(primaryDir, 'thumbs', `.tmp_${assetId}_${Date.now()}`);
        try {
          const streamed = await streamRequestToTempFile(req, tmpThumb, MAX_THUMB_BYTES);
          if (streamed.bytes < 64) {
            try { fs.unlinkSync(tmpThumb); } catch {}
            return sendJson(res, 400, { ok: false, error: 'Thumbnail too small' });
          }
          const primaryThumb = path.join(primaryDir, 'thumbs', `${assetId}.jpg`);
          fs.renameSync(tmpThumb, primaryThumb);
          usersStore.markAssetHasThumb(targetLibs[0].id, assetId);
          for (let i = 1; i < targetLibs.length; i++) {
            const libDir = usersStore.ensureCustomLibDirs(targetLibs[i].id);
            linkOrCopyFile(primaryThumb, path.join(libDir, 'thumbs', `${assetId}.jpg`));
            usersStore.markAssetHasThumb(targetLibs[i].id, assetId);
          }
          if (DIRECT_VISION_ENABLED) {
            for (const lib of targetLibs) {
              if (lib.ai_auto_classify !== false) {
                setImmediate(() => maybeRunDirectVisionForItem(lib.id, assetId));
              }
            }
          }
          return sendJson(res, 200, {
            ok: true,
            id: assetId,
            library_ids: targetLibs.map((l) => l.id),
            bytes: streamed.bytes,
          });
        } catch (err) {
          return sendJson(res, 400, { ok: false, error: `缩略图上传失败：${err.message}` });
        }
      }

        // ==================== Pluggable Async AI Tagging Worker Endpoints ====================

        if (pathname === '/api/tagging/status' && req.method === 'GET') {
          if (!auth.isOwner && !auth.isTagger) {
            return sendJson(res, 403, { error: 'Forbidden: owner or tagger token required' });
          }
          const stats = usersStore.getTaggingStats();
          return sendJson(res, 200, {
            ok: true,
            direct_api_configured: DIRECT_VISION_ENABLED,
            direct_model: DIRECT_VISION_ENABLED ? VISION_MODEL : '',
            ...stats,
          });
        }

        if (pathname === '/api/tagging/claim' && req.method === 'POST') {
          if (!auth.isOwner && !auth.isTagger) {
            return sendJson(res, 403, { error: 'Forbidden: owner or tagger token required' });
          }
          let body = {};
          try {
            const raw = await readBody(req, 16384);
            if (raw.trim()) body = JSON.parse(raw);
          } catch {
            return sendJson(res, 400, { error: 'Invalid JSON body' });
          }
          const items = usersStore.claimPendingTaggingItems(body.limit || 10, body.worker_id || 'sg-worker', {
            skipThumbGrace: Boolean(body.skip_thumb_grace),
          });
          return sendJson(res, 200, {
            ok: true,
            claimed: items.length,
            items,
          });
        }

        const mTagMedia = pathname.match(
          /^\/api\/tagging\/media\/(lib_legacy_samples|lib_legacy_private|lib_[0-9a-f]{8,16})\/([0-9a-f]{16,64})$/i
        );
        if (mTagMedia && (req.method === 'GET' || req.method === 'HEAD')) {
          if (!auth.isOwner && !auth.isTagger) {
            return sendJson(res, 403, { error: 'Forbidden: owner or tagger token required' });
          }
          const variant = (urlObj.searchParams.get('variant') || 'auto').trim().toLowerCase();
          const resolved = resolveTaggingMediaFile(mTagMedia[1], mTagMedia[2], variant);
          if (!resolved) {
            return sendJson(res, 404, { error: 'Tagging media not found' });
          }
          return serveValidatedFile(req, res, resolved.filePath, resolved.rootDir, 'private, no-store');
        }

        if (pathname === '/api/tagging/apply' && req.method === 'POST') {
          if (!auth.isOwner && !auth.isTagger) {
            return sendJson(res, 403, { error: 'Forbidden: owner or tagger token required' });
          }
          let body = {};
          try {
            const raw = await readBody(req, 1024 * 1024);
            body = JSON.parse(raw);
          } catch {
            return sendJson(res, 400, { error: 'Invalid JSON body' });
          }
          const results = Array.isArray(body.results) ? body.results : [];
          const summary = usersStore.applyTaggingResults(results, String(body.model || ''));
          return sendJson(res, 200, {
            ok: true,
            ...summary,
          });
        }

      // ==================== App Update, Stats, Folders, Search ====================

      if (pathname === '/api/app/latest' && req.method === 'GET') {
        const metaPath = path.join(APK_ROOT, 'latest.json');
        if (!fs.existsSync(metaPath)) {
          return sendJson(res, 200, { available: false, version_code: 0, version_name: '' });
        }
        const meta = JSON.parse(fs.readFileSync(metaPath, 'utf8'));
        return sendJson(res, 200, { available: true, ...meta });
      }

      if (pathname === '/api/app/download.apk' && (req.method === 'GET' || req.method === 'HEAD')) {
        const apkPath = path.join(APK_ROOT, 'latest.apk');
        if (!fs.existsSync(apkPath)) {
          return sendJson(res, 404, { error: 'APK not published on server yet' });
        }
        const stat = fs.statSync(apkPath);
        res.writeHead(200, {
          'Content-Type': 'application/vnd.android.package-archive',
          'Content-Length': stat.size,
          'Content-Disposition': 'attachment; filename="PictureManager-latest.apk"',
          'Cache-Control': 'no-store',
        });
        if (req.method === 'HEAD') return res.end();
        return fs.createReadStream(apkPath).pipe(res);
      }

      if (pathname === '/api/stats' && req.method === 'GET') {
        const legacy = getActiveLegacyCounts();
        const libs = usersStore.listAccessibleLibraries(auth, legacy);
        const enabledItems = getEnabledItemsForAuth(auth);
        const sampleActive = enabledItems.filter((i) => i.scope === 'sample').length;
        const privateActive = canAccessPrivate
          ? enabledItems.filter((i) => i.scope === 'private_family').length
          : 0;
        const folderInfo = listFoldersForItems(enabledItems, canAccessPrivate ? 'all' : 'sample');
        const uploadTargets = libs.filter((l) => l.is_upload_target);
        const usedBytes = usersStore.getUserUsedBytes(auth.userId);
        return sendJson(res, 200, {
          loaded_at: state.loadedAt,
          user_id: auth.userId,
          email: auth.email,
          email_bound: Boolean(auth.email),
          display_name: auth.displayName,
          role: auth.role,
          is_owner: auth.isOwner,
          can_access_private: canAccessPrivate && privateActive > 0,
          total_active: sampleActive + privateActive,
          sample_active: sampleActive,
          private_active: privateActive,
          folder_count: folderInfo.folders.length,
          enabled_library_count: libs.filter((l) => l.enabled).length,
          total_library_count: libs.length,
          upload_library_count: uploadTargets.length,
          upload_library_ids: uploadTargets.map((l) => l.id),
          upload_library_names: uploadTargets.map((l) => l.name),
          upload_library_id: uploadTargets[0]?.id || '',
          upload_library_name: uploadTargets.map((l) => l.name).join('、'),
          trash_count: auth.role === 'staff' ? 0 : usersStore.getTrashCountForUser(auth),
          trash_retention_days: TRASH_RETENTION_DAYS,
          used_bytes: usedBytes,
          quota_max_bytes: auth.quotaMaxBytes,
          quota_max_items: auth.quotaMaxItems,
          top_brands: computeBrandCounts(enabledItems),
        });
      }

      if (pathname === '/api/folders' && req.method === 'GET') {
        const filterLibId = (urlObj.searchParams.get('library_id') || '').trim();
        const explicitScope = (urlObj.searchParams.get('scope') || '').toLowerCase();
        const rawScope = explicitScope || (filterLibId ? 'all' : 'sample');
        const scope = !canAccessPrivate
          ? 'sample'
          : ['sample', 'private', 'all'].includes(rawScope) ? rawScope : 'sample';
        const userItems = getEnabledItemsForAuth(auth, filterLibId);
        const info = listFoldersForItems(userItems, scope);
        return sendJson(res, 200, {
          user_id: auth.userId,
          scope,
          total_items: info.total,
          folders: info.folders,
        });
      }

      if (pathname === '/api/search' && req.method === 'GET') {
        const t0 = Date.now();
        const q = (urlObj.searchParams.get('q') || '').trim();
        const mode = (urlObj.searchParams.get('mode') || 'query').toLowerCase();
        const isSentenceMode = mode === 'sentence';
        const filterLibId = (urlObj.searchParams.get('library_id') || '').trim();
        const explicitScope = (urlObj.searchParams.get('scope') || '').toLowerCase();
        const rawScope = explicitScope || (filterLibId ? 'all' : 'sample');
        const scope = (!canAccessPrivate || isSentenceMode)
          ? 'sample'
          : ['sample', 'private', 'all'].includes(rawScope) ? rawScope : 'sample';
        const standaloneOnly = urlObj.searchParams.get('standalone') === '1';
        const limit = Math.min(120, Math.max(1, Number(urlObj.searchParams.get('limit') || 60)));
        const offset = Math.max(0, Number(urlObj.searchParams.get('offset') || 0));

        const rawFolders = (urlObj.searchParams.get('folders') || '').trim();
        const activeFolders = rawFolders
          ? rawFolders.split(',').map((s) => s.trim()).filter(Boolean)
          : [];
        const folderSet = activeFolders.length > 0 ? new Set(activeFolders) : null;

        const userItems = getEnabledItemsForAuth(auth, filterLibId);
        const scopedItems = [];
        for (const item of userItems) {
          if (scope === 'sample' && item.scope !== 'sample') continue;
          if (scope === 'private' && item.scope !== 'private_family') continue;
          if (standaloneOnly && !item.standalone) continue;
          if (folderSet && !folderSet.has(normalizeFolderName(item.folder))) continue;
          scopedItems.push(item);
        }

        const rawParsed = q ? parseQuery(q) : null;
        const NON_AUTO_CONCEPTS = new Set(['screenshot', 'private_photo']);
        const parsed = isSentenceMode
          ? (rawParsed && rawParsed.concepts.some((c) => !NON_AUTO_CONCEPTS.has(c.id))
              ? {
                  concepts: rawParsed.concepts.filter((c) => !NON_AUTO_CONCEPTS.has(c.id)),
                  residuals: [],
                  notes: rawParsed.notes.filter((n) => !n.includes('截图') && !n.includes('生活照')),
                }
              : null)
          : rawParsed;

        if (isSentenceMode) {
          const isColorOnly = Boolean(
            parsed && parsed.concepts.length > 0 && parsed.concepts.every((c) => COLOR_ONLY_CONCEPTS.has(c.id))
          );
          if (!parsed || isColorOnly) {
            const dyn = matchDynamicSentenceItems(q, scopedItems);
            if (dyn.matched.length > 0) {
              const page = dyn.matched.slice(offset, offset + limit).map(({ item, score, reasons }) =>
                formatApiItem(auth, item, score, reasons)
              );
              return sendJson(res, 200, {
                q,
                mode,
                scope,
                active_folders: activeFolders,
                triggered: true,
                suggested_query: dyn.suggestedQuery,
                parsed_notes: dyn.notes,
                residuals: [],
                total: dyn.matched.length,
                offset,
                limit,
                latency_ms: Date.now() - t0,
                items: page,
              });
            }
          }
          if (!parsed) {
            return sendJson(res, 200, {
              q,
              mode,
              scope,
              active_folders: activeFolders,
              triggered: false,
              suggested_query: '',
              parsed_notes: [],
              residuals: [],
              total: 0,
              offset: 0,
              limit,
              latency_ms: Date.now() - t0,
              items: [],
            });
          }
        }

        const matched = [];

        for (const item of scopedItems) {
          if (parsed) {
            const hit = scoreItemAgainstQuery(item._idx, parsed);
            if (!hit) continue;
            matched.push({ item, score: hit.score, reasons: hit.reasons });
          } else {
            matched.push({ item, score: 0, reasons: [] });
          }
        }

        if (parsed) {
          matched.sort((a, b) => b.score - a.score || (b.item.cap || '').localeCompare(a.item.cap || ''));
        }

        const rawSuggestedTerms = parsed
          ? parsed.concepts.map((c) => c.canonical.split('/')[0])
          : [];
        const suggestedQuery = rawSuggestedTerms
          .filter((t, i) => !rawSuggestedTerms.some((other, j) => j !== i && other.length > t.length && other.includes(t)))
          .join(' ');

        const page = matched.slice(offset, offset + limit).map(({ item, score, reasons }) =>
          formatApiItem(auth, item, score, reasons)
        );

        return sendJson(res, 200, {
          q,
          mode,
          scope,
          active_folders: activeFolders,
          triggered: isSentenceMode ? matched.length > 0 : true,
          suggested_query: suggestedQuery,
          parsed_notes: parsed ? parsed.notes : [],
          residuals: parsed ? parsed.residuals : [],
          total: matched.length,
          offset,
          limit,
          latency_ms: Date.now() - t0,
          items: page,
        });
      }

      // ==================== Authenticated Media Streaming (Strict Library ACL) ====================

      const mLibMedia = pathname.match(
        /^\/media\/lib\/(lib_legacy_samples|lib_legacy_private|lib_[0-9a-f]{8,16})\/(thumbs|originals)\/([0-9a-f]{16,64}\.[a-z0-9]{2,5})$/i
      );
      if (mLibMedia && (req.method === 'GET' || req.method === 'HEAD')) {
        const libId = mLibMedia[1];
        const kind = mLibMedia[2];
        const fname = mLibMedia[3];
        if (!usersStore.canUserReadLibrary(auth, libId)) {
          return sendJson(res, 403, { error: 'Forbidden: no access to this library' });
        }
        const root = usersStore.getCustomLibMediaRoot(libId);
        if (!root) return sendJson(res, 404, { error: 'Library not found' });

        if (kind === 'thumbs' && !fs.existsSync(path.join(root, 'thumbs', fname))) {
          const aid = fname.replace(/\.jpg$/i, '');
          const origRow = usersStore.getCustomLibItems(libId).find((it) => it.id === aid);
          if (origRow && origRow.media_kind !== 'video') {
            const fallbackName = `${aid}.${origRow.ext}`;
            if (fs.existsSync(path.join(root, 'originals', fallbackName))) {
              return serveMediaFile(req, res, root, 'originals', fallbackName);
            }
          }
        }
        return serveMediaFile(req, res, root, kind, fname);
      }

      // Legacy sample media: accessible to owner, staff, OR any user explicitly shared lib_legacy_samples!
      const mSample = pathname.match(/^\/media\/samples\/(thumbs|previews)\/([0-9a-f]{16}\.jpg)$/i);
      if (mSample && (req.method === 'GET' || req.method === 'HEAD')) {
        if (!usersStore.canUserReadLibrary(auth, LIB_LEGACY_SAMPLES)) {
          return sendJson(res, 403, { error: 'Forbidden: legacy sample library not shared with this account' });
        }
        return serveMediaFile(req, res, SAMPLES_ROOT, mSample[1], mSample[2]);
      }

      // Legacy private family media: follows owner's shareable toggle & explicit shares cleanly
      const mPrivate = pathname.match(/^\/media\/private\/(thumbs|previews)\/([0-9a-f]{16}\.jpg)$/i);
      if (mPrivate && (req.method === 'GET' || req.method === 'HEAD')) {
        if (!canAccessPrivate || !usersStore.canUserReadLibrary(auth, LIB_LEGACY_PRIVATE)) {
          return sendJson(res, 403, { error: 'Private media forbidden' });
        }
        return serveMediaFile(req, res, PRIVATE_ROOT, mPrivate[1], mPrivate[2]);
      }

      return sendJson(res, 404, { error: 'Not found' });
    } catch (err) {
      console.error('Request error:', err);
      return sendJson(res, 500, { error: 'Internal server error' });
    }
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const server = createAppServer();
  server.listen(PORT, '0.0.0.0', () => {
    console.log(`[picture-api] listening on 0.0.0.0:${PORT} (users=${USERS_ROOT}, maxUpload=${Math.round(MAX_UPLOAD_BYTES / 1024 / 1024)}MB)`);
  });
}
