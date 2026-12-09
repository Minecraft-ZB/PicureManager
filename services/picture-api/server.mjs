import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';
import { runAiDeepSearch, testAiProvider } from './ai_search.mjs';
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
const { buildSuggestedQuery, normalizeText, parseQuery, scoreItemAgainstQuery, searchWithSoftFallback } = fuzzyMod;

const PORT = Number(process.env.PORT || 8088);
const API_TOKEN = (process.env.PM_API_TOKEN || '').trim();
const STAFF_TOKEN = (process.env.PM_STAFF_TOKEN || '').trim();
const TAGGER_TOKEN = (process.env.PM_TAGGER_TOKEN || '').trim();
const COLD_TOKEN = (process.env.PM_COLD_TOKEN || '').trim();
const COLD_BRIDGE_URL = (process.env.PM_COLD_BRIDGE_URL || '').trim().replace(/\/+$/, '');
const COLD_BRIDGE_TOKEN = (process.env.PM_COLD_BRIDGE_TOKEN || COLD_TOKEN || '').trim();
const PUBLIC_IMAGE_BASE_URL = (process.env.PM_PUBLIC_IMAGE_BASE_URL || '').trim().replace(/\/+$/, '');
const CN_IMAGE_BASE_URL = (process.env.PM_CN_IMAGE_BASE_URL || '').trim().replace(/\/+$/, '');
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
const IMAGEHOST_HTML_PATH = path.join(__dirname, 'public', 'imagehost.html');
const IMAGEHOST_MAX_UPLOAD_BYTES = Math.min(
  Number(process.env.PM_IMAGEHOST_MAX_BYTES || 30 * 1024 * 1024),
  Number(process.env.PM_SINGLE_UPLOAD_MAX_BYTES || 128 * 1024 * 1024)
);
const IMAGEHOST_ALLOWED_EXTS = new Set(['jpg', 'jpeg', 'png', 'webp', 'gif', 'avif', 'bmp']);
const MAX_UPLOAD_BYTES = Number(process.env.MAX_UPLOAD_BYTES || 12 * 1024 * 1024 * 1024); // 12 GiB max single video/file
const SINGLE_UPLOAD_MAX_BYTES = Number(process.env.PM_SINGLE_UPLOAD_MAX_BYTES || 128 * 1024 * 1024); // 128 MiB single-shot; larger uses chunked resumable
const MAX_THUMB_BYTES = 1024 * 1024;
const MAX_PREVIEW_BYTES = 5 * 1024 * 1024;
const HYDRATE_MAX_BYTES = Number(process.env.PM_HYDRATE_MAX_BYTES || 512 * 1024 * 1024); // <=512 MiB hydrates to SSD; >512 MiB streams directly
const DISK_RESERVE_BYTES = Number(process.env.PM_DISK_RESERVE_BYTES || 4 * 1024 * 1024 * 1024); // Keep >=4 GiB safety margin on SSD
const DEFAULT_CHUNK_SIZE = 16 * 1024 * 1024; // 16 MiB chunks for resumable uploads
const MIN_CHUNK_SIZE = 64 * 1024; // 64 KiB min (also convenient for unit tests)
const MAX_CHUNK_SIZE = 32 * 1024 * 1024; // 32 MiB max per chunk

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

function buildIndexedLegacyItem(rawRow, libId, libName, tagProfile, prefs = null) {
  const cleanExt = String(rawRow.ext || 'jpg').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'jpg';
  const cleanSha = /^[0-9a-f]{64}$/i.test(String(rawRow.sha256 || '').trim())
    ? String(rawRow.sha256).trim().toLowerCase()
    : '';
  const merged = {
    ...rawRow,
    media_origin: 'legacy',
    sha256: cleanSha,
    ext: cleanExt,
    mime: EXT_MIME_MAP[cleanExt] || 'image/jpeg',
    media_kind: cleanExt === 'gif' ? 'gif' : 'image',
    size_bytes: Number(rawRow.size_bytes || 0),
    has_preview: true,
    user_tags: prefs?.user_tags || [],
    blocked_tags: prefs?.blocked_tags || [],
    summary: prefs?.summary_override ? prefs.summary_override : (rawRow.summary || ''),
    starred: prefs ? Boolean(prefs.starred) : Boolean(rawRow.starred),
    send_count: prefs ? Number(prefs.send_count || 0) : Number(rawRow.send_count || 0),
    last_sent_at_ms: prefs ? Number(prefs.last_sent_at_ms || 0) : Number(rawRow.last_sent_at_ms || 0),
    dhash: normalizeDhash(rawRow.dhash),
  };
  const indexed = indexCatalogRow(merged, 'owner', libId, libName, tagProfile);
  indexed._rawLegacyRow = rawRow;
  return indexed;
}

// ==================== V3 Stage 3 Sorting, Decay & dHash Diversity Helpers (S1-S6) ====================

const SEND_DECAY_HALF_LIFE_MS = 30 * 24 * 60 * 60 * 1000;
const STAR_RANK_BOOST = 45;
const MAX_SEND_RANK_BOOST = 40;
const POPCNT_4 = [0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4];

function normalizeDhash(raw) {
  const s = String(raw || '').trim().toLowerCase();
  return /^[0-9a-f]{16}$/.test(s) ? s : '';
}

function getItemSortTimeMs(item) {
  const taken = Number(item?.taken_at_ms || 0);
  if (taken > 946684800000) return taken;
  const uploaded = Number(item?.uploaded_at_ms || 0);
  if (uploaded > 946684800000) return uploaded;
  if (item?.uploaded_at) {
    const p = Date.parse(item.uploaded_at);
    if (Number.isFinite(p) && p > 0) return p;
  }
  if (item?.cap) {
    const p = Date.parse(item.cap);
    if (Number.isFinite(p) && p > 0) return p;
  }
  return 0;
}

function computeDecayedSendBoost(sendCount, lastSentAtMs, nowMs = Date.now()) {
  const count = Number(sendCount || 0);
  if (count <= 0) return 0;
  const lastMs = Number(lastSentAtMs || 0);
  const ageMs = lastMs > 0 ? Math.max(0, nowMs - lastMs) : 0;
  const decay = Math.pow(0.5, ageMs / SEND_DECAY_HALF_LIFE_MS);
  const raw = count * 10 * decay;
  return Math.min(MAX_SEND_RANK_BOOST, Math.round(raw * 10) / 10);
}

function isItemUntagged(item) {
  const hasUserTags = Array.isArray(item?.user_tags) && item.user_tags.length > 0;
  if (hasUserTags) return false;
  const status = String(item?.tag_status || 'done').toLowerCase();
  const hasStructured = Boolean(
    item?.brand ||
    item?.model ||
    item?.kit ||
    (Array.isArray(item?.parts) && item.parts.length > 0)
  );
  if (status === 'pending' || status === 'manual' || status === 'disabled' || status === 'failed') {
    return !hasStructured;
  }
  return !hasStructured && !String(item?.summary || '').trim();
}

function dhashHamming(a, b) {
  const ha = normalizeDhash(a);
  const hb = normalizeDhash(b);
  if (!ha || !hb) return 64;
  let dist = 0;
  for (let i = 0; i < 16; i++) {
    const va = parseInt(ha[i], 16);
    const vb = parseInt(hb[i], 16);
    dist += POPCNT_4[(va ^ vb) & 0xf];
  }
  return dist;
}

function diversifyFirstScreen(ranked, firstScreenSize = 12, maxHamming = 6) {
  if (!Array.isArray(ranked) || ranked.length <= 2) return ranked;
  const primary = [];
  const deferred = [];
  const seenHashes = [];
  let i = 0;
  for (; i < ranked.length && primary.length < firstScreenSize; i++) {
    const entry = ranked[i];
    const h = normalizeDhash(entry?.item?.dhash);
    if (h && seenHashes.some((prev) => dhashHamming(prev, h) <= maxHamming)) {
      deferred.push(entry);
      continue;
    }
    primary.push(entry);
    if (h) seenHashes.push(h);
  }
  if (deferred.length === 0) return ranked;
  const tail = ranked.slice(i);
  return [...primary, ...deferred, ...tail];
}

function applyCompositeSearchBoost(entries, nowMs = Date.now()) {
  return entries.map((entry) => {
    const it = entry.item;
    const starBoost = it?.starred ? STAR_RANK_BOOST : 0;
    const sendBoost = computeDecayedSendBoost(it?.send_count, it?.last_sent_at_ms, nowMs);
    if (starBoost === 0 && sendBoost === 0) return entry;
    const nextReasons = Array.isArray(entry.reasons) ? [...entry.reasons] : [];
    if (starBoost > 0) nextReasons.push('⭐收藏置顶');
    if (sendBoost >= 5) nextReasons.push(`常发(${it.send_count}次)`);
    return {
      ...entry,
      score: Math.round((Number(entry.score || 0) + starBoost + sendBoost) * 10) / 10,
      reasons: nextReasons,
    };
  });
}

function sortMatchedEntries(entries, sortMode, nowMs = Date.now()) {
  const arr = [...entries];
  if (sortMode === 'latest') {
    arr.sort((a, b) =>
      getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item) ||
      Number(b.item.uploaded_at_ms || 0) - Number(a.item.uploaded_at_ms || 0) ||
      (b.item.cap || '').localeCompare(a.item.cap || '') ||
      String(b.item.id || '').localeCompare(String(a.item.id || ''))
    );
    return arr;
  }
  if (sortMode === 'oldest') {
    arr.sort((a, b) =>
      getItemSortTimeMs(a.item) - getItemSortTimeMs(b.item) ||
      Number(a.item.uploaded_at_ms || 0) - Number(b.item.uploaded_at_ms || 0) ||
      (a.item.cap || '').localeCompare(b.item.cap || '') ||
      String(a.item.id || '').localeCompare(String(b.item.id || ''))
    );
    return arr;
  }
  if (sortMode === 'uploaded') {
    arr.sort((a, b) =>
      Number(b.item.uploaded_at_ms || 0) - Number(a.item.uploaded_at_ms || 0) ||
      getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item) ||
      String(b.item.id || '').localeCompare(String(a.item.id || ''))
    );
    return arr;
  }
  if (sortMode === 'frequent') {
    arr.sort((a, b) => {
      const ba = computeDecayedSendBoost(a.item.send_count, a.item.last_sent_at_ms, nowMs);
      const bb = computeDecayedSendBoost(b.item.send_count, b.item.last_sent_at_ms, nowMs);
      return (
        bb - ba ||
        Number(b.item.send_count || 0) - Number(a.item.send_count || 0) ||
        (b.item.starred ? 1 : 0) - (a.item.starred ? 1 : 0) ||
        getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item)
      );
    });
    return arr;
  }
  if (sortMode === 'size') {
    arr.sort((a, b) =>
      Number(b.item.size_bytes || 0) - Number(a.item.size_bytes || 0) ||
      getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item)
    );
    return arr;
  }
  if (sortMode === 'size_asc') {
    arr.sort((a, b) =>
      Number(a.item.size_bytes || 0) - Number(b.item.size_bytes || 0) ||
      getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item)
    );
    return arr;
  }
  if (sortMode === 'starred') {
    arr.sort((a, b) =>
      (b.item.starred ? 1 : 0) - (a.item.starred ? 1 : 0) ||
      computeDecayedSendBoost(b.item.send_count, b.item.last_sent_at_ms, nowMs) -
        computeDecayedSendBoost(a.item.send_count, a.item.last_sent_at_ms, nowMs) ||
      getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item)
    );
    return arr;
  }
  // 'relevance'
  arr.sort((a, b) =>
    Number(b.score || 0) - Number(a.score || 0) ||
    getItemSortTimeMs(b.item) - getItemSortTimeMs(a.item) ||
    (b.item.cap || '').localeCompare(a.item.cap || '')
  );
  return arr;
}

function refreshLegacyItemInMemory(libId, itemId) {
  const cleanId = String(itemId || '').trim().toLowerCase();
  const isPriv = libId === LIB_LEGACY_PRIVATE;
  const pool = isPriv ? state.privateItems : libId === LIB_LEGACY_SAMPLES ? state.sampleItems : null;
  if (!pool) return null;
  const idx = pool.findIndex((it) => String(it.id).toLowerCase() === cleanId);
  if (idx < 0) return null;
  const rawRow = pool[idx]._rawLegacyRow || pool[idx];
  const libObj = usersStore.getLibrary(libId);
  const libName = libObj?.name || (isPriv ? '历史私密家庭库' : '历史改装样品库');
  const tagProfile = libObj?.tag_profile || (isPriv ? 'universal' : 'car_mod');
  const prefs = usersStore.db.getLegacyItemPrefs(libId, cleanId);
  const nextItem = buildIndexedLegacyItem(rawRow, libId, libName, tagProfile, prefs);
  pool[idx] = nextItem;
  return nextItem;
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
  const prefsMap = usersStore.db.getAllLegacyItemPrefsMap();
  const sampleLib = usersStore.getLibrary(LIB_LEGACY_SAMPLES);
  const privateLib = usersStore.getLibrary(LIB_LEGACY_PRIVATE);

  for (const row of raw.items || []) {
    const isPriv = row.scope === 'private_family';
    const libId = isPriv ? LIB_LEGACY_PRIVATE : LIB_LEGACY_SAMPLES;
    const libObj = isPriv ? privateLib : sampleLib;
    const libName = libObj?.name || (isPriv ? '历史私密家庭库' : '历史改装样品库');
    const tagProfile = libObj?.tag_profile || (isPriv ? 'universal' : 'car_mod');
    const prefs = prefsMap.get(`${libId}|${String(row.id || '').toLowerCase()}`) || null;
    const indexed = buildIndexedLegacyItem(row, libId, libName, tagProfile, prefs);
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
    if (COLD_TOKEN && safeEq(tok, COLD_TOKEN)) {
      return {
        userId: 'cold_bridge',
        role: 'cold',
        isOwner: false,
        isCold: true,
        canAccessPrivate: false,
        email: '',
        displayName: 'Google云盘冷存桥',
        quotaMaxItems: 0,
        quotaMaxBytes: 0,
        authType: 'cold_token',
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

function getEnabledItemsForAuth(auth, filterLibId = '', opts = {}) {
  const autoSuggestOnly = Boolean(opts && opts.autoSuggestOnly);
  const libs = usersStore.listAccessibleLibraries(auth, getActiveLegacyCounts());
  const out = [];

  for (const lib of libs) {
    if (filterLibId && lib.id !== filterLibId) continue;
    if (!filterLibId && !lib.enabled) continue;
    if (autoSuggestOnly && lib.auto_suggest_enabled === false) continue;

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
  let legacyOrigHot = true;
  if (item.media_origin === 'lib') {
    thumbUrl = `/media/lib/${libId}/thumbs/${item.id}.jpg`;
    originalUrl = `/media/lib/${libId}/originals/${item.id}.${ext}`;
    previewUrl = mediaKind === 'image' && item.has_preview
      ? `/media/lib/${libId}/previews/${item.id}.jpg`
      : originalUrl;
  } else {
    const mediaPrefix = isPriv ? '/media/private' : '/media/samples';
    thumbUrl = `${mediaPrefix}/thumbs/${item.id}.jpg`;
    previewUrl = `${mediaPrefix}/previews/${item.id}.jpg`;
    if (item.sha256 && COLD_BRIDGE_URL) {
      const bucket = isPriv ? 'private' : 'samples';
      originalUrl = `${mediaPrefix}/originals/${item.id}.${ext}`;
      const cachedPath = getLegacyOrigCachePath(item.sha256, ext, bucket);
      legacyOrigHot = Boolean(cachedPath && fs.existsSync(cachedPath));
    } else {
      originalUrl = previewUrl;
    }
  }

  const blockedTags = Array.isArray(item.blocked_tags) ? item.blocked_tags : [];
  const blockedNormSet = new Set(
    blockedTags.map((t) => normalizeText(t).replace(/\s+/g, '')).filter(Boolean)
  );
  const keepNotBlocked = (arr) =>
    (Array.isArray(arr) ? arr : []).filter((v) => {
      const n = normalizeText(v).replace(/\s+/g, '');
      return !n || !blockedNormSet.has(n);
    });

  return {
    id: item.id,
    library_id: libId,
    library_name: libName,
    tag_profile: libObj?.tag_profile || item.tag_profile || (libObj?.kind === 'legacy_sample' ? 'car_mod' : 'universal'),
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
    parts: keepNotBlocked(item.parts),
    color: item.color || '',
    standalone: Boolean(item.standalone),
    summary: item.summary || '',
    ocr_text: item.ocr_text || '',
    aliases: keepNotBlocked(item.aliases),
    user_tags: Array.isArray(item.user_tags) ? item.user_tags : [],
    blocked_tags: blockedTags,
    starred: Boolean(item.starred),
    send_count: Number(item.send_count || 0),
    last_sent_at_ms: Number(item.last_sent_at_ms || 0),
    taken_at_ms: Number(item.taken_at_ms || 0),
    uploaded_at_ms: Number(item.uploaded_at_ms || 0),
    dhash: normalizeDhash(item.dhash),
    has_preview: Boolean(item.has_preview),
    hot_present: item.media_origin === 'lib' ? item.hot_present !== false : legacyOrigHot,
    cold_status: item.media_origin === 'lib' ? (item.cold_status || 'hot_only') : (legacyOrigHot ? 'hot_only' : 'archived'),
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

function serveValidatedFile(
  req,
  res,
  full,
  allowedRootDir,
  cacheControl = 'private, max-age=2592000, immutable',
  extraHeaders = null
) {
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
  const extra = extraHeaders && typeof extraHeaders === 'object' ? extraHeaders : {};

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
      res.writeHead(416, { 'Content-Range': `bytes */${totalSize}`, ...extra });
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
      ...extra,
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
    ...extra,
  });
  if (req.method === 'HEAD') return res.end();
  fs.createReadStream(resolvedFull).pipe(res);
}

function getAvailableDiskBytes(targetDir = USERS_ROOT) {
  try {
    if (typeof fs.statfsSync === 'function') {
      const st = fs.statfsSync(targetDir);
      return Number(st.bavail || 0) * Number(st.bsize || 0);
    }
  } catch {}
  return Number.MAX_SAFE_INTEGER;
}

function ensureDiskHeadroomForUpload(incomingBytes) {
  const avail = getAvailableDiskBytes(USERS_ROOT);
  const neededFree = Number(incomingBytes || 0) + DISK_RESERVE_BYTES;
  if (avail >= neededFree) return { ok: true, available_bytes: avail, pruned: 0 };
  const deficit = neededFree - avail;
  const pr = usersStore.pruneHotCache({ freeBytesNeeded: deficit, emergency: true });
  const afterAvail = getAvailableDiskBytes(USERS_ROOT);
  return { ok: afterAvail >= Number(incomingBytes || 0) + 512 * 1024 * 1024, available_bytes: afterAvail, pruned: pr.evicted };
}

function streamChunkToFileOffset(req, filePath, offset, maxBytes) {
  return new Promise((resolve, reject) => {
    const out = fs.createWriteStream(filePath, { flags: 'r+', start: offset });
    const hash = crypto.createHash('sha256');
    let bytes = 0;
    let settled = false;

    function fail(err) {
      if (settled) return;
      settled = true;
      try { out.destroy(); } catch {}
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

function hashFileAsync(filePath) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash('sha256');
    const stream = fs.createReadStream(filePath, { highWaterMark: 256 * 1024 });
    let bytes = 0;
    stream.on('data', (chunk) => {
      bytes += chunk.length;
      hash.update(chunk);
    });
    stream.on('error', reject);
    stream.on('end', () => resolve({ bytes, sha256: hash.digest('hex') }));
  });
}

// Single-flight cold-hydration lock so parallel requests for the same evicted blob share one pull!
const inflightHydrations = new Map();
const LEGACY_ORIG_CACHE_DIR = path.join(USERS_ROOT, 'legacy_orig_cache');
const PRIVATE_ORIG_CACHE_DIR = path.join(USERS_ROOT, 'private_orig_cache');
const LEGACY_ORIG_CACHE_MAX_BYTES = Math.max(
  128 * 1024 * 1024,
  Number(process.env.PM_LEGACY_ORIG_CACHE_MAX_BYTES || 2 * 1024 * 1024 * 1024)
);

function getLegacyCacheRoot(bucket = 'samples') {
  return bucket === 'private' ? PRIVATE_ORIG_CACHE_DIR : LEGACY_ORIG_CACHE_DIR;
}

function getLegacyOrigCachePath(sha256, ext = 'jpg', bucket = 'samples') {
  const cleanSha = String(sha256 || '').trim().toLowerCase();
  const cleanExt = String(ext || 'jpg').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'jpg';
  if (!/^[0-9a-f]{64}$/.test(cleanSha)) return null;
  return path.join(getLegacyCacheRoot(bucket), cleanSha.slice(0, 2), `${cleanSha}.${cleanExt}`);
}

function pruneLegacyOrigCache(cacheRoot = LEGACY_ORIG_CACHE_DIR, maxBytes = LEGACY_ORIG_CACHE_MAX_BYTES) {
  if (!fs.existsSync(cacheRoot)) return 0;
  const files = [];
  let total = 0;
  try {
    for (const sub of fs.readdirSync(cacheRoot)) {
      const subDir = path.join(cacheRoot, sub);
      let stDir;
      try { stDir = fs.statSync(subDir); } catch { continue; }
      if (!stDir.isDirectory()) continue;
      for (const name of fs.readdirSync(subDir)) {
        if (name.endsWith('.tmp')) continue;
        const fp = path.join(subDir, name);
        try {
          const st = fs.statSync(fp);
          if (st.isFile()) {
            total += st.size;
            files.push({ fp, size: st.size, mtimeMs: st.mtimeMs });
          }
        } catch {}
      }
    }
  } catch {
    return 0;
  }
  if (total <= maxBytes) return 0;
  files.sort((a, b) => a.mtimeMs - b.mtimeMs);
  const target = Math.floor(maxBytes * 0.8);
  let removed = 0;
  for (const f of files) {
    if (total <= target) break;
    try {
      fs.unlinkSync(f.fp);
      total -= f.size;
      removed++;
    } catch {}
  }
  return removed;
}

async function hydrateLegacyOriginal(item, bucket = 'samples') {
  const safeBucket = bucket === 'private' ? 'private' : 'samples';
  const sha = String(item?.sha256 || '').trim().toLowerCase();
  const ext = String(item?.ext || 'jpg').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'jpg';
  if (!/^[0-9a-f]{64}$/.test(sha) || !COLD_BRIDGE_URL) return null;
  const cacheRoot = getLegacyCacheRoot(safeBucket);
  const dstPath = getLegacyOrigCachePath(sha, ext, safeBucket);
  if (!dstPath) return null;
  if (fs.existsSync(dstPath)) {
    try {
      const now = new Date();
      fs.utimesSync(dstPath, now, now);
    } catch {}
    return dstPath;
  }
  const lockKey = `legacy:${safeBucket}:${sha}`;
  if (inflightHydrations.has(lockKey)) {
    return inflightHydrations.get(lockKey);
  }
  const promise = (async () => {
    const key = `${sha.slice(0, 2)}/${sha}.${ext}`;
    const headers = {};
    if (COLD_BRIDGE_TOKEN) headers['X-API-Token'] = COLD_BRIDGE_TOKEN;
    let resp;
    try {
      resp = await fetch(`${COLD_BRIDGE_URL}/blob/${sha}?key=${encodeURIComponent(key)}&bucket=${safeBucket}`, {
        headers,
        signal: AbortSignal.timeout(30000),
      });
    } catch {
      return null;
    }
    if (!resp.ok || !resp.body) return null;
    fs.mkdirSync(cacheRoot, { recursive: true, mode: safeBucket === 'private' ? 0o700 : 0o750 });
    fs.mkdirSync(path.dirname(dstPath), { recursive: true, mode: safeBucket === 'private' ? 0o700 : 0o750 });
    const tmpPath = `${dstPath}.hydrate_${process.pid}_${Date.now()}.tmp`;
    const out = fs.createWriteStream(tmpPath, { mode: safeBucket === 'private' ? 0o600 : 0o640 });
    const hash = crypto.createHash('sha256');
    try {
      for await (const chunk of resp.body) {
        const buf = Buffer.from(chunk);
        hash.update(buf);
        if (!out.write(buf)) {
          await new Promise((r) => out.once('drain', r));
        }
      }
      await new Promise((resolve, reject) => out.end((err) => (err ? reject(err) : resolve())));
      const gotSha = hash.digest('hex');
      if (gotSha !== sha) {
        try { fs.unlinkSync(tmpPath); } catch {}
        return null;
      }
      fs.renameSync(tmpPath, dstPath);
      setImmediate(() => {
        try { pruneLegacyOrigCache(cacheRoot); } catch {}
      });
      return dstPath;
    } catch {
      try { out.destroy(); } catch {}
      try { if (fs.existsSync(tmpPath)) fs.unlinkSync(tmpPath); } catch {}
      return null;
    }
  })();

  inflightHydrations.set(lockKey, promise);
  try {
    return await promise;
  } finally {
    inflightHydrations.delete(lockKey);
  }
}

function makeUstarHeader(relName, size) {
  const hdr = Buffer.alloc(512, 0);
  const nameBuf = Buffer.from(String(relName), 'utf8');
  if (nameBuf.length > 100) throw new Error(`Tar name too long: ${relName}`);
  nameBuf.copy(hdr, 0);
  hdr.write('0000600\0', 100, 'ascii');
  hdr.write('0000000\0', 108, 'ascii');
  hdr.write('0000000\0', 116, 'ascii');
  hdr.write(size.toString(8).padStart(11, '0') + '\0', 124, 'ascii');
  hdr.write(Math.floor(Date.now() / 1000).toString(8).padStart(11, '0') + '\0', 136, 'ascii');
  hdr.fill(0x20, 148, 156);
  hdr.write('0', 156, 'ascii');
  hdr.write('ustar\0', 257, 'ascii');
  hdr.write('00', 263, 'ascii');
  let sum = 0;
  for (let i = 0; i < 512; i++) sum += hdr[i];
  hdr.write(sum.toString(8).padStart(6, '0') + '\0 ', 148, 'ascii');
  return hdr;
}

function buildUsersBackupTarGz() {
  const tmpSnap = path.join(USERS_ROOT, `.backup_snap_${process.pid}_${Date.now()}.sqlite`);
  try {
    usersStore.db.createOnlineSnapshot(tmpSnap);
    const parts = [];
    const manifest = {
      created_at: new Date().toISOString(),
      schema_version: 3,
      files: [],
    };
    const addBuffer = (relName, buf) => {
      parts.push(makeUstarHeader(relName, buf.length));
      parts.push(buf);
      const rem = buf.length % 512;
      if (rem !== 0) parts.push(Buffer.alloc(512 - rem, 0));
      manifest.files.push({
        name: relName,
        size: buf.length,
        sha256: crypto.createHash('sha256').update(buf).digest('hex'),
      });
    };

    addBuffer('metadata.sqlite', fs.readFileSync(tmpSnap));
    for (const jsonName of ['users.json', 'libraries.json', 'invites.json', 'trash.json']) {
      const fp = path.join(USERS_ROOT, jsonName);
      if (fs.existsSync(fp)) {
        addBuffer(jsonName, fs.readFileSync(fp));
      }
    }
    addBuffer('backup_meta.json', Buffer.from(JSON.stringify(manifest, null, 2), 'utf8'));
    parts.push(Buffer.alloc(1024, 0));
    const gz = zlib.gzipSync(Buffer.concat(parts), { level: 6 });
    const sha256 = crypto.createHash('sha256').update(gz).digest('hex');
    return { buffer: gz, sha256, manifest };
  } finally {
    try { if (fs.existsSync(tmpSnap)) fs.unlinkSync(tmpSnap); } catch {}
  }
}

async function hydrateColdBlob(blob) {
  if (!COLD_BRIDGE_URL) {
    const err = new Error('冷存回源桥未配置（PM_COLD_BRIDGE_URL）');
    err.statusCode = 503;
    throw err;
  }
  const sha = blob.sha256;
  if (inflightHydrations.has(sha)) {
    return inflightHydrations.get(sha);
  }
  const promise = (async () => {
    const dstPath = usersStore.db.getBlobFilePath(sha, blob.ext);
    fs.mkdirSync(path.dirname(dstPath), { recursive: true });
    const tmpPath = `${dstPath}.hydrate_${process.pid}_${Date.now()}.tmp`;
    ensureDiskHeadroomForUpload(Number(blob.size_bytes || 0));

    const headers = {};
    if (COLD_BRIDGE_TOKEN) headers['X-API-Token'] = COLD_BRIDGE_TOKEN;
    const resp = await fetch(`${COLD_BRIDGE_URL}/blob/${sha}?key=${encodeURIComponent(blob.cold_key || '')}`, {
      headers,
    });
    if (!resp.ok || !resp.body) {
      const err = new Error(`冷存回源失败（HTTP ${resp.status}）`);
      err.statusCode = 502;
      throw err;
    }

    const out = fs.createWriteStream(tmpPath, { mode: 0o640 });
    const hash = crypto.createHash('sha256');
    try {
      for await (const chunk of resp.body) {
        const buf = Buffer.from(chunk);
        hash.update(buf);
        if (!out.write(buf)) {
          await new Promise((r) => out.once('drain', r));
        }
      }
      await new Promise((resolve, reject) => {
        out.end((err) => (err ? reject(err) : resolve()));
      });
      const gotSha = hash.digest('hex');
      if (gotSha !== sha) {
        try { fs.unlinkSync(tmpPath); } catch {}
        const err = new Error('冷存回源 SHA-256 校验失败');
        err.statusCode = 502;
        throw err;
      }
      fs.renameSync(tmpPath, dstPath);
      usersStore.db.markBlobHotState(sha, true, dstPath, Date.now());
      setImmediate(() => {
        try { usersStore.pruneHotCache(); } catch {}
      });
      return dstPath;
    } catch (err) {
      try { out.destroy(); } catch {}
      try { if (fs.existsSync(tmpPath)) fs.unlinkSync(tmpPath); } catch {}
      throw err;
    }
  })();

  inflightHydrations.set(sha, promise);
  try {
    return await promise;
  } finally {
    inflightHydrations.delete(sha);
  }
}

async function proxyColdBlobStream(req, res, blob, extraHeaders = null, cacheControl = 'private, max-age=86400') {
  if (!COLD_BRIDGE_URL) {
    return sendJson(res, 503, { error: '超大冷视频回源桥未配置（PM_COLD_BRIDGE_URL）' });
  }
  const headers = {};
  if (COLD_BRIDGE_TOKEN) headers['X-API-Token'] = COLD_BRIDGE_TOKEN;
  if (req.headers.range) headers.Range = req.headers.range;
  const upstream = await fetch(`${COLD_BRIDGE_URL}/blob/${blob.sha256}?key=${encodeURIComponent(blob.cold_key || '')}`, {
    method: req.method === 'HEAD' ? 'HEAD' : 'GET',
    headers,
  });
  if (!upstream.ok && upstream.status !== 206) {
    return sendJson(res, 502, { error: `冷存流式代理失败（HTTP ${upstream.status}）` });
  }
  const respHeaders = {
    'Content-Type': blob.mime || EXT_MIME_MAP[blob.ext] || 'application/octet-stream',
    'Accept-Ranges': 'bytes',
    'X-Content-Type-Options': 'nosniff',
    'X-Storage-Tier': 'cold-stream',
    'Cache-Control': cacheControl,
    ...(extraHeaders && typeof extraHeaders === 'object' ? extraHeaders : {}),
  };
  for (const h of ['content-length', 'content-range']) {
    const v = upstream.headers.get(h);
    if (v) respHeaders[h] = v;
  }
  res.writeHead(upstream.status, respHeaders);
  if (req.method === 'HEAD' || !upstream.body) {
    return res.end();
  }
  try {
    for await (const chunk of upstream.body) {
      if (res.destroyed) break;
      if (!res.write(Buffer.from(chunk))) {
        await new Promise((r) => res.once('drain', r));
      }
    }
  } finally {
    if (!res.writableEnded) res.end();
  }
}

// ==================== Public Image Host (图床外链) Helpers ====================

const PUBLIC_IMAGE_CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
  'Cross-Origin-Resource-Policy': 'cross-origin',
  'Content-Disposition': 'inline',
};

function buildSessionCookieHeader(req, tokenValue, maxAgeSec = 2592000) {
  const isHttps = String(req.headers['x-forwarded-proto'] || '').toLowerCase().includes('https');
  const secureFlag = isHttps ? '; Secure' : '';
  return `${SESSION_COOKIE_NAME}=${tokenValue}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${maxAgeSec}${secureFlag}`;
}

function resolveImageHostEmailAuth(req, urlObj) {
  const auth = resolveAuth(req, urlObj);
  if (!auth) {
    return { ok: false, status: 401, error: '请先登录已注册的图库邮箱账号' };
  }
  if (auth.role === 'staff' || auth.role === 'tagger' || auth.role === 'cold') {
    return { ok: false, status: 403, error: '当前口令无权使用独立图床上传入口' };
  }
  if (auth.authType !== 'session' || !auth.email) {
    return { ok: false, status: 403, error: '独立图床入口仅支持已注册图库邮箱账号登录' };
  }
  return { ok: true, auth };
}

function buildImageHostUserPayload(auth, req) {
  const user = usersStore.getUser(auth.userId);
  const usedBytes = usersStore.getUserUsedBytes(auth.userId);
  const quotaMaxBytes = usersStore.getUserQuotaBytes(auth.userId);
  const lib = usersStore.findUserImageHostLibrary(auth.userId);
  const libItemCount = lib ? usersStore.getCustomLibItems(lib.id).length : 0;
  const reqOrigin = resolveRequestOrigin(req);
  return {
    user: {
      id: auth.userId,
      email: auth.email || user?.email || '',
      display_name: auth.displayName || user?.display_name || auth.email || '用户',
      used_bytes: usedBytes,
      quota_max_bytes: quotaMaxBytes,
    },
    library: {
      id: lib?.id || '',
      name: lib?.name || '🌐 公共图床',
      item_count: libItemCount,
      auto_suggest_enabled: false,
      ai_auto_classify: false,
    },
    public_base_url: PUBLIC_IMAGE_BASE_URL || reqOrigin,
    cn_base_url: CN_IMAGE_BASE_URL || reqOrigin,
    global_cdn_configured: Boolean(PUBLIC_IMAGE_BASE_URL),
    max_file_bytes: IMAGEHOST_MAX_UPLOAD_BYTES,
  };
}

function resolveRequestOrigin(req) {
  const proto = String(req.headers['x-forwarded-proto'] || 'http').split(',')[0].trim() || 'http';
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || `127.0.0.1:${PORT}`).split(',')[0].trim();
  return `${proto}://${host}`;
}

function resolveShareTargetItem(libId, itemId) {
  const cleanLib = String(libId || '').trim();
  const cleanId = String(itemId || '').trim().toLowerCase();
  if (!cleanLib || !cleanId) return null;

  const dbRow = usersStore.db.getLibraryItem(cleanLib, cleanId);
  if (dbRow) {
    const libObj = usersStore.getLibrary(cleanLib);
    const isPriv = dbRow.scope === 'private_family' || cleanLib === LIB_LEGACY_PRIVATE || libObj?.kind === 'legacy_private';
    return {
      origin: 'lib',
      library_id: cleanLib,
      item_id: cleanId,
      row: dbRow,
      is_private: isPriv,
      media_kind: dbRow.media_kind || 'image',
      ext: String(dbRow.ext || 'jpg').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'jpg',
      mime: dbRow.mime || EXT_MIME_MAP[dbRow.ext || 'jpg'] || 'image/jpeg',
      title: String(dbRow.summary || dbRow.orig_name || dbRow.folder || cleanId).trim().slice(0, 80),
      thumb_url: `/media/lib/${cleanLib}/thumbs/${cleanId}.jpg`,
    };
  }

  if (cleanLib === LIB_LEGACY_SAMPLES || cleanLib === LIB_LEGACY_PRIVATE) {
    if (usersStore.isLegacyItemDeleted(cleanId)) return null;
    const legacyMeta = findLegacyItemMeta(cleanLib, cleanId);
    if (!legacyMeta) return null;
    const isPriv = cleanLib === LIB_LEGACY_PRIVATE;
    const mediaPrefix = isPriv ? '/media/private' : '/media/samples';
    const ext = String(legacyMeta.ext || 'jpg').replace(/[^a-z0-9]/gi, '').toLowerCase() || 'jpg';
    return {
      origin: 'legacy',
      library_id: cleanLib,
      item_id: cleanId,
      row: legacyMeta,
      is_private: isPriv,
      media_kind: legacyMeta.media_kind || 'image',
      ext,
      mime: legacyMeta.mime || EXT_MIME_MAP[ext] || 'image/jpeg',
      title: String(legacyMeta.summary || legacyMeta.orig_name || legacyMeta.folder || cleanId).trim().slice(0, 80),
      thumb_url: `${mediaPrefix}/thumbs/${cleanId}.jpg`,
    };
  }

  return null;
}

function resolveShareDeliveryFormat(target, variant) {
  const cleanVariant = variant === 'original' ? 'original' : 'preview';
  if (cleanVariant === 'preview' && target.media_kind === 'image') {
    if (target.origin === 'legacy') {
      return { variant: 'preview', ext: 'jpg', mime: 'image/jpeg' };
    }
    const pv = usersStore.resolvePreviewFile(target.library_id, target.item_id);
    if (pv) {
      return { variant: 'preview', ext: 'jpg', mime: 'image/jpeg' };
    }
  }
  return {
    variant: cleanVariant,
    ext: target.ext || 'jpg',
    mime: target.mime || EXT_MIME_MAP[target.ext || 'jpg'] || 'image/jpeg',
  };
}

function sanitizeAltText(raw) {
  return String(raw || 'image')
    .replace(/[\r\n\[\]()<>"'`]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 60) || 'image';
}

function formatPublicSharePayload(share, req, target = null) {
  const reqOrigin = resolveRequestOrigin(req);
  const publicBase = PUBLIC_IMAGE_BASE_URL || reqOrigin;
  const cnBase = CN_IMAGE_BASE_URL || reqOrigin;
  const ext = share.ext || 'jpg';
  const relPath = `/i/${share.code}.${ext}`;
  const url = `${publicBase}${relPath}`;
  const cnUrl = `${cnBase}${relPath}`;
  const alt = sanitizeAltText(share.title || target?.title || share.item_id);
  const resolvedTarget = target || resolveShareTargetItem(share.library_id, share.item_id);
  const thumbUrl = resolvedTarget?.thumb_url || (
    share.library_id === LIB_LEGACY_PRIVATE
      ? `/media/private/thumbs/${share.item_id}.jpg`
      : share.library_id === LIB_LEGACY_SAMPLES
        ? `/media/samples/thumbs/${share.item_id}.jpg`
        : `/media/lib/${share.library_id}/thumbs/${share.item_id}.jpg`
  );
  return {
    code: share.code,
    library_id: share.library_id,
    item_id: share.item_id,
    variant: share.variant,
    ext,
    mime: share.mime,
    is_private: Boolean(share.is_private_item),
    title: share.title || resolvedTarget?.title || share.item_id,
    expires_at: Number(share.expires_at || 0),
    hit_count: Number(share.hit_count || 0),
    last_hit_at: Number(share.last_hit_at || 0),
    created_at: Number(share.created_at || 0),
    path: relPath,
    url,
    cn_url: cnUrl,
    markdown: `![${alt}](${url})`,
    html: `<img src="${url}" alt="${alt}" />`,
    bbcode: `[img]${url}[/img]`,
    cn_markdown: `![${alt}](${cnUrl})`,
    thumb_url: thumbUrl,
    exists: Boolean(resolvedTarget),
  };
}

async function servePublicShareMedia(req, res, share) {
  const target = resolveShareTargetItem(share.library_id, share.item_id);
  if (!target) {
    return sendJson(res, 404, { error: 'Shared media no longer exists' });
  }

  let cacheControl = 'public, max-age=31536000, immutable';
  if (share.expires_at > 0) {
    const remainSec = Math.floor((share.expires_at - Date.now()) / 1000);
    if (remainSec <= 0) {
      return sendJson(res, 404, { error: 'Shared link expired' });
    }
    const edgeTtl = Math.max(60, Math.min(3600, remainSec));
    cacheControl = `public, max-age=${edgeTtl}, s-maxage=${edgeTtl}`;
  }

  if (req.method === 'GET') {
    try {
      usersStore.db.recordPublicShareHit(share.code);
    } catch {}
  }

  if (target.origin === 'legacy') {
    const isPriv = target.library_id === LIB_LEGACY_PRIVATE;
    const root = isPriv ? PRIVATE_ROOT : SAMPLES_ROOT;
    const bucket = isPriv ? 'private' : 'samples';
    if (share.variant === 'original' && target.row?.sha256 && COLD_BRIDGE_URL) {
      const hydrated = await hydrateLegacyOriginal(target.row, bucket);
      if (hydrated) {
        return serveValidatedFile(req, res, hydrated, getLegacyCacheRoot(bucket), cacheControl, PUBLIC_IMAGE_CORS_HEADERS);
      }
    }
    const prevPath = path.join(root, 'previews', `${target.item_id}.jpg`);
    return serveValidatedFile(req, res, prevPath, root, cacheControl, PUBLIC_IMAGE_CORS_HEADERS);
  }

  // Custom / DB-backed library item
  if (share.variant === 'preview' && target.media_kind === 'image') {
    const pv = usersStore.resolvePreviewFile(target.library_id, target.item_id);
    if (pv) {
      return serveValidatedFile(req, res, pv.filePath, pv.rootDir, cacheControl, PUBLIC_IMAGE_CORS_HEADERS);
    }
  }

  const origRes = usersStore.resolveOriginalAsset(target.library_id, target.item_id);
  if (origRes.status === 'hot' && origRes.filePath) {
    return serveValidatedFile(req, res, origRes.filePath, origRes.rootDir, cacheControl, PUBLIC_IMAGE_CORS_HEADERS);
  }
  if (origRes.status === 'cold' && origRes.blob) {
    if (!COLD_BRIDGE_URL) {
      return sendJson(res, 503, { error: 'Original file is in cold storage and bridge is offline' });
    }
    try {
      if (Number(origRes.blob.size_bytes || 0) > HYDRATE_MAX_BYTES) {
        return await proxyColdBlobStream(req, res, origRes.blob, PUBLIC_IMAGE_CORS_HEADERS, cacheControl);
      }
      const hydratedPath = await hydrateColdBlob(origRes.blob);
      return serveValidatedFile(req, res, hydratedPath, usersStore.db.blobsDir, cacheControl, PUBLIC_IMAGE_CORS_HEADERS);
    } catch (err) {
      return sendJson(res, err?.statusCode || 502, { error: err?.message || 'Failed to hydrate cold original' });
    }
  }

  const libRoot = usersStore.getCustomLibMediaRoot(target.library_id);
  if (libRoot) {
    const directOrig = path.join(libRoot, 'originals', `${target.item_id}.${target.ext}`);
    if (fs.existsSync(directOrig)) {
      return serveValidatedFile(req, res, directOrig, libRoot, cacheControl, PUBLIC_IMAGE_CORS_HEADERS);
    }
  }
  return sendJson(res, 404, { error: 'Shared media file not found' });
}

function resolveTaggingMediaFile(libId, assetId, variant = 'auto') {
  const row = usersStore.db.getLibraryItem(libId, assetId);
  if (!row) return null;

  const thRes = usersStore.resolveThumbFile(libId, assetId);
  const pvRes = usersStore.resolvePreviewFile(libId, assetId);
  const origRes = usersStore.resolveOriginalAsset(libId, assetId);
  const hasThumb = Boolean(thRes?.filePath);
  const hasPreview = Boolean(pvRes?.filePath);
  const hasOrig = origRes.status === 'hot' && Boolean(origRes.filePath);

  if (variant === 'thumb') {
    if (hasThumb) return { filePath: thRes.filePath, rootDir: thRes.rootDir, mime: 'image/jpeg' };
    if (hasPreview) return { filePath: pvRes.filePath, rootDir: pvRes.rootDir, mime: 'image/jpeg' };
    if (hasOrig && row.media_kind !== 'video') return { filePath: origRes.filePath, rootDir: origRes.rootDir, mime: row.mime || 'image/jpeg' };
    return null;
  }
  if (variant === 'original') {
    if (hasOrig) return { filePath: origRes.filePath, rootDir: origRes.rootDir, mime: row.mime || 'application/octet-stream' };
    return null;
  }

  // auto: crisp compressed 2048px preview OR original <= 4MB for static images; JPEG thumb for GIFs/large files
  if (row.media_kind === 'image' && hasPreview) {
    return { filePath: pvRes.filePath, rootDir: pvRes.rootDir, mime: 'image/jpeg' };
  }
  const supportedDirectImage = row.media_kind === 'image' && ['jpg', 'jpeg', 'png', 'webp'].includes(String(row.ext || '').toLowerCase());
  if (supportedDirectImage && hasOrig) {
    try {
      if (fs.statSync(origRes.filePath).size <= 4 * 1024 * 1024) {
        return { filePath: origRes.filePath, rootDir: origRes.rootDir, mime: row.mime || 'image/jpeg' };
      }
    } catch {}
  }
  if (hasThumb) return { filePath: thRes.filePath, rootDir: thRes.rootDir, mime: 'image/jpeg' };
  if (hasOrig && row.media_kind !== 'video') return { filePath: origRes.filePath, rootDir: origRes.rootDir, mime: row.mime || 'image/jpeg' };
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
  const srv = http.createServer(async (req, res) => {
    try {
      const urlObj = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
      const pathname = urlObj.pathname;

      if (pathname === '/health') {
        const legacy = getActiveLegacyCounts();
        return sendJson(res, 200, {
          status: 'ok',
          version: 'v3-stage1-storage',
          loaded_at: state.loadedAt,
          sample_active: legacy.sample,
          private_active: legacy.private,
          max_upload_bytes: MAX_UPLOAD_BYTES,
          single_upload_max_bytes: SINGLE_UPLOAD_MAX_BYTES,
          cold_bridge_configured: Boolean(COLD_BRIDGE_URL),
          public_image_host_configured: Boolean(PUBLIC_IMAGE_BASE_URL),
        });
      }

      // Unauthenticated Public Image Host delivery: GET/HEAD/OPTIONS /i/<code.ext>
      const mPublicImg = pathname.match(/^\/i\/([a-zA-Z0-9]{10,20})(?:\.([a-z0-9]{2,6}))?$/i);
      if (mPublicImg) {
        if (req.method === 'OPTIONS') {
          res.writeHead(204, { ...PUBLIC_IMAGE_CORS_HEADERS, 'Access-Control-Max-Age': '86400' });
          return res.end();
        }
        if (req.method === 'GET' || req.method === 'HEAD') {
          const code = mPublicImg[1];
          const reqExt = (mPublicImg[2] || '').toLowerCase();
          const share = usersStore.db.getPublicShareByCode(code);
          if (!share || share.revoked_at > 0) {
            return sendJson(res, 404, { error: 'Image link not found or revoked' });
          }
          if (share.expires_at > 0 && Date.now() > share.expires_at) {
            return sendJson(res, 404, { error: 'Image link expired' });
          }
          if (reqExt && reqExt !== String(share.ext || '').toLowerCase()) {
            return sendJson(res, 404, { error: 'Image link extension mismatch' });
          }
          return await servePublicShareMedia(req, res, share);
        }
        return sendJson(res, 405, { error: 'Method not allowed' });
      }

      if (pathname === '/login' && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
        return res.end(LOGIN_HTML);
      }

      // ==================== Standalone Web Image-Host Portal (Registered Email Accounts Only) ====================

      if ((pathname === '/imagehost' || pathname === '/imagehost/') && req.method === 'GET') {
        const html = fs.readFileSync(IMAGEHOST_HTML_PATH, 'utf8');
        res.writeHead(200, {
          'Content-Type': 'text/html; charset=utf-8',
          'Cache-Control': 'no-store',
          'X-Content-Type-Options': 'nosniff',
          'X-Frame-Options': 'DENY',
        });
        return res.end(html);
      }

      if (pathname === '/api/imagehost/login' && req.method === 'POST') {
        let body = {};
        try {
          body = JSON.parse((await readBody(req, 16384)) || '{}');
        } catch {
          return sendJson(res, 400, { ok: false, error: '请求格式错误' });
        }
        const result = usersStore.loginWithEmail({
          email: body.email,
          password: body.password,
          deviceLabel: 'Web ImageHost',
        });
        if (!result.ok) {
          return sendJson(res, result.status, { ok: false, error: result.error });
        }
        const fakeAuth = {
          userId: result.user.id,
          email: result.user.email,
          displayName: result.user.display_name,
        };
        res.writeHead(200, {
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
          'Set-Cookie': buildSessionCookieHeader(req, result.token, 2592000),
        });
        return res.end(JSON.stringify({ ok: true, ...buildImageHostUserPayload(fakeAuth, req) }));
      }

      if (pathname === '/api/imagehost/register' && req.method === 'POST') {
        let body = {};
        try {
          body = JSON.parse((await readBody(req, 16384)) || '{}');
        } catch {
          return sendJson(res, 400, { ok: false, error: '请求格式错误' });
        }
        const result = usersStore.registerUser({
          email: body.email,
          password: body.password,
          inviteCode: body.invite_code,
          displayName: body.display_name,
          deviceLabel: 'Web ImageHost',
        });
        if (!result.ok) {
          return sendJson(res, result.status, { ok: false, error: result.error });
        }
        const fakeAuth = {
          userId: result.user.id,
          email: result.user.email,
          displayName: result.user.display_name,
        };
        res.writeHead(result.status, {
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
          'Set-Cookie': buildSessionCookieHeader(req, result.token, 2592000),
        });
        return res.end(JSON.stringify({ ok: true, ...buildImageHostUserPayload(fakeAuth, req) }));
      }

      if (pathname === '/api/imagehost/logout' && req.method === 'POST') {
        const auth = resolveAuth(req, urlObj);
        if (auth?.rawSessionToken) {
          usersStore.revokeSessionToken(auth.rawSessionToken);
        }
        res.writeHead(200, {
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
          'Set-Cookie': buildSessionCookieHeader(req, '', 0),
        });
        return res.end(JSON.stringify({ ok: true }));
      }

      if (pathname === '/api/imagehost/me' && req.method === 'GET') {
        const gate = resolveImageHostEmailAuth(req, urlObj);
        if (!gate.ok) return sendJson(res, gate.status, { ok: false, error: gate.error });
        return sendJson(res, 200, { ok: true, ...buildImageHostUserPayload(gate.auth, req) });
      }

      if (pathname === '/api/imagehost/upload' && req.method === 'POST') {
        const gate = resolveImageHostEmailAuth(req, urlObj);
        if (!gate.ok) return sendJson(res, gate.status, { ok: false, error: gate.error });
        const ihAuth = gate.auth;

        const origName = safeDecodeHeader(req.headers['x-filename']) || 'image.jpg';
        const mimeHdr = String(req.headers['x-mime-type'] || req.headers['content-type'] || '').trim();
        const width = Math.max(0, Number(req.headers['x-width'] || 0));
        const height = Math.max(0, Number(req.headers['x-height'] || 0));
        const expiresDaysRaw = Number(req.headers['x-expires-days'] || urlObj.searchParams.get('expires_days') || 0);
        const expiresDays = Number.isFinite(expiresDaysRaw) && expiresDaysRaw > 0
          ? Math.min(3650, Math.floor(expiresDaysRaw))
          : 0;
        const expiresAt = expiresDays > 0 ? Date.now() + expiresDays * 24 * 60 * 60 * 1000 : 0;

        const fmt = resolveSafeMediaFormat(origName, mimeHdr);
        if (!fmt || !IMAGEHOST_ALLOWED_EXTS.has(fmt.ext)) {
          return sendJson(res, 415, {
            ok: false,
            error: `独立图床仅支持图片格式（JPG/PNG/WebP/GIF/AVIF/BMP），不支持：${origName}`,
          });
        }

        const ownerUsed = usersStore.getUserUsedBytes(ihAuth.userId);
        const ownerQuota = usersStore.getUserQuotaBytes(ihAuth.userId);
        const remainingQuota = ownerQuota - ownerUsed;
        if (remainingQuota <= 0) {
          return sendJson(res, 413, { ok: false, error: '当前账号图库存储空间已满' });
        }
        const contentLen = Number(req.headers['content-length'] || 0);
        if (contentLen > IMAGEHOST_MAX_UPLOAD_BYTES) {
          return sendJson(res, 413, {
            ok: false,
            error: `单张图片超过上限（最大 ${Math.round(IMAGEHOST_MAX_UPLOAD_BYTES / 1024 / 1024)} MB）`,
          });
        }
        if (contentLen > 0 && contentLen > remainingQuota) {
          return sendJson(res, 413, { ok: false, error: '账号剩余存储空间不足' });
        }
        ensureDiskHeadroomForUpload(contentLen);

        const tmpPath = path.join(
          usersStore.db.chunksDir,
          `.ih_${process.pid}_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`
        );
        let streamed;
        try {
          streamed = await streamRequestToTempFile(req, tmpPath, Math.min(IMAGEHOST_MAX_UPLOAD_BYTES, remainingQuota));
        } catch (err) {
          if (err?.code === 'LIMIT_EXCEEDED') {
            return sendJson(res, 413, {
              ok: false,
              error: `图片超出单文件限制（最大 ${Math.round(IMAGEHOST_MAX_UPLOAD_BYTES / 1024 / 1024)} MB）或剩余空间`,
            });
          }
          return sendJson(res, 400, { ok: false, error: `上传中断：${err.message}` });
        }

        if (streamed.bytes === 0) {
          try { fs.unlinkSync(tmpPath); } catch {}
          return sendJson(res, 400, { ok: false, error: '不能上传空文件' });
        }

        const lib = usersStore.ensureUserImageHostLibrary(ihAuth.userId);
        if (!lib) {
          try { fs.unlinkSync(tmpPath); } catch {}
          return sendJson(res, 500, { ok: false, error: '无法初始化「🌐 公共图床」图库' });
        }

        const assetId = streamed.sha256.slice(0, 16);
        const { blobPath } = usersStore.ingestFileIntoCas(tmpPath, {
          sha256: streamed.sha256,
          ext: fmt.ext,
          mime: fmt.mime,
          mediaKind: fmt.mediaKind,
          sizeBytes: streamed.bytes,
          dhash: '',
        });
        usersStore.linkBlobToLibrary(lib.id, assetId, fmt.ext, blobPath);

        const today = new Date().toISOString().slice(0, 10);
        const resUpsert = usersStore.upsertUploadedAsset(lib, ihAuth.userId, {
          id: assetId,
          sha256: streamed.sha256,
          folder: '网页图床',
          orig_name: origName,
          ext: fmt.ext,
          mime: fmt.mime,
          media_kind: fmt.mediaKind,
          size_bytes: streamed.bytes,
          duration_ms: 0,
          w: width,
          h: height,
          cap: today,
          taken_at_ms: 0,
          dhash: '',
          summary: origName,
        });

        const { share, reused } = usersStore.db.createOrUpdatePublicShare({
          ownerUserId: ihAuth.userId,
          libraryId: lib.id,
          itemId: assetId,
          variant: 'original',
          ext: fmt.ext,
          mime: fmt.mime,
          isPrivateItem: false,
          title: origName,
          expiresAt,
        });

        const reqOrigin = resolveRequestOrigin(req);
        const payload = formatPublicSharePayload(share, req);
        return sendJson(res, resUpsert.deduplicated ? 200 : 201, {
          ok: true,
          deduplicated: resUpsert.deduplicated,
          reused,
          item_id: assetId,
          library_id: lib.id,
          library_name: lib.name,
          size_bytes: streamed.bytes,
          thumb_upload_url: `/api/imagehost/thumb?id=${assetId}`,
          public_base_url: PUBLIC_IMAGE_BASE_URL || reqOrigin,
          cn_base_url: CN_IMAGE_BASE_URL || reqOrigin,
          used_bytes: usersStore.getUserUsedBytes(ihAuth.userId),
          quota_max_bytes: ownerQuota,
          share: { ...payload, size_bytes: streamed.bytes },
        });
      }

      if (pathname === '/api/imagehost/thumb' && req.method === 'POST') {
        const gate = resolveImageHostEmailAuth(req, urlObj);
        if (!gate.ok) return sendJson(res, gate.status, { ok: false, error: gate.error });
        const assetId = String(urlObj.searchParams.get('id') || '').trim().toLowerCase();
        if (!/^[0-9a-f]{16}$/.test(assetId)) {
          return sendJson(res, 400, { ok: false, error: 'Invalid asset id' });
        }
        const lib = usersStore.findUserImageHostLibrary(gate.auth.userId);
        if (!lib) return sendJson(res, 404, { ok: false, error: 'Image host library not found' });
        const refRow = usersStore.db.getLibraryItem(lib.id, assetId);
        if (!refRow) return sendJson(res, 404, { ok: false, error: 'Item not found in image host library' });

        const libDir = usersStore.ensureCustomLibDirs(lib.id);
        const tmpThumb = path.join(libDir, 'thumbs', `.tmp_ih_${assetId}_${Date.now()}`);
        try {
          const streamed = await streamRequestToTempFile(req, tmpThumb, MAX_THUMB_BYTES);
          if (streamed.bytes < 64) {
            try { fs.unlinkSync(tmpThumb); } catch {}
            return sendJson(res, 400, { ok: false, error: 'Thumbnail too small' });
          }
          const dstThumb = path.join(libDir, 'thumbs', `${assetId}.jpg`);
          fs.renameSync(tmpThumb, dstThumb);
          if (refRow.sha256) {
            const ht = usersStore.db.getHotThumbPath(refRow.sha256);
            if (ht) linkOrCopyFile(dstThumb, ht);
          }
          usersStore.markAssetHasThumb(lib.id, assetId);
          return sendJson(res, 200, { ok: true, id: assetId, bytes: streamed.bytes });
        } catch (err) {
          return sendJson(res, 400, { ok: false, error: `缩略图上传失败：${err.message}` });
        }
      }

      if (pathname === '/api/imagehost/shares' && req.method === 'GET') {
        const gate = resolveImageHostEmailAuth(req, urlObj);
        if (!gate.ok) return sendJson(res, gate.status, { ok: false, error: gate.error });
        const limit = Math.min(200, Math.max(1, Number(urlObj.searchParams.get('limit') || 100)));
        const rows = usersStore.db.listPublicSharesByOwner(gate.auth.userId, { limit });
        const reqOrigin = resolveRequestOrigin(req);
        const shares = rows.map((row) => formatPublicSharePayload(row, req));
        return sendJson(res, 200, {
          ok: true,
          public_base_url: PUBLIC_IMAGE_BASE_URL || reqOrigin,
          cn_base_url: CN_IMAGE_BASE_URL || reqOrigin,
          global_cdn_configured: Boolean(PUBLIC_IMAGE_BASE_URL),
          total: shares.length,
          shares,
        });
      }

      const mIhShareOne = pathname.match(/^\/api\/imagehost\/shares\/([a-zA-Z0-9]{10,20})$/);
      if (mIhShareOne && req.method === 'DELETE') {
        const gate = resolveImageHostEmailAuth(req, urlObj);
        if (!gate.ok) return sendJson(res, gate.status, { ok: false, error: gate.error });
        const r = usersStore.db.revokePublicShare(mIhShareOne[1], gate.auth.userId, false);
        if (!r.ok) return sendJson(res, r.status || 404, { ok: false, error: r.error });
        return sendJson(res, 200, r);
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
      // Least-privilege lock: dedicated PM_COLD_TOKEN may ONLY access /api/cold/*
      if (auth.role === 'cold' && !pathname.startsWith('/api/cold/')) {
        return sendJson(res, 403, { error: 'Forbidden: cold storage token is restricted to /api/cold/*' });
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
          tagProfile: body.tag_profile,
          autoSuggestEnabled: body.auto_suggest_enabled,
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

      // Manual item tags / blocked_tags edit (custom + legacy): PATCH /api/libraries/:libId/items/:itemId/tags
      const mItemTags = pathname.match(/^\/api\/libraries\/(lib_[a-z0-9_]+)\/items\/([0-9a-f]{16,64})\/tags$/i);
      if (mItemTags && req.method === 'PATCH') {
        const body = JSON.parse((await readBody(req, 65536)) || '{}');
        const libId = mItemTags[1];
        const itemId = mItemTags[2];
        const legacyMeta = findLegacyItemMeta(libId, itemId);
        const resTags = usersStore.updateItemTags(
          auth,
          libId,
          itemId,
          {
            add_user_tags: body.add_user_tags,
            remove_user_tags: body.remove_user_tags,
            user_tags: body.user_tags,
            add_blocked_tags: body.add_blocked_tags,
            remove_blocked_tags: body.remove_blocked_tags,
            blocked_tags: body.blocked_tags,
            summary: body.summary,
          },
          Boolean(legacyMeta)
        );
        if (!resTags.ok) return sendJson(res, resTags.status, { ok: false, error: resTags.error });
        const itemObj = resTags.is_legacy
          ? refreshLegacyItemInMemory(libId, itemId)
          : resTags.item;
        return sendJson(res, 200, {
          ok: true,
          item: itemObj ? formatApiItem(auth, itemObj) : null,
        });
      }

      // Batch manual tags edit (up to 200 items, single transaction): POST /api/items/batch-tags
      if (pathname === '/api/items/batch-tags' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, 256 * 1024)) || '{}');
        const resBatch = usersStore.batchUpdateItemTags(
          auth,
          {
            items: Array.isArray(body.items) ? body.items : [],
            add_user_tags: body.add_user_tags,
            remove_user_tags: body.remove_user_tags,
            add_blocked_tags: body.add_blocked_tags,
            remove_blocked_tags: body.remove_blocked_tags,
          },
          (lid, iid) => Boolean(findLegacyItemMeta(lid, iid))
        );
        if (!resBatch.ok && resBatch.updated === 0) {
          return sendJson(res, resBatch.status, { ok: false, error: resBatch.error, updated: 0, failed: resBatch.failed });
        }
        for (const t of resBatch.touched_legacy || []) {
          refreshLegacyItemInMemory(t.library_id, t.id);
        }
        return sendJson(res, 200, {
          ok: true,
          updated: resBatch.updated,
          failed: resBatch.failed,
          error: resBatch.error || '',
        });
      }

      // Quick tags CRUD (V3 Stage 2 T6)
      if (pathname === '/api/quick-tags' && req.method === 'GET') {
        const tags = usersStore.db.listQuickTags(auth.userId);
        return sendJson(res, 200, { ok: true, tags });
      }
      if (pathname === '/api/quick-tags' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法管理快捷标签' });
        }
        const body = JSON.parse((await readBody(req, 16384)) || '{}');
        const row = usersStore.db.upsertQuickTag(auth.userId, body.tag, body.group_name || '');
        if (!row) {
          return sendJson(res, 400, { ok: false, error: '请输入有效的快捷标签' });
        }
        return sendJson(res, 201, { ok: true, tag: row, tags: usersStore.db.listQuickTags(auth.userId) });
      }
      const mQuickTagDel = pathname.match(/^\/api\/quick-tags\/(.+)$/);
      if (mQuickTagDel && req.method === 'DELETE') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令无法删除快捷标签' });
        }
        let rawTag = mQuickTagDel[1];
        try { rawTag = decodeURIComponent(rawTag); } catch {}
        const deleted = usersStore.db.deleteQuickTag(auth.userId, rawTag);
        if (!deleted) {
          return sendJson(res, 404, { ok: false, error: '快捷标签不存在' });
        }
        return sendJson(res, 200, { ok: true, deleted: true, tags: usersStore.db.listQuickTags(auth.userId) });
      }

      // ==================== Stage 3: Star, Silent Send Stats & Reset (S4/S5) ====================

      if (pathname === '/api/items/star' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, 16384)) || '{}');
        const libId = String(body.library_id || '').trim();
        const itemId = String(body.id || body.item_id || '').trim();
        const starred = body.starred !== false;
        const legacyMeta = findLegacyItemMeta(libId, itemId);
        const resStar = usersStore.setItemStarred(auth, libId, itemId, starred, Boolean(legacyMeta));
        if (!resStar.ok) return sendJson(res, resStar.status, { ok: false, error: resStar.error });
        const itemObj = resStar.is_legacy
          ? refreshLegacyItemInMemory(libId, itemId)
          : resStar.item;
        return sendJson(res, 200, {
          ok: true,
          starred: resStar.starred,
          item: itemObj ? formatApiItem(auth, itemObj) : null,
        });
      }

      if (pathname === '/api/items/record-send' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, 128 * 1024)) || '{}');
        const rawItems = Array.isArray(body.items)
          ? body.items
          : (body.library_id && (body.id || body.item_id))
            ? [{ library_id: body.library_id, id: body.id || body.item_id }]
            : [];
        const resRec = usersStore.recordItemsSent(
          auth,
          rawItems,
          (lid, iid) => Boolean(findLegacyItemMeta(lid, iid))
        );
        if (!resRec.ok && resRec.recorded === 0) {
          return sendJson(res, resRec.status, { ok: false, error: resRec.error, recorded: 0, failed: resRec.failed });
        }
        for (const t of resRec.touched_legacy || []) {
          refreshLegacyItemInMemory(t.library_id, t.id);
        }
        return sendJson(res, 200, {
          ok: true,
          recorded: resRec.recorded,
          failed: resRec.failed,
          error: resRec.error || '',
        });
      }

      if (pathname === '/api/items/reset-stats' && req.method === 'POST') {
        const body = JSON.parse((await readBody(req, 16384)) || '{}');
        const resReset = usersStore.resetSendStats(
          auth,
          { library_id: body.library_id || '', id: body.id || body.item_id || '' },
          (lid, iid) => Boolean(findLegacyItemMeta(lid, iid))
        );
        if (!resReset.ok) return sendJson(res, resReset.status, { ok: false, error: resReset.error });
        for (const t of resReset.touched_legacy || []) {
          refreshLegacyItemInMemory(t.library_id, t.id);
        }
        return sendJson(res, 200, {
          ok: true,
          reset_count: resReset.reset_count,
        });
      }

      // Soft-delete single item (30-day Recycle Bin retention): DELETE /api/libraries/:libId/items/:itemId
      const mDelItem = pathname.match(/^\/api\/libraries\/(lib_[a-z0-9_]+)\/items\/([0-9a-f]{16,64})$/i);
      if (mDelItem && req.method === 'DELETE') {
        const legacyMeta = findLegacyItemMeta(mDelItem[1], mDelItem[2]);
        const resDel = usersStore.deleteItemFromLibrary(auth, mDelItem[1], mDelItem[2], legacyMeta);
        if (!resDel.ok) return sendJson(res, resDel.status, { ok: false, error: resDel.error });
        try {
          usersStore.db.revokePublicSharesForItem(mDelItem[1], mDelItem[2]);
        } catch {}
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
            try {
              usersStore.db.revokePublicSharesForItem(entry?.library_id, entry?.item_id);
            } catch {}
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

      // ==================== Public Image Host Management (/api/shares) ====================

      if (pathname === '/api/shares' && req.method === 'GET') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持管理图床外链' });
        }
        const limit = Math.min(300, Math.max(1, Number(urlObj.searchParams.get('limit') || 200)));
        const rows = usersStore.db.listPublicSharesByOwner(auth.userId, { limit });
        const reqOrigin = resolveRequestOrigin(req);
        const shares = rows.map((row) => formatPublicSharePayload(row, req));
        return sendJson(res, 200, {
          ok: true,
          public_base_url: PUBLIC_IMAGE_BASE_URL || reqOrigin,
          cn_base_url: CN_IMAGE_BASE_URL || reqOrigin,
          global_cdn_configured: Boolean(PUBLIC_IMAGE_BASE_URL),
          total: shares.length,
          shares,
        });
      }

      if (pathname === '/api/shares' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持创建图床外链' });
        }
        let body = {};
        try {
          body = JSON.parse((await readBody(req, 128 * 1024)) || '{}');
        } catch {
          return sendJson(res, 400, { ok: false, error: '请求体 JSON 格式错误' });
        }

        const rawItems = Array.isArray(body.items) && body.items.length > 0
          ? body.items.slice(0, 50)
          : (body.library_id && (body.item_id || body.id))
            ? [{ library_id: body.library_id, item_id: body.item_id || body.id }]
            : [];
        if (rawItems.length === 0) {
          return sendJson(res, 400, { ok: false, error: '请提供至少 1 张需要生成外链的图片' });
        }

        const variant = String(body.variant || 'preview').trim().toLowerCase() === 'original' ? 'original' : 'preview';
        const expiresDaysRaw = Number(body.expires_days ?? 0);
        const expiresDays = Number.isFinite(expiresDaysRaw) && expiresDaysRaw > 0
          ? Math.min(3650, Math.floor(expiresDaysRaw))
          : 0;
        const expiresAt = body.expires_at !== undefined && Number(body.expires_at) > 0
          ? Number(body.expires_at)
          : (expiresDays > 0 ? Date.now() + expiresDays * 24 * 60 * 60 * 1000 : 0);
        const confirmPrivate = Boolean(body.confirm_private);

        // Pre-validate access & private-item explicit confirmation across the batch
        const resolvedList = [];
        for (const entry of rawItems) {
          const libId = String(entry?.library_id || '').trim();
          const itemId = String(entry?.item_id || entry?.id || '').trim().toLowerCase();
          if (!libId || !itemId) {
            return sendJson(res, 400, { ok: false, error: '缺少 library_id 或 item_id' });
          }
          if (!usersStore.canUserReadLibrary(auth, libId)) {
            return sendJson(res, 403, { ok: false, error: '无权访问所选图库' });
          }
          const target = resolveShareTargetItem(libId, itemId);
          if (!target) {
            return sendJson(res, 404, { ok: false, error: `图片不存在或已删除（${itemId}）` });
          }
          if (target.is_private && !canAccessPrivate) {
            return sendJson(res, 403, { ok: false, error: '当前账号无权访问私密图库' });
          }
          if (target.is_private && !confirmPrivate) {
            return sendJson(res, 400, {
              ok: false,
              require_private_confirm: true,
              error: '所选内容包含私密/家庭图库图片，公开外链任何人都可直接访问，请二次确认后生成',
            });
          }
          resolvedList.push(target);
        }

        const shares = [];
        for (const target of resolvedList) {
          const fmt = resolveShareDeliveryFormat(target, variant);
          const { share, reused } = usersStore.db.createOrUpdatePublicShare({
            ownerUserId: auth.userId,
            libraryId: target.library_id,
            itemId: target.item_id,
            variant: fmt.variant,
            ext: fmt.ext,
            mime: fmt.mime,
            isPrivateItem: target.is_private,
            title: target.title,
            expiresAt,
          });
          shares.push({
            ...formatPublicSharePayload(share, req, target),
            reused,
          });
        }

        const reqOrigin = resolveRequestOrigin(req);
        return sendJson(res, 200, {
          ok: true,
          public_base_url: PUBLIC_IMAGE_BASE_URL || reqOrigin,
          cn_base_url: CN_IMAGE_BASE_URL || reqOrigin,
          global_cdn_configured: Boolean(PUBLIC_IMAGE_BASE_URL),
          count: shares.length,
          share: shares[0],
          shares,
        });
      }

      const mShareOne = pathname.match(/^\/api\/shares\/([a-zA-Z0-9]{10,20})$/);
      if (mShareOne && req.method === 'DELETE') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持撤销图床外链' });
        }
        const r = usersStore.db.revokePublicShare(mShareOne[1], auth.userId, auth.isOwner);
        if (!r.ok) return sendJson(res, r.status || 404, { ok: false, error: r.error });
        return sendJson(res, 200, r);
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
        const casSha = String(entry.cas_sha256 || entry.item?.sha256 || '').toLowerCase();
        if (kind === 'thumb') {
          if (trashDir && entry.thumb_filename && fs.existsSync(path.join(trashDir, entry.thumb_filename))) {
            return serveValidatedFile(req, res, path.join(trashDir, entry.thumb_filename), trashDir, 'private, max-age=3600');
          }
          if (casSha) {
            const ht = usersStore.db.getHotThumbPath(casSha);
            if (ht && fs.existsSync(ht)) {
              return serveValidatedFile(req, res, ht, usersStore.db.hotThumbsDir, 'private, max-age=3600');
            }
          }
          if (trashDir && entry.orig_filename && entry.item?.media_kind !== 'video' && fs.existsSync(path.join(trashDir, entry.orig_filename))) {
            return serveValidatedFile(req, res, path.join(trashDir, entry.orig_filename), trashDir, 'private, max-age=3600');
          }
          if (casSha && entry.item?.media_kind !== 'video') {
            const blob = usersStore.db.getBlob(casSha);
            const bp = blob?.hot_path || (blob ? usersStore.db.getBlobFilePath(casSha, blob.ext) : '');
            if (blob?.hot_present && bp && fs.existsSync(bp)) {
              return serveValidatedFile(req, res, bp, usersStore.db.blobsDir, 'private, max-age=3600');
            }
          }
          return sendJson(res, 404, { error: 'No thumbnail available' });
        }
        if (trashDir && entry.orig_filename && fs.existsSync(path.join(trashDir, entry.orig_filename))) {
          return serveValidatedFile(req, res, path.join(trashDir, entry.orig_filename), trashDir, 'private, max-age=3600');
        }
        if (casSha) {
          const blob = usersStore.db.getBlob(casSha);
          if (blob) {
            const bp = blob.hot_path || usersStore.db.getBlobFilePath(casSha, blob.ext);
            if (blob.hot_present && bp && fs.existsSync(bp)) {
              return serveValidatedFile(req, res, bp, usersStore.db.blobsDir, 'private, max-age=3600');
            }
            if (blob.cold_status === 'archived' && blob.cold_key && COLD_BRIDGE_URL) {
              if (Number(blob.size_bytes || 0) > HYDRATE_MAX_BYTES) {
                return proxyColdBlobStream(req, res, blob);
              }
              const hydrated = await hydrateColdBlob(blob);
              return serveValidatedFile(req, res, hydrated, usersStore.db.blobsDir, 'private, max-age=3600');
            }
          }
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
          tagProfile: body.tag_profile,
          autoSuggestEnabled: body.auto_suggest_enabled,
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
        const fileDhash = normalizeDhash(req.headers['x-file-dhash']);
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
        const singleLimit = Math.min(SINGLE_UPLOAD_MAX_BYTES, MAX_UPLOAD_BYTES);
        if (contentLen > singleLimit) {
          return sendJson(res, 413, {
            ok: false,
            error: `超过单次直传上限（${Math.round(singleLimit / 1024 / 1024)} MB），请使用分片断点续传 /api/sync/chunk/init（最高支持 ${Math.round(MAX_UPLOAD_BYTES / 1024 / 1024 / 1024)} GB）`,
          });
        }
        if (contentLen > 0 && contentLen > remainingQuota) {
          return sendJson(res, 413, { ok: false, error: '剩余存储空间不足以容纳此文件' });
        }
        ensureDiskHeadroomForUpload(contentLen);

        const tmpPath = path.join(usersStore.db.chunksDir, `.single_${process.pid}_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`);

        let streamed;
        try {
          streamed = await streamRequestToTempFile(req, tmpPath, Math.min(singleLimit, remainingQuota));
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
        const { blobPath } = usersStore.ingestFileIntoCas(tmpPath, {
          sha256: streamed.sha256,
          ext: fmt.ext,
          mime: fmt.mime,
          mediaKind: fmt.mediaKind,
          sizeBytes: streamed.bytes,
          dhash: fileDhash,
        });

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
          taken_at_ms: takenAtMs > 946684800000 ? takenAtMs : 0,
          dhash: fileDhash,
        };

        // Fan out to ALL selected upload target libraries via 0-extra-byte CAS hardlink
        let allDedup = true;
        const resultItems = [];
        for (const lib of targetLibs) {
          usersStore.linkBlobToLibrary(lib.id, assetId, fmt.ext, blobPath);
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
          preview_upload_url: fmt.mediaKind === 'image' ? `/api/sync/preview?id=${assetId}&library_ids=${targetIds.join(',')}` : '',
          item: resultItems[0],
          items: resultItems,
        });
      }

      // ==================== 12 GB Resumable Chunked Upload Endpoints ====================

      if (pathname === '/api/sync/chunk/init' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持上传同步' });
        }
        const body = JSON.parse((await readBody(req, 65536)) || '{}');
        const reqIds = Array.isArray(body.library_ids)
          ? body.library_ids
          : body.library_id
            ? [body.library_id]
            : [];
        const targetLibs = usersStore.resolveWritableTargetLibs(auth, reqIds);
        if (targetLibs.length === 0) {
          return sendJson(res, 403, { ok: false, error: '尚未勾选可写的「上传仓库」，请先在仓库管理中勾选' });
        }

        const origName = String(body.filename || body.orig_name || 'upload.mp4').trim().slice(0, 180);
        const folder = String(body.folder || '手机相册').trim().slice(0, 80) || '手机相册';
        const mimeHdr = String(body.mime_type || body.mime || '').trim();
        const totalBytes = Number(body.total_bytes || 0);
        const expectedSha = String(body.expected_sha256 || body.sha256 || '').trim().toLowerCase();
        const fileDhash = normalizeDhash(body.dhash);
        const width = Math.max(0, Number(body.width || body.w || 0));
        const height = Math.max(0, Number(body.height || body.h || 0));
        const durationMs = Math.max(0, Number(body.duration_ms || 0));
        const takenAtMs = Number(body.taken_at_ms || body.taken_at || 0);

        const fmt = resolveSafeMediaFormat(origName, mimeHdr);
        if (!fmt) {
          return sendJson(res, 415, { ok: false, error: `不支持的媒体格式：${origName}` });
        }
        if (!Number.isFinite(totalBytes) || totalBytes <= 0) {
          return sendJson(res, 400, { ok: false, error: '无效的文件大小 total_bytes' });
        }
        if (totalBytes > MAX_UPLOAD_BYTES) {
          return sendJson(res, 413, { ok: false, error: `单个文件超过上限（最大 ${Math.round(MAX_UPLOAD_BYTES / 1024 / 1024 / 1024)} GB）` });
        }

        const primaryLib = targetLibs[0];
        const ownerUsed = usersStore.getUserUsedBytes(primaryLib.owner_id);
        const ownerQuota = usersStore.getUserQuotaBytes(primaryLib.owner_id);
        if (totalBytes > Math.max(0, ownerQuota - ownerUsed)) {
          return sendJson(res, 413, { ok: false, error: '剩余存储空间不足以容纳此文件' });
        }

        // Instant global CAS deduplication (0 bytes uploaded if SHA-256 already in blobs!)
        if (/^[0-9a-f]{64}$/.test(expectedSha)) {
          const existingBlob = usersStore.db.getBlob(expectedSha);
          if (existingBlob && (existingBlob.hot_present || existingBlob.cold_status === 'archived')) {
            const assetId = expectedSha.slice(0, 16);
            const capDate = takenAtMs > 946684800000
              ? new Date(takenAtMs).toISOString().slice(0, 10)
              : new Date().toISOString().slice(0, 10);
            const blobHotPath = existingBlob.hot_present
              ? (existingBlob.hot_path || usersStore.db.getBlobFilePath(expectedSha, existingBlob.ext))
              : '';
            const assetPayload = {
              id: assetId,
              sha256: expectedSha,
              folder,
              orig_name: origName,
              ext: existingBlob.ext || fmt.ext,
              mime: existingBlob.mime || fmt.mime,
              media_kind: existingBlob.media_kind || fmt.mediaKind,
              size_bytes: Number(existingBlob.size_bytes || totalBytes),
              duration_ms: durationMs,
              w: width,
              h: height,
              cap: capDate,
              taken_at_ms: takenAtMs > 946684800000 ? takenAtMs : 0,
              dhash: fileDhash || normalizeDhash(existingBlob.dhash),
              has_thumb: Boolean(usersStore.db.getHotThumbPath(expectedSha) && fs.existsSync(usersStore.db.getHotThumbPath(expectedSha))),
              has_preview: Boolean(usersStore.db.getHotPreviewPath(expectedSha) && fs.existsSync(usersStore.db.getHotPreviewPath(expectedSha))),
            };
            const resultItems = [];
            for (const lib of targetLibs) {
              if (blobHotPath && fs.existsSync(blobHotPath)) {
                usersStore.linkBlobToLibrary(lib.id, assetId, assetPayload.ext, blobHotPath);
              }
              const resUp = usersStore.upsertUploadedAsset(lib, auth.userId, assetPayload);
              resultItems.push(formatApiItem(auth, resUp.item));
            }
            const targetIds = targetLibs.map((l) => l.id);
            return sendJson(res, 200, {
              ok: true,
              instant_dedup: true,
              deduplicated: true,
              id: assetId,
              sha256: expectedSha,
              library_ids: targetIds,
              thumb_upload_url: `/api/sync/thumb?id=${assetId}&library_ids=${targetIds.join(',')}`,
              preview_upload_url: fmt.mediaKind === 'image' ? `/api/sync/preview?id=${assetId}&library_ids=${targetIds.join(',')}` : '',
              item: resultItems[0],
              items: resultItems,
            });
          }

          // Check if an incomplete resumable session already exists for this exact file!
          const resumable = usersStore.db.findResumableUploadSession(auth.userId, expectedSha, totalBytes);
          if (resumable) {
            return sendJson(res, 200, {
              ok: true,
              resumed: true,
              session_id: resumable.session_id,
              chunk_size: resumable.chunk_size,
              total_chunks: resumable.total_chunks,
              received_chunks: resumable.received_chunks,
              total_bytes: resumable.total_bytes,
            });
          }
        }

        const headroom = ensureDiskHeadroomForUpload(totalBytes);
        if (!headroom.ok) {
          return sendJson(res, 507, {
            ok: false,
            error: '广州热缓存磁盘暂满（正等待冷存归档释放空间），请稍后再试',
          });
        }

        const reqChunk = Number(body.chunk_size || DEFAULT_CHUNK_SIZE);
        const chunkSize = Math.max(MIN_CHUNK_SIZE, Math.min(MAX_CHUNK_SIZE, Number.isFinite(reqChunk) ? reqChunk : DEFAULT_CHUNK_SIZE));
        const totalChunks = Math.ceil(totalBytes / chunkSize);

        const sess = usersStore.db.createUploadSession({
          userId: auth.userId,
          targetLibIds: targetLibs.map((l) => l.id),
          origName,
          folder,
          ext: fmt.ext,
          mime: fmt.mime,
          mediaKind: fmt.mediaKind,
          totalBytes,
          chunkSize,
          totalChunks,
          expectedSha256: /^[0-9a-f]{64}$/.test(expectedSha) ? expectedSha : '',
          width,
          height,
          durationMs,
          takenAtMs,
          dhash: fileDhash,
        });
        return sendJson(res, 201, {
          ok: true,
          resumed: false,
          session_id: sess.session_id,
          chunk_size: sess.chunk_size,
          total_chunks: sess.total_chunks,
          received_chunks: sess.received_chunks,
          total_bytes: sess.total_bytes,
        });
      }

      const mChunkPut = pathname.match(/^\/api\/sync\/chunk\/(up_[0-9a-f]{16,32})\/(\d+)$/i);
      if (mChunkPut && req.method === 'PUT') {
        const sessionId = mChunkPut[1];
        const chunkIndex = Number(mChunkPut[2]);
        const sess = usersStore.db.getUploadSession(sessionId);
        if (!sess || sess.status !== 'uploading') {
          return sendJson(res, 404, { ok: false, error: '上传会话不存在或已完成' });
        }
        if (sess.user_id !== auth.userId && !auth.isOwner) {
          return sendJson(res, 403, { ok: false, error: '无权写入他人的上传会话' });
        }
        if (!Number.isInteger(chunkIndex) || chunkIndex < 0 || chunkIndex >= sess.total_chunks) {
          return sendJson(res, 400, { ok: false, error: `无效分片编号 ${chunkIndex}` });
        }
        if (!fs.existsSync(sess.temp_file_path)) {
          usersStore.db.abortUploadSession(sessionId);
          return sendJson(res, 410, { ok: false, error: '临时分片文件已失效，请重新初始化上传' });
        }

        const offset = chunkIndex * sess.chunk_size;
        const expectedLen = chunkIndex === sess.total_chunks - 1
          ? sess.total_bytes - offset
          : sess.chunk_size;
        const expectedChunkSha = String(req.headers['x-chunk-sha256'] || '').trim().toLowerCase();

        let chunkRes;
        try {
          chunkRes = await streamChunkToFileOffset(req, sess.temp_file_path, offset, expectedLen + 1024);
        } catch (err) {
          return sendJson(res, 400, { ok: false, error: `分片写入失败：${err.message}` });
        }
        if (chunkRes.bytes !== expectedLen) {
          return sendJson(res, 400, { ok: false, error: `分片长度不符（期望 ${expectedLen}，实收 ${chunkRes.bytes}）` });
        }
        if (expectedChunkSha && /^[0-9a-f]{64}$/.test(expectedChunkSha) && expectedChunkSha !== chunkRes.sha256) {
          return sendJson(res, 400, { ok: false, error: '分片 SHA-256 校验不一致，请重传该分片' });
        }

        const updated = usersStore.db.markChunkReceived(sessionId, chunkIndex);
        return sendJson(res, 200, {
          ok: true,
          session_id: sessionId,
          chunk_index: chunkIndex,
          bytes: chunkRes.bytes,
          chunk_sha256: chunkRes.sha256,
          received_count: updated.received_chunks.length,
          total_chunks: sess.total_chunks,
        });
      }

      const mChunkComplete = pathname.match(/^\/api\/sync\/chunk\/(up_[0-9a-f]{16,32})\/complete$/i);
      if (mChunkComplete && req.method === 'POST') {
        const sessionId = mChunkComplete[1];
        const sess = usersStore.db.getUploadSession(sessionId);
        if (!sess || sess.status !== 'uploading') {
          return sendJson(res, 404, { ok: false, error: '上传会话不存在或已完成' });
        }
        if (sess.user_id !== auth.userId && !auth.isOwner) {
          return sendJson(res, 403, { ok: false, error: '无权完成他人的上传会话' });
        }
        if (sess.received_chunks.length < sess.total_chunks) {
          const gotSet = new Set(sess.received_chunks);
          const missing = [];
          for (let i = 0; i < sess.total_chunks && missing.length < 20; i++) {
            if (!gotSet.has(i)) missing.push(i);
          }
          return sendJson(res, 400, { ok: false, error: '仍有分片未上传完成', missing_chunks: missing });
        }
        if (!fs.existsSync(sess.temp_file_path)) {
          usersStore.db.abortUploadSession(sessionId);
          return sendJson(res, 410, { ok: false, error: '分片临时文件缺失' });
        }

        const hashed = await hashFileAsync(sess.temp_file_path);
        if (hashed.bytes !== sess.total_bytes) {
          usersStore.db.abortUploadSession(sessionId);
          return sendJson(res, 400, { ok: false, error: `合并后文件大小不符（期望 ${sess.total_bytes}，实际 ${hashed.bytes}）` });
        }
        if (sess.expected_sha256 && sess.expected_sha256 !== hashed.sha256) {
          usersStore.db.abortUploadSession(sessionId);
          return sendJson(res, 400, { ok: false, error: '整文件 SHA-256 校验不一致，已清理临时文件请重试' });
        }

        const targetLibs = usersStore.resolveWritableTargetLibs(auth, sess.target_lib_ids);
        if (targetLibs.length === 0) {
          usersStore.db.abortUploadSession(sessionId);
          return sendJson(res, 403, { ok: false, error: '目标上传仓库已无写权限' });
        }

        const assetId = hashed.sha256.slice(0, 16);
        const { blobPath } = usersStore.ingestFileIntoCas(sess.temp_file_path, {
          sha256: hashed.sha256,
          ext: sess.ext,
          mime: sess.mime,
          mediaKind: sess.media_kind,
          sizeBytes: hashed.bytes,
          dhash: sess.dhash || '',
        });
        usersStore.db.completeUploadSession(sessionId);

        const capDate = sess.taken_at_ms > 946684800000
          ? new Date(sess.taken_at_ms).toISOString().slice(0, 10)
          : new Date().toISOString().slice(0, 10);

        const assetPayload = {
          id: assetId,
          sha256: hashed.sha256,
          folder: sess.folder,
          orig_name: sess.orig_name,
          ext: sess.ext,
          mime: sess.mime,
          media_kind: sess.media_kind,
          size_bytes: hashed.bytes,
          duration_ms: sess.duration_ms,
          w: sess.width,
          h: sess.height,
          cap: capDate,
          taken_at_ms: sess.taken_at_ms > 946684800000 ? sess.taken_at_ms : 0,
          dhash: sess.dhash || '',
        };

        let allDedup = true;
        const resultItems = [];
        for (const lib of targetLibs) {
          usersStore.linkBlobToLibrary(lib.id, assetId, sess.ext, blobPath);
          const resUp = usersStore.upsertUploadedAsset(lib, auth.userId, assetPayload);
          if (!resUp.deduplicated) allDedup = false;
          resultItems.push(formatApiItem(auth, resUp.item));
        }

        const targetIds = targetLibs.map((l) => l.id);
        return sendJson(res, allDedup ? 200 : 201, {
          ok: true,
          deduplicated: allDedup,
          id: assetId,
          sha256: hashed.sha256,
          library_id: targetIds[0],
          library_ids: targetIds,
          thumb_upload_url: `/api/sync/thumb?id=${assetId}&library_ids=${targetIds.join(',')}`,
          preview_upload_url: sess.media_kind === 'image' ? `/api/sync/preview?id=${assetId}&library_ids=${targetIds.join(',')}` : '',
          item: resultItems[0],
          items: resultItems,
        });
      }

      const mChunkSess = pathname.match(/^\/api\/sync\/chunk\/(up_[0-9a-f]{16,32})$/i);
      if (mChunkSess && (req.method === 'GET' || req.method === 'DELETE')) {
        const sessionId = mChunkSess[1];
        const sess = usersStore.db.getUploadSession(sessionId);
        if (!sess) return sendJson(res, 404, { ok: false, error: '上传会话不存在' });
        if (sess.user_id !== auth.userId && !auth.isOwner) {
          return sendJson(res, 403, { ok: false, error: '无权访问他人的上传会话' });
        }
        if (req.method === 'DELETE') {
          usersStore.db.abortUploadSession(sessionId);
          return sendJson(res, 200, { ok: true, aborted: true });
        }
        return sendJson(res, 200, {
          ok: true,
          session_id: sess.session_id,
          status: sess.status,
          chunk_size: sess.chunk_size,
          total_chunks: sess.total_chunks,
          received_chunks: sess.received_chunks,
          total_bytes: sess.total_bytes,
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
          const refRow = usersStore.db.getLibraryItem(targetLibs[0].id, assetId);
          if (refRow?.sha256) {
            const ht = usersStore.db.getHotThumbPath(refRow.sha256);
            if (ht) linkOrCopyFile(primaryThumb, ht);
          }
          usersStore.markAssetHasThumb(targetLibs[0].id, assetId);
          for (let i = 1; i < targetLibs.length; i++) {
            const libDir = usersStore.ensureCustomLibDirs(targetLibs[i].id);
            linkOrCopyFile(primaryThumb, path.join(libDir, 'thumbs', `${assetId}.jpg`));
            usersStore.markAssetHasThumb(targetLibs[i].id, assetId);
          }
          if (DIRECT_VISION_ENABLED && refRow?.media_kind !== 'video') {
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

      // Compressed 2048px HD display preview upload (always stays hot on Guangzhou SSD!)
      if (pathname === '/api/sync/preview' && req.method === 'POST') {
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
        const tmpPrev = path.join(primaryDir, 'previews', `.tmp_${assetId}_${Date.now()}`);
        try {
          const streamed = await streamRequestToTempFile(req, tmpPrev, MAX_PREVIEW_BYTES);
          if (streamed.bytes < 64) {
            try { fs.unlinkSync(tmpPrev); } catch {}
            return sendJson(res, 400, { ok: false, error: 'Preview too small' });
          }
          const primaryPrev = path.join(primaryDir, 'previews', `${assetId}.jpg`);
          fs.renameSync(tmpPrev, primaryPrev);
          const refRow = usersStore.db.getLibraryItem(targetLibs[0].id, assetId);
          if (refRow?.sha256) {
            const hp = usersStore.db.getHotPreviewPath(refRow.sha256);
            if (hp) linkOrCopyFile(primaryPrev, hp);
          }
          usersStore.markAssetHasPreview(targetLibs[0].id, assetId);
          for (let i = 1; i < targetLibs.length; i++) {
            const libDir = usersStore.ensureCustomLibDirs(targetLibs[i].id);
            linkOrCopyFile(primaryPrev, path.join(libDir, 'previews', `${assetId}.jpg`));
            usersStore.markAssetHasPreview(targetLibs[i].id, assetId);
          }
          return sendJson(res, 200, {
            ok: true,
            id: assetId,
            library_ids: targetLibs.map((l) => l.id),
            bytes: streamed.bytes,
            preview_url: `/media/lib/${targetLibs[0].id}/previews/${assetId}.jpg`,
          });
        } catch (err) {
          return sendJson(res, 400, { ok: false, error: `高清预览图上传失败：${err.message}` });
        }
      }

      // ==================== Cold Storage Archiver Bridge API (/api/cold/*) ====================

      if (pathname === '/api/cold/status' && req.method === 'GET') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const stats = usersStore.db.getHotCacheStats();
        return sendJson(res, 200, {
          ok: true,
          cold_bridge_configured: Boolean(COLD_BRIDGE_URL),
          hot_cache_max_bytes: usersStore.hotCacheMaxBytes,
          hot_cache_low_bytes: usersStore.hotCacheLowBytes,
          disk_available_bytes: getAvailableDiskBytes(USERS_ROOT),
          ...stats,
        });
      }

      if (pathname === '/api/cold/claim' && req.method === 'POST') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        let body = {};
        try {
          const raw = await readBody(req, 16384);
          if (raw.trim()) body = JSON.parse(raw);
        } catch {
          return sendJson(res, 400, { error: 'Invalid JSON body' });
        }
        const items = usersStore.db.claimBlobsForColdArchive(body.limit || 6, body.worker_id || 'sg-gdrive');
        return sendJson(res, 200, { ok: true, claimed: items.length, items });
      }

      const mColdBlob = pathname.match(/^\/api\/cold\/blob\/([0-9a-f]{64})$/i);
      if (mColdBlob && (req.method === 'GET' || req.method === 'HEAD')) {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const blob = usersStore.db.getBlob(mColdBlob[1]);
        if (!blob || !blob.hot_present) {
          return sendJson(res, 404, { error: 'Hot blob not found' });
        }
        const bp = blob.hot_path || usersStore.db.getBlobFilePath(blob.sha256, blob.ext);
        if (!bp || !fs.existsSync(bp)) {
          return sendJson(res, 404, { error: 'Blob file missing on disk' });
        }
        return serveValidatedFile(req, res, bp, usersStore.db.blobsDir, 'private, no-store');
      }

      if (pathname === '/api/cold/ack' && req.method === 'POST') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const body = JSON.parse((await readBody(req, 65536)) || '{}');
        const list = Array.isArray(body.results) ? body.results : [body];
        let archived = 0;
        let failed = 0;
        const errors = [];
        for (const entry of list) {
          const r = usersStore.db.ackColdArchive(entry);
          if (r.ok && r.cold_status === 'archived') archived++;
          else if (r.ok) failed++;
          else {
            failed++;
            errors.push(r.error || 'ack failed');
          }
        }
        const pruneRes = archived > 0 ? usersStore.pruneHotCache() : { evicted: 0, freed_bytes: 0 };
        return sendJson(res, errors.length > 0 && archived === 0 ? 400 : 200, {
          ok: errors.length === 0,
          archived,
          failed,
          errors,
          pruned: pruneRes.evicted,
          freed_bytes: pruneRes.freed_bytes,
        });
      }

      if (pathname === '/api/cold/prune' && req.method === 'POST') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const body = JSON.parse((await readBody(req, 16384)) || '{}');
        const resPrune = usersStore.pruneHotCache({
          maxBytes: body.max_bytes !== undefined ? Number(body.max_bytes) : usersStore.hotCacheMaxBytes,
          targetBytes: body.target_bytes !== undefined ? Number(body.target_bytes) : usersStore.hotCacheLowBytes,
          freeBytesNeeded: Number(body.free_bytes_needed || 0),
          emergency: Boolean(body.emergency),
        });
        return sendJson(res, 200, { ok: true, ...resPrune });
      }

      if (pathname === '/api/cold/deletions' && req.method === 'GET') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const items = usersStore.db.listBlobsPendingColdDelete(50);
        return sendJson(res, 200, { ok: true, items });
      }

      if (pathname === '/api/cold/deletions/ack' && req.method === 'POST') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const body = JSON.parse((await readBody(req, 32768)) || '{}');
        const shas = Array.isArray(body.sha256s) ? body.sha256s : body.sha256 ? [body.sha256] : [];
        let acked = 0;
        for (const s of shas) {
          if (usersStore.db.ackColdDelete(s)) acked++;
        }
        return sendJson(res, 200, { ok: true, acked });
      }

      if (pathname === '/api/cold/backup' && req.method === 'GET') {
        if (!auth.isOwner && !auth.isCold) {
          return sendJson(res, 403, { error: 'Forbidden: owner or cold token required' });
        }
        const snap = buildUsersBackupTarGz();
        const stamp = new Date().toISOString().replace(/[-:T]/g, '').slice(0, 15);
        res.writeHead(200, {
          'Content-Type': 'application/gzip',
          'Content-Length': snap.buffer.length,
          'Content-Disposition': `attachment; filename="txgz-backup-${stamp}.tar.gz"`,
          'X-Backup-Sha256': snap.sha256,
          'Cache-Control': 'no-store',
        });
        return res.end(snap.buffer);
      }

      if (pathname === '/api/admin/backup' && req.method === 'GET') {
        if (!auth.isOwner) {
          return sendJson(res, 403, { error: 'Forbidden: owner required' });
        }
        const snap = buildUsersBackupTarGz();
        const stamp = new Date().toISOString().replace(/[-:T]/g, '').slice(0, 15);
        res.writeHead(200, {
          'Content-Type': 'application/gzip',
          'Content-Length': snap.buffer.length,
          'Content-Disposition': `attachment; filename="picturemanager-backup-${stamp}.tar.gz"`,
          'X-Backup-Sha256': snap.sha256,
          'Cache-Control': 'no-store',
        });
        return res.end(snap.buffer);
      }

      if (pathname === '/api/admin/export-snapshot' && req.method === 'GET') {
        if (!auth.isOwner) {
          return sendJson(res, 403, { error: 'Forbidden: owner required' });
        }
        return sendJson(res, 200, { ok: true, snapshot: usersStore.db.exportSnapshot() });
      }

      // Check which locally synced files are safely cloud-stored & AI-tagged for optional local auto-clean/hide
      if (pathname === '/api/sync/cleanup-eligible' && req.method === 'POST') {
        if (auth.role === 'staff') {
          return sendJson(res, 403, { ok: false, error: '只读口令不支持本地清理校验' });
        }
        let body = {};
        try {
          body = JSON.parse((await readBody(req, 256 * 1024)) || '{}');
        } catch {
          return sendJson(res, 400, { ok: false, error: 'Invalid JSON body' });
        }
        const shas = Array.isArray(body.sha256s) ? body.sha256s : [];
        const requireColdArchived = body.require_cold_archived !== false;
        const includeManual = Boolean(body.include_manual);
        const accessibleLibs = usersStore
          .listAccessibleLibraries(auth, getActiveLegacyCounts())
          .filter((l) => l.permission === 'owner' || l.permission === 'write')
          .map((l) => l.id);
        const checkRes = usersStore.db.checkCleanupEligible(accessibleLibs, shas, {
          requireColdArchived,
          includeManual,
        });
        return sendJson(res, 200, {
          ok: true,
          require_cold_archived: requireColdArchived,
          include_manual: includeManual,
          ...checkRes,
        });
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
        const rawSort = (urlObj.searchParams.get('sort') || '').trim().toLowerCase();
        const validSorts = new Set(['latest', 'oldest', 'uploaded', 'frequent', 'size', 'size_asc', 'relevance', 'starred']);
        const effectiveSort = validSorts.has(rawSort) ? rawSort : (q ? 'relevance' : 'latest');
        const rawFilter = (urlObj.searchParams.get('filter') || 'all').trim().toLowerCase();
        const validFilters = new Set(['all', 'starred', 'video', 'gif', 'untagged']);
        const activeFilter = validFilters.has(rawFilter) ? rawFilter : 'all';
        const limit = Math.min(120, Math.max(1, Number(urlObj.searchParams.get('limit') || 60)));
        const offset = Math.max(0, Number(urlObj.searchParams.get('offset') || 0));

        const rawFolders = (urlObj.searchParams.get('folders') || '').trim();
        const activeFolders = rawFolders
          ? rawFolders.split(',').map((s) => s.trim()).filter(Boolean)
          : [];
        const folderSet = activeFolders.length > 0 ? new Set(activeFolders) : null;

        const userItems = getEnabledItemsForAuth(auth, filterLibId, { autoSuggestOnly: isSentenceMode });
        const scopedItems = [];
        for (const item of userItems) {
          if (scope === 'sample' && item.scope !== 'sample') continue;
          if (scope === 'private' && item.scope !== 'private_family') continue;
          if (standaloneOnly && !item.standalone) continue;
          if (folderSet && !folderSet.has(normalizeFolderName(item.folder))) continue;
          if (activeFilter === 'starred' && !item.starred) continue;
          if (activeFilter === 'video' && item.media_kind !== 'video') continue;
          if (activeFilter === 'gif' && item.media_kind !== 'gif') continue;
          if (activeFilter === 'untagged' && !isItemUntagged(item)) continue;
          scopedItems.push(item);
        }

        const rawParsed = q ? parseQuery(q) : null;
        const NON_AUTO_CONCEPTS = new Set(['screenshot', 'private_photo']);
        const compactSentenceLen = normalizeText(q).replace(/\s+/g, '').length;
        let parsed = rawParsed;
        if (isSentenceMode) {
          const autoConcepts = rawParsed
            ? rawParsed.concepts.filter((c) => !NON_AUTO_CONCEPTS.has(c.id))
            : [];
          const hasNonBareConcept = autoConcepts.some((c) => !c.isBareNumeric);
          const hasChassisOrGroup = Boolean(rawParsed && Array.isArray(rawParsed.orGroups) && rawParsed.orGroups.length > 0);
          // Guard lone bare 3-digit chassis numbers inside long casual sentences (e.g. "今天一共464顺丰发出")
          const bareNumOnlyLongSentence =
            autoConcepts.length > 0 &&
            !hasNonBareConcept &&
            !hasChassisOrGroup &&
            compactSentenceLen > 10;
          if (autoConcepts.length > 0 && !bareNumOnlyLongSentence) {
            const keptIds = new Set(autoConcepts.map((c) => c.id));
            parsed = {
              concepts: autoConcepts,
              orGroups: (rawParsed.orGroups || [])
                .map((g) => g.filter((id) => keptIds.has(id)))
                .filter((g) => g.length >= 2),
              residuals: [],
              notes: rawParsed.notes.filter((n) => !n.includes('截图') && !n.includes('生活照')),
            };
          } else {
            parsed = null;
          }
        }

        if (isSentenceMode) {
          const isColorOnly = Boolean(
            parsed && parsed.concepts.length > 0 && parsed.concepts.every((c) => COLOR_ONLY_CONCEPTS.has(c.id))
          );
          if (!parsed || isColorOnly) {
            const dyn = matchDynamicSentenceItems(q, scopedItems);
            if (dyn.matched.length > 0) {
              const boostedDyn = sortMatchedEntries(applyCompositeSearchBoost(dyn.matched, t0), 'relevance', t0);
              const diverseDyn = diversifyFirstScreen(boostedDyn, 12, 6);
              const page = diverseDyn.slice(offset, offset + limit).map(({ item, score, reasons }) =>
                formatApiItem(auth, item, score, reasons)
              );
              return sendJson(res, 200, {
                q,
                mode,
                scope,
                sort: effectiveSort,
                filter: activeFilter,
                active_folders: activeFolders,
                triggered: true,
                suggested_query: dyn.suggestedQuery,
                parsed_notes: dyn.notes,
                residuals: [],
                total: diverseDyn.length,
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
              sort: effectiveSort,
              filter: activeFilter,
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

        let matched = [];

        if (parsed && !isSentenceMode) {
          const softRes = searchWithSoftFallback(scopedItems, q, { parsed, minFullMatches: 5 });
          matched = softRes.results;
        } else {
          for (const item of scopedItems) {
            if (parsed) {
              const hit = scoreItemAgainstQuery(item._idx, parsed);
              if (!hit) continue;
              matched.push({ item, score: hit.score, reasons: hit.reasons });
            } else {
              matched.push({ item, score: 0, reasons: [] });
            }
          }
        }

        if (parsed) {
          matched = applyCompositeSearchBoost(matched, t0);
          matched = sortMatchedEntries(matched, effectiveSort, t0);
          if (effectiveSort === 'relevance') {
            matched = diversifyFirstScreen(matched, 12, 6);
          }
        } else {
          matched = sortMatchedEntries(matched, effectiveSort === 'relevance' ? 'latest' : effectiveSort, t0);
        }

        const suggestedQuery = parsed ? buildSuggestedQuery(parsed) : '';

        const page = matched.slice(offset, offset + limit).map(({ item, score, reasons }) =>
          formatApiItem(auth, item, score, reasons)
        );

        return sendJson(res, 200, {
          q,
          mode,
          scope,
          sort: effectiveSort,
          filter: activeFilter,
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

      // ==================== AI Deep Search (Scheme 1: Custom OpenAI API / Scheme 2: Free Singapore Gemini Web) ====================

      if (pathname === '/api/search/ai/test' && req.method === 'POST') {
        let body = {};
        try {
          body = JSON.parse((await readBody(req, 32 * 1024)) || '{}');
        } catch {
          return sendJson(res, 400, { ok: false, error: '请求体 JSON 格式错误' });
        }
        const provider = String(body.provider || 'openai_api').trim().toLowerCase() === 'gemini_web'
          ? 'gemini_web'
          : 'openai_api';
        try {
          const out = await testAiProvider({
            provider,
            apiUrl: body.api_url || '',
            apiKey: body.api_key || '',
            model: body.model || '',
            coldBridgeUrl: COLD_BRIDGE_URL,
            coldBridgeToken: COLD_BRIDGE_TOKEN,
          });
          return sendJson(res, out.ok ? 200 : 502, out);
        } catch (err) {
          return sendJson(res, 400, {
            ok: false,
            provider,
            error: String(err?.message || '连接测试失败').slice(0, 220),
          });
        }
      }

      if (pathname === '/api/search/ai' && req.method === 'POST') {
        const t0 = Date.now();
        let body = {};
        try {
          body = JSON.parse((await readBody(req, 64 * 1024)) || '{}');
        } catch {
          return sendJson(res, 400, { ok: false, error: '请求体 JSON 格式错误' });
        }
        const q = String(body.query || body.q || '').trim();
        if (!q || q.length > 500) {
          return sendJson(res, 400, { ok: false, error: '请输入 1~500 字的搜图描述' });
        }
        const provider = String(body.provider || 'openai_api').trim().toLowerCase() === 'gemini_web'
          ? 'gemini_web'
          : 'openai_api';
        const profileName = String(body.profile_name || (provider === 'gemini_web' ? '新加坡免费 Gemini Web' : '自定义 API')).trim().slice(0, 48);
        const filterLibId = String(body.library_id || '').trim();
        const explicitScope = String(body.scope || '').toLowerCase();
        const rawScope = explicitScope || (filterLibId ? 'all' : 'sample');
        const scope = !canAccessPrivate
          ? 'sample'
          : ['sample', 'private', 'all'].includes(rawScope) ? rawScope : 'sample';
        const limit = Math.min(40, Math.max(1, Number(body.limit || 24)));

        const activeFolders = Array.isArray(body.folders)
          ? body.folders.map((s) => String(s || '').trim()).filter(Boolean)
          : [];
        const folderSet = activeFolders.length > 0 ? new Set(activeFolders) : null;

        const userItems = getEnabledItemsForAuth(auth, filterLibId);
        const scopedItems = [];
        for (const item of userItems) {
          if (scope === 'sample' && item.scope !== 'sample') continue;
          if (scope === 'private' && item.scope !== 'private_family') continue;
          if (folderSet && !folderSet.has(normalizeFolderName(item.folder))) continue;
          scopedItems.push(item);
        }

        const libHint = filterLibId
          ? (usersStore.getLibrary(filterLibId)?.name || '')
          : activeFolders.length > 0
            ? `限定目录：${activeFolders.join('、')}`
            : '';

        try {
          const aiRes = await runAiDeepSearch({
            query: q,
            scopedItems,
            provider,
            apiUrl: body.api_url || '',
            apiKey: body.api_key || '',
            model: body.model || '',
            coldBridgeUrl: COLD_BRIDGE_URL,
            coldBridgeToken: COLD_BRIDGE_TOKEN,
            libraryHint: libHint,
            maxResults: limit,
          });
          const page = aiRes.picks.map(({ item, score, reasons }) =>
            formatApiItem(auth, item, score, reasons)
          );
          return sendJson(res, 200, {
            ok: true,
            q,
            provider: aiRes.provider,
            profile_name: profileName,
            model: aiRes.model,
            scope,
            active_folders: activeFolders,
            explanation: aiRes.explanation,
            intent_summary: aiRes.intent_summary,
            expanded_queries: aiRes.expanded_queries,
            candidate_count: aiRes.candidate_count,
            fallback_used: Boolean(aiRes.fallback_used),
            total: page.length,
            latency_ms: Date.now() - t0,
            items: page,
          });
        } catch (err) {
          return sendJson(res, 502, {
            ok: false,
            provider,
            profile_name: profileName,
            error: String(err?.message || 'AI 深度搜图失败').slice(0, 240),
            latency_ms: Date.now() - t0,
          });
        }
      }

      // ==================== Authenticated Media Streaming (Strict Library ACL) ====================

      const mLibMedia = pathname.match(
        /^\/media\/lib\/(lib_legacy_samples|lib_legacy_private|lib_[0-9a-f]{8,16})\/(thumbs|previews|originals)\/([0-9a-f]{16,64}\.[a-z0-9]{2,5})$/i
      );
      if (mLibMedia && (req.method === 'GET' || req.method === 'HEAD')) {
        const libId = mLibMedia[1];
        const kind = mLibMedia[2].toLowerCase();
        const fname = mLibMedia[3];
        if (!usersStore.canUserReadLibrary(auth, libId)) {
          return sendJson(res, 403, { error: 'Forbidden: no access to this library' });
        }
        const aid = fname.replace(/\.[a-z0-9]{2,5}$/i, '').toLowerCase();

        if (kind === 'thumbs') {
          const th = usersStore.resolveThumbFile(libId, aid);
          if (th) return serveValidatedFile(req, res, th.filePath, th.rootDir);
          const pv = usersStore.resolvePreviewFile(libId, aid);
          if (pv) return serveValidatedFile(req, res, pv.filePath, pv.rootDir);
          const origRes = usersStore.resolveOriginalAsset(libId, aid);
          if (origRes.status === 'hot' && origRes.row?.media_kind !== 'video') {
            return serveValidatedFile(req, res, origRes.filePath, origRes.rootDir);
          }
          return sendJson(res, 404, { error: 'Thumbnail not found' });
        }

        if (kind === 'previews') {
          const pv = usersStore.resolvePreviewFile(libId, aid);
          if (pv) return serveValidatedFile(req, res, pv.filePath, pv.rootDir);
          // Fallback cleanly to hot original if compressed preview not uploaded yet
          const origRes = usersStore.resolveOriginalAsset(libId, aid);
          if (origRes.status === 'hot') {
            return serveValidatedFile(req, res, origRes.filePath, origRes.rootDir);
          }
          if (origRes.status === 'cold' && origRes.blob && COLD_BRIDGE_URL) {
            if (Number(origRes.blob.size_bytes || 0) <= HYDRATE_MAX_BYTES) {
              const hydrated = await hydrateColdBlob(origRes.blob);
              return serveValidatedFile(req, res, hydrated, usersStore.db.blobsDir);
            }
            return proxyColdBlobStream(req, res, origRes.blob);
          }
          return sendJson(res, 404, { error: 'Preview not found' });
        }

        // kind === 'originals': 100% lossless original (hot SSD or transparent Google Drive cold hydration / Range stream!)
        const origRes = usersStore.resolveOriginalAsset(libId, aid);
        if (origRes.status === 'hot') {
          return serveValidatedFile(req, res, origRes.filePath, origRes.rootDir);
        }
        if (origRes.status === 'cold' && origRes.blob) {
          if (!COLD_BRIDGE_URL) {
            return sendJson(res, 503, { error: '原件位于云端冷存，回源服务暂未连通' });
          }
          try {
            if (Number(origRes.blob.size_bytes || 0) > HYDRATE_MAX_BYTES) {
              return await proxyColdBlobStream(req, res, origRes.blob);
            }
            const hydratedPath = await hydrateColdBlob(origRes.blob);
            return serveValidatedFile(req, res, hydratedPath, usersStore.db.blobsDir);
          } catch (err) {
            return sendJson(res, err?.statusCode || 502, { error: err?.message || '冷存回源失败' });
          }
        }
        // Final fallback for direct legacy disk files
        const root = usersStore.getCustomLibMediaRoot(libId);
        if (root) return serveMediaFile(req, res, root, 'originals', fname);
        return sendJson(res, 404, { error: 'Original not found' });
      }

      // Legacy sample media: accessible to owner, staff, OR any user explicitly shared lib_legacy_samples!
      const mSample = pathname.match(/^\/media\/samples\/(thumbs|previews|originals)\/([0-9a-f]{16}\.[a-z0-9]{2,5})$/i);
      if (mSample && (req.method === 'GET' || req.method === 'HEAD')) {
        if (!usersStore.canUserReadLibrary(auth, LIB_LEGACY_SAMPLES)) {
          return sendJson(res, 403, { error: 'Forbidden: legacy sample library not shared with this account' });
        }
        const sKind = mSample[1].toLowerCase();
        const sFile = mSample[2];
        if (sKind === 'originals') {
          const aid = sFile.replace(/\.[a-z0-9]{2,5}$/i, '').toLowerCase();
          const legacyMeta = findLegacyItemMeta(LIB_LEGACY_SAMPLES, aid);
          if (legacyMeta?.sha256) {
            const hydrated = await hydrateLegacyOriginal(legacyMeta, 'samples');
            if (hydrated) {
              return serveValidatedFile(req, res, hydrated, LEGACY_ORIG_CACHE_DIR);
            }
          }
          // Graceful fallback to Guangzhou hot preview while background Drive upload is in progress
          return serveMediaFile(req, res, SAMPLES_ROOT, 'previews', `${aid}.jpg`);
        }
        return serveMediaFile(req, res, SAMPLES_ROOT, sKind, sFile);
      }

      // Legacy private family media: follows owner's shareable toggle & explicit shares cleanly
      const mPrivate = pathname.match(/^\/media\/private\/(thumbs|previews|originals)\/([0-9a-f]{16}\.[a-z0-9]{2,5})$/i);
      if (mPrivate && (req.method === 'GET' || req.method === 'HEAD')) {
        if (!canAccessPrivate || !usersStore.canUserReadLibrary(auth, LIB_LEGACY_PRIVATE)) {
          return sendJson(res, 403, { error: 'Private media forbidden' });
        }
        const pKind = mPrivate[1].toLowerCase();
        const pFile = mPrivate[2];
        if (pKind === 'originals') {
          const aid = pFile.replace(/\.[a-z0-9]{2,5}$/i, '').toLowerCase();
          const legacyMeta = findLegacyItemMeta(LIB_LEGACY_PRIVATE, aid);
          if (legacyMeta?.sha256) {
            const hydrated = await hydrateLegacyOriginal(legacyMeta, 'private');
            if (hydrated) {
              return serveValidatedFile(req, res, hydrated, PRIVATE_ORIG_CACHE_DIR);
            }
          }
          return serveMediaFile(req, res, PRIVATE_ROOT, 'previews', `${aid}.jpg`);
        }
        return serveMediaFile(req, res, PRIVATE_ROOT, pKind, pFile);
      }

      return sendJson(res, 404, { error: 'Not found' });
    } catch (err) {
      console.error('Request error:', err);
      return sendJson(res, 500, { error: 'Internal server error' });
    }
  });
  const origClose = srv.close.bind(srv);
  srv.close = (...args) => {
    usersStore.close();
    return origClose(...args);
  };
  return srv;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const server = createAppServer();
  server.listen(PORT, '0.0.0.0', () => {
    console.log(`[picture-api] listening on 0.0.0.0:${PORT} (users=${USERS_ROOT}, maxUpload=${Math.round(MAX_UPLOAD_BYTES / 1024 / 1024)}MB)`);
  });
}
