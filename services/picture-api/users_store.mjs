import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { StorageDb } from './storage_db.mjs';

const __storeDir = path.dirname(fileURLToPath(import.meta.url));
const fuzzyMod = await import(
  fs.existsSync(path.join(__storeDir, 'fuzzy_search.mjs'))
    ? './fuzzy_search.mjs'
    : '../../src/search/fuzzy_search.mjs'
);
const { buildItemSearchIndex, normalizeText } = fuzzyMod;

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const SAFE_USER_ID_RE = /^(owner|u_[0-9a-f]{8,16})$/;
const SAFE_LIB_ID_RE = /^(lib_legacy_samples|lib_legacy_private|lib_[0-9a-f]{8,16})$/;
const SAFE_TRASH_ID_RE = /^tr_[0-9a-f]{12,24}$/;

export const LIB_LEGACY_SAMPLES = 'lib_legacy_samples';
export const LIB_LEGACY_PRIVATE = 'lib_legacy_private';
export const DEFAULT_OWNER_QUOTA_BYTES = Number(process.env.PM_OWNER_QUOTA_BYTES || 0) || (10 * 1024 * 1024 * 1024 * 1024); // 10 TiB (backed by 20 TiB Google Drive cold archive)
export const DEFAULT_USER_QUOTA_BYTES = Number(process.env.PM_USER_QUOTA_BYTES || 0) || (200 * 1024 * 1024 * 1024); // 200 GiB
export const DEFAULT_HOT_CACHE_MAX_BYTES = Number(process.env.PM_HOT_CACHE_MAX_BYTES || 0) || (15 * 1024 * 1024 * 1024); // 15 GiB Guangzhou hot LRU ceiling
export const DEFAULT_HOT_CACHE_LOW_BYTES = Number(process.env.PM_HOT_CACHE_LOW_BYTES || 0) || (12 * 1024 * 1024 * 1024); // 12 GiB prune target
export const TRASH_RETENTION_DAYS = 30;
export const DEFAULT_TRASH_RETENTION_MS = TRASH_RETENTION_DAYS * 24 * 60 * 60 * 1000;

function sha256FileSync(filePath) {
  const hash = crypto.createHash('sha256');
  const fd = fs.openSync(filePath, 'r');
  try {
    const buf = Buffer.allocUnsafe(256 * 1024);
    let bytesRead = 0;
    while ((bytesRead = fs.readSync(fd, buf, 0, buf.length, null)) > 0) {
      hash.update(buf.subarray(0, bytesRead));
    }
  } finally {
    fs.closeSync(fd);
  }
  return hash.digest('hex');
}

export const EXT_MIME_MAP = {
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  png: 'image/png',
  webp: 'image/webp',
  heic: 'image/heic',
  heif: 'image/heif',
  gif: 'image/gif',
  bmp: 'image/bmp',
  avif: 'image/avif',
  mp4: 'video/mp4',
  mov: 'video/quicktime',
  mkv: 'video/x-matroska',
  webm: 'video/webm',
  '3gp': 'video/3gpp',
  m4v: 'video/x-m4v',
};

const MIME_TO_EXT = {
  'image/jpeg': 'jpg',
  'image/jpg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/heic': 'heic',
  'image/heif': 'heif',
  'image/gif': 'gif',
  'image/bmp': 'bmp',
  'image/avif': 'avif',
  'video/mp4': 'mp4',
  'video/quicktime': 'mov',
  'video/x-matroska': 'mkv',
  'video/webm': 'webm',
  'video/3gpp': '3gp',
  'video/x-m4v': 'm4v',
};

const VIDEO_EXTS = new Set(['mp4', 'mov', 'mkv', 'webm', '3gp', 'm4v']);

export function resolveSafeMediaFormat(origFilename, mimeHeader) {
  const mime = String(mimeHeader || '').split(';')[0].trim().toLowerCase();
  const baseExt = path.extname(String(origFilename || '')).replace(/^\./, '').toLowerCase();
  let ext = '';
  if (baseExt && EXT_MIME_MAP[baseExt]) {
    ext = baseExt === 'jpeg' ? 'jpg' : baseExt;
  } else if (mime && MIME_TO_EXT[mime]) {
    ext = MIME_TO_EXT[mime];
  }
  if (!ext || !EXT_MIME_MAP[ext]) return null;
  const canonicalMime = EXT_MIME_MAP[ext];
  const mediaKind = ext === 'gif' ? 'gif' : VIDEO_EXTS.has(ext) ? 'video' : 'image';
  return { ext, mime: canonicalMime, mediaKind };
}

function atomicWriteJson(filePath, obj) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  const tmp = `${filePath}.${process.pid}.${Date.now()}.${crypto.randomBytes(2).toString('hex')}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 2), { encoding: 'utf8', mode: 0o600 });
  fs.renameSync(tmp, filePath);
}

function readJsonSafe(filePath, fallback) {
  try {
    if (!fs.existsSync(filePath)) return fallback;
    return JSON.parse(fs.readFileSync(filePath, 'utf8'));
  } catch (err) {
    console.warn(`[users_store] failed to read ${filePath}:`, err.message);
    return fallback;
  }
}

export function normalizeEmail(raw) {
  return String(raw || '').trim().toLowerCase();
}

export function isValidEmail(email) {
  return email.length >= 5 && email.length <= 120 && EMAIL_RE.test(email);
}

export function hashPassword(password) {
  const salt = crypto.randomBytes(16).toString('hex');
  const derived = crypto.scryptSync(String(password), salt, 64).toString('hex');
  return `scrypt$${salt}$${derived}`;
}

export function verifyPassword(password, storedHash) {
  if (!storedHash || !storedHash.startsWith('scrypt$')) return false;
  const parts = storedHash.split('$');
  if (parts.length !== 3) return false;
  const [, salt, expectedHex] = parts;
  const actualBuf = crypto.scryptSync(String(password), salt, 64);
  const expectedBuf = Buffer.from(expectedHex, 'hex');
  if (actualBuf.length !== expectedBuf.length) return false;
  return crypto.timingSafeEqual(actualBuf, expectedBuf);
}

export function hashSessionToken(rawToken) {
  return crypto.createHash('sha256').update(String(rawToken || '')).digest('hex');
}

function randomInviteCode() {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  const bytes = crypto.randomBytes(8);
  let out = '';
  for (let i = 0; i < 8; i++) {
    out += alphabet[bytes[i] % alphabet.length];
  }
  return `QBB-${out.slice(0, 4)}-${out.slice(4, 8)}`;
}

const SENTENCE_AUTO_STOPWORDS = new Set([
  '图片', '照片', '视频', '录像', '短片', '动图', '表情', '动态图',
  '测试', '未分类', '默认', '原图', '无损', '其他', '未知', '文件',
  '截图', '聊天截图', '私照', '生活照', '人像', '家庭', '写真',
  '黑色', '白色', '蓝色', '红色', '绿色', '黄色', '灰色', '银色', '粉色', '紫色', '橙色',
  '塑料膜', '防尘袋', '透明保护膜', '汽车改装', '改装样品', '汽车配件', '改装配件',
  '散件未装车', '黑色长条配件', '汽车外观饰件',
]);

function buildAutoSentenceTags(row) {
  const blockedSet = new Set(
    (Array.isArray(row.blocked_tags) ? row.blocked_tags : [])
      .map((t) => normalizeText(t).replace(/\s+/g, ''))
      .filter(Boolean)
  );
  if (row.media_origin === 'legacy' && (!Array.isArray(row.user_tags) || row.user_tags.length === 0)) return [];
  const rawList = [];
  if (Array.isArray(row.user_tags)) rawList.push(...row.user_tags);
  if (row.media_origin !== 'legacy') {
    if (Array.isArray(row.aliases)) rawList.push(...row.aliases);
    if (Array.isArray(row.parts)) rawList.push(...row.parts);
    if (row.brand && row.brand !== '未知') rawList.push(row.brand);
    if (row.model && row.model !== '未知') rawList.push(row.model);
    if (row.ocr_text) {
      const ocrStr = String(row.ocr_text).trim();
      if (ocrStr) {
        for (const seg of ocrStr.split(/[\s,，。！？、；：|\n\r/\\]+/)) {
          if (seg.trim()) rawList.push(seg.trim());
        }
        const compactOcr = normalizeText(ocrStr).replace(/\s+/g, '');
        if (compactOcr.length >= 2 && compactOcr.length <= 14) {
          rawList.push(ocrStr);
        }
      }
    }
  }
  const byNorm = new Map();
  for (const raw of rawList) {
    const display = String(raw || '').trim();
    if (!display) continue;
    const norm = normalizeText(display).replace(/\s+/g, '');
    if (!norm || /^\d+$/.test(norm) || SENTENCE_AUTO_STOPWORDS.has(norm) || blockedSet.has(norm)) continue;
    const isCjk = /[\u4e00-\u9fff]/.test(norm);
    if (isCjk) {
      if (norm.length < 2 || norm.length > 14) continue;
    } else {
      if (norm.length < 3 || norm.length > 20) continue;
    }
    if (!byNorm.has(norm)) {
      byNorm.set(norm, { norm, display: display.replace(/\s+/g, ' '), isCjk });
    }
  }
  return [...byNorm.values()].sort((a, b) => b.norm.length - a.norm.length);
}

export const VALID_TAG_PROFILES = new Set(['car_mod', 'meme', 'universal', 'manual_only']);

export function defaultTagProfileForLib(lib) {
  if (!lib) return 'universal';
  if (lib.kind === 'legacy_sample') return 'car_mod';
  if (lib.kind === 'legacy_private') return 'universal';
  return lib.ai_auto_classify === false ? 'manual_only' : 'universal';
}

export function defaultAutoSuggestForLib(lib) {
  if (!lib) return true;
  return lib.kind !== 'legacy_private';
}

export function indexCatalogRow(row, ownerId, libraryId, libraryName = '', tagProfile = '') {
  const mediaKind = row.media_kind || (row.ext === 'gif' ? 'gif' : VIDEO_EXTS.has(row.ext) ? 'video' : 'image');
  const origBase = row.orig_name ? path.basename(row.orig_name, path.extname(row.orig_name)) : '';
  const userTags = Array.isArray(row.user_tags) ? row.user_tags : [];
  const blockedTags = Array.isArray(row.blocked_tags) ? row.blocked_tags : [];
  const blockedNormSet = new Set(
    blockedTags.map((t) => normalizeText(t).replace(/\s+/g, '')).filter(Boolean)
  );
  const isBlocked = (s) => {
    const n = normalizeText(s).replace(/\s+/g, '');
    return Boolean(n && blockedNormSet.has(n));
  };

  const extraAliases = [];
  if (row.folder) extraAliases.push(row.folder);
  if (row.ocr_text) extraAliases.push(row.ocr_text);
  if (origBase) extraAliases.push(origBase);
  if (row.ext) extraAliases.push(row.ext);
  if (mediaKind === 'gif') extraAliases.push('gif', '动图', '表情', '动态图');
  if (mediaKind === 'video') extraAliases.push('video', '视频', '录像', '短片');
  const filteredAiAliases = (Array.isArray(row.aliases) ? row.aliases : []).filter((a) => !isBlocked(a));
  const mergedAliases = [...new Set([...filteredAiAliases, ...extraAliases])]
    .filter((a) => !isBlocked(a));
  const filteredParts = (Array.isArray(row.parts) ? row.parts : []).filter((p) => !isBlocked(p));

  const idxInput = {
    sample_id: row.id,
    pool: row.pool || 'user_upload',
    ground_truth_folder: row.folder || '',
    brand: row.brand || '',
    model: row.model || '',
    generation_or_year: row.year || '',
    kit_or_style: row.kit || '',
    color: row.color || '',
    is_standalone_part: Boolean(row.standalone),
    summary_zh: row.summary || (origBase ? `${row.folder || ''} ${origBase}`.trim() : ''),
    ocr_text: row.ocr_text || '',
    reason: '',
    part_or_view: filteredParts,
    search_aliases: mergedAliases,
    user_tags: userTags,
    blocked_tags: blockedTags,
    media_category: row.cat || mediaKind,
  };
  const _idx = buildItemSearchIndex(idxInput);
  const _autoTags = buildAutoSentenceTags({ ...row, parts: filteredParts, aliases: filteredAiAliases, user_tags: userTags, blocked_tags: blockedTags });
  return {
    ...row,
    owner_id: ownerId,
    library_id: libraryId,
    library_name: libraryName || row.library_name || '',
    tag_profile: tagProfile || row.tag_profile || '',
    scope: row.scope || 'sample',
    folder: row.folder || '',
    ext: row.ext || 'jpg',
    mime: row.mime || EXT_MIME_MAP[row.ext || 'jpg'] || 'image/jpeg',
    media_kind: mediaKind,
    size_bytes: Number(row.size_bytes || 0),
    duration_ms: Number(row.duration_ms || 0),
    taken_at_ms: Number(row.taken_at_ms || 0),
    uploaded_at_ms: Number(row.uploaded_at_ms || 0),
    orig_name: row.orig_name || '',
    tag_status: row.tag_status || 'done',
    parts: filteredParts,
    aliases: mergedAliases,
    user_tags: userTags,
    blocked_tags: blockedTags,
    starred: Boolean(row.starred),
    send_count: Number(row.send_count || 0),
    last_sent_at_ms: Number(row.last_sent_at_ms || 0),
    dhash: /^[0-9a-f]{16}$/i.test(String(row.dhash || '').trim()) ? String(row.dhash).trim().toLowerCase() : '',
    _idx,
    _autoTags,
  };
}

export class UsersStore {
  constructor(usersRoot, opts = {}) {
    this.usersRoot = path.resolve(usersRoot);
    this.libsDir = path.join(this.usersRoot, 'libs');
    this.trashFilesDir = path.join(this.usersRoot, 'trash_files');
    this.usersFile = path.join(this.usersRoot, 'users.json');
    this.sessionsFile = path.join(this.usersRoot, 'sessions.json');
    this.invitesFile = path.join(this.usersRoot, 'invites.json');
    this.librariesFile = path.join(this.usersRoot, 'libraries.json');
    this.legacyDeletedFile = path.join(this.usersRoot, 'legacy_deleted_ids.json');
    this.trashFile = path.join(this.usersRoot, 'trash.json');
    this.taggingQueueFile = path.join(this.usersRoot, 'tagging_queue.jsonl');

    const envRetention = Number(process.env.PM_TRASH_RETENTION_MS || 0);
    this.trashRetentionMs = Number(opts.trashRetentionMs || 0) > 0
      ? Number(opts.trashRetentionMs)
      : envRetention > 0
        ? envRetention
        : DEFAULT_TRASH_RETENTION_MS;

    const envLease = Number(process.env.PM_TAG_LEASE_MS || 0);
    this.tagLeaseMs = Number(opts.tagLeaseMs || 0) > 0
      ? Number(opts.tagLeaseMs)
      : envLease > 0
        ? envLease
        : 10 * 60 * 1000;
    this.videoThumbGraceMs = Number(opts.videoThumbGraceMs ?? 15 * 1000);

    this.hotCacheMaxBytes = Number(opts.hotCacheMaxBytes || 0) > 0
      ? Number(opts.hotCacheMaxBytes)
      : DEFAULT_HOT_CACHE_MAX_BYTES;
    this.hotCacheLowBytes = Number(opts.hotCacheLowBytes || 0) > 0
      ? Number(opts.hotCacheLowBytes)
      : DEFAULT_HOT_CACHE_LOW_BYTES;

    this.usersData = { users: {} };
    this.sessionsData = { sessions: {} };
    this.invitesData = { require_invite: true, invites: {} };
    this.librariesData = { libraries: {} };
    this.legacyDeletedSet = new Set();
    this.trashData = { version: 1, items: [] };
    // Map<libId, { version, items }>
    this.libCatalogCache = new Map();
    this.libVersionCounter = new Map();
    this.db = new StorageDb(this.usersRoot);

    this.init();
  }

  init() {
    fs.mkdirSync(this.usersRoot, { recursive: true });
    fs.mkdirSync(this.libsDir, { recursive: true });
    fs.mkdirSync(this.trashFilesDir, { recursive: true });

    this.usersData = readJsonSafe(this.usersFile, { users: {} });
    if (!this.usersData.users || typeof this.usersData.users !== 'object') {
      this.usersData.users = {};
    }
    if (!this.usersData.users.owner) {
      this.usersData.users.owner = {
        id: 'owner',
        email: '',
        display_name: '主管理员',
        role: 'owner',
        password_hash: '',
        quota_max_items: 100000,
        quota_max_bytes: DEFAULT_OWNER_QUOTA_BYTES,
        used_bytes: 0,
        enabled_libraries: {},
        upload_library_ids: [],
        created_at: new Date().toISOString(),
      };
      this.saveUsers();
    }

    this.sessionsData = readJsonSafe(this.sessionsFile, { sessions: {} });
    if (!this.sessionsData.sessions || typeof this.sessionsData.sessions !== 'object') {
      this.sessionsData.sessions = {};
    }

    this.invitesData = readJsonSafe(this.invitesFile, { require_invite: true, invites: {} });
    if (!this.invitesData.invites || typeof this.invitesData.invites !== 'object') {
      this.invitesData.invites = {};
    }

    const delDoc = readJsonSafe(this.legacyDeletedFile, { deleted: [] });
    this.legacyDeletedSet = new Set(Array.isArray(delDoc.deleted) ? delDoc.deleted : []);

    const trDoc = readJsonSafe(this.trashFile, { version: 1, items: [] });
    this.trashData = {
      version: 1,
      items: Array.isArray(trDoc.items) ? trDoc.items : [],
    };

    this.librariesData = readJsonSafe(this.librariesFile, { libraries: {} });
    if (!this.librariesData.libraries || typeof this.librariesData.libraries !== 'object') {
      this.librariesData.libraries = {};
    }
    this.ensureDefaultLibraries();
    this.migrateAllCatalogJsonsToSqlite();
    this.db.purgeStaleUploadSessions();
    this.purgeExpiredTrash();
  }

  close() {
    this.db?.close();
  }

  ensureDefaultLibraries() {
    let libDirty = false;
    let userDirty = false;
    const now = new Date().toISOString();

    if (!this.librariesData.libraries[LIB_LEGACY_SAMPLES]) {
      this.librariesData.libraries[LIB_LEGACY_SAMPLES] = {
        id: LIB_LEGACY_SAMPLES,
        name: '历史改装样品库',
        kind: 'legacy_sample',
        owner_id: 'owner',
        shareable: true,
        ai_auto_classify: true,
        tag_profile: 'car_mod',
        auto_suggest_enabled: true,
        deletable: false,
        shares: {},
        created_at: now,
      };
      libDirty = true;
    }
    if (!this.librariesData.libraries[LIB_LEGACY_PRIVATE]) {
      this.librariesData.libraries[LIB_LEGACY_PRIVATE] = {
        id: LIB_LEGACY_PRIVATE,
        name: '历史私密家庭库',
        kind: 'legacy_private',
        owner_id: 'owner',
        shareable: true, // All libraries default to shareable=true; owner can toggle anytime
        ai_auto_classify: true,
        tag_profile: 'universal',
        auto_suggest_enabled: false,
        deletable: false,
        shares: {},
        created_at: now,
      };
      libDirty = true;
    }

    // Backfill shareable / ai_auto_classify / tag_profile / auto_suggest_enabled defaults cleanly across all libraries
    for (const lib of Object.values(this.librariesData.libraries)) {
      if (lib.shareable === undefined) {
        lib.shareable = true;
        libDirty = true;
      }
      if (lib.ai_auto_classify === undefined) {
        lib.ai_auto_classify = true;
        libDirty = true;
      }
      if (!VALID_TAG_PROFILES.has(lib.tag_profile)) {
        lib.tag_profile = defaultTagProfileForLib(lib);
        libDirty = true;
      }
      if (lib.tag_profile === 'manual_only' && lib.ai_auto_classify !== false) {
        lib.ai_auto_classify = false;
        libDirty = true;
      } else if (lib.ai_auto_classify === false && lib.tag_profile !== 'manual_only') {
        lib.tag_profile = 'manual_only';
        libDirty = true;
      }
      if (lib.auto_suggest_enabled === undefined) {
        lib.auto_suggest_enabled = defaultAutoSuggestForLib(lib);
        libDirty = true;
      }
      // Migrate pre-v1.2.1 hardcoded shareable=false on legacy_private if never explicitly toggled by user
      if (lib.id === LIB_LEGACY_PRIVATE && lib.shareable_user_set !== true && lib.shareable === false) {
        lib.shareable = true;
        libDirty = true;
      }
    }

    for (const user of Object.values(this.usersData.users)) {
      if (!user.quota_max_bytes) {
        user.quota_max_bytes = user.role === 'owner' ? DEFAULT_OWNER_QUOTA_BYTES : DEFAULT_USER_QUOTA_BYTES;
        userDirty = true;
      }
      if (!user.enabled_libraries || typeof user.enabled_libraries !== 'object') {
        user.enabled_libraries = {};
        userDirty = true;
      }

      const ownedCustom = Object.values(this.librariesData.libraries).filter(
        (l) => l.owner_id === user.id && l.kind === 'custom'
      );
      let defaultLib = ownedCustom[0] || null;
      if (!defaultLib) {
        const libId = this.generateLibId();
        defaultLib = {
          id: libId,
          name: user.id === 'owner' ? '我的新图库' : '我的图库',
          kind: 'custom',
          owner_id: user.id,
          shareable: true,
          ai_auto_classify: true,
          tag_profile: 'universal',
          auto_suggest_enabled: true,
          deletable: true,
          shares: {},
          created_at: now,
        };
        this.librariesData.libraries[libId] = defaultLib;
        this.ensureCustomLibDirs(libId);
        libDirty = true;
        this.migrateLegacyUserFolderToLib(user.id, libId);
      }

      if (user.enabled_libraries[defaultLib.id] === undefined) {
        user.enabled_libraries[defaultLib.id] = true;
        userDirty = true;
      }

      // Migrate singular upload_library_id -> multi-select upload_library_ids[]
      if (!Array.isArray(user.upload_library_ids)) {
        const initial = [];
        if (user.upload_library_id && this.librariesData.libraries[user.upload_library_id]) {
          initial.push(user.upload_library_id);
        } else {
          initial.push(defaultLib.id);
        }
        user.upload_library_ids = initial;
        userDirty = true;
      } else {
        const cleaned = user.upload_library_ids.filter((id) => Boolean(this.librariesData.libraries[id]));
        if (cleaned.length !== user.upload_library_ids.length) {
          user.upload_library_ids = cleaned;
          userDirty = true;
        }
      }

      if (user.id === 'owner') {
        if (user.enabled_libraries[LIB_LEGACY_SAMPLES] === undefined) {
          user.enabled_libraries[LIB_LEGACY_SAMPLES] = false;
          userDirty = true;
        }
        if (user.enabled_libraries[LIB_LEGACY_PRIVATE] === undefined) {
          user.enabled_libraries[LIB_LEGACY_PRIVATE] = false;
          userDirty = true;
        }
      }
    }

    if (libDirty) this.saveLibraries();
    if (userDirty) this.saveUsers();
  }

  migrateLegacyUserFolderToLib(userId, targetLibId) {
    const oldCatPath = path.join(this.usersRoot, userId, 'catalog.json');
    if (!fs.existsSync(oldCatPath)) return;
    try {
      const oldDoc = readJsonSafe(oldCatPath, { items: [] });
      if (!Array.isArray(oldDoc.items) || oldDoc.items.length === 0) return;
      const libDir = this.ensureCustomLibDirs(targetLibId);
      for (const sub of ['originals', 'thumbs']) {
        const srcSub = path.join(this.usersRoot, userId, sub);
        if (!fs.existsSync(srcSub)) continue;
        for (const f of fs.readdirSync(srcSub)) {
          const srcFile = path.join(srcSub, f);
          const dstFile = path.join(libDir, sub, f);
          if (fs.statSync(srcFile).isFile() && !fs.existsSync(dstFile)) {
            fs.renameSync(srcFile, dstFile);
          }
        }
      }
      const dstCat = path.join(libDir, 'catalog.json');
      atomicWriteJson(dstCat, { version: 3, library_id: targetLibId, items: oldDoc.items });
      fs.renameSync(oldCatPath, `${oldCatPath}.migrated`);
      this.invalidateLibraryCatalog(targetLibId);
    } catch (err) {
      console.warn('[users_store] migration warning:', err.message);
    }
  }

  generateLibId() {
    let libId = `lib_${crypto.randomBytes(6).toString('hex')}`;
    while (this.librariesData.libraries[libId]) {
      libId = `lib_${crypto.randomBytes(6).toString('hex')}`;
    }
    return libId;
  }

  saveUsers() {
    atomicWriteJson(this.usersFile, this.usersData);
  }

  saveSessions() {
    atomicWriteJson(this.sessionsFile, this.sessionsData);
  }

  saveInvites() {
    atomicWriteJson(this.invitesFile, this.invitesData);
  }

  saveLibraries() {
    atomicWriteJson(this.librariesFile, this.librariesData);
  }

  saveLegacyDeleted() {
    atomicWriteJson(this.legacyDeletedFile, { deleted: [...this.legacyDeletedSet] });
  }

  saveTrash() {
    atomicWriteJson(this.trashFile, this.trashData);
  }

  generateTrashId() {
    let tid = `tr_${crypto.randomBytes(6).toString('hex')}`;
    while (this.trashData.items.some((t) => t.trash_id === tid)) {
      tid = `tr_${crypto.randomBytes(6).toString('hex')}`;
    }
    return tid;
  }

  moveFileSafe(srcPath, dstPath) {
    if (!fs.existsSync(srcPath)) return false;
    fs.mkdirSync(path.dirname(dstPath), { recursive: true });
    try {
      fs.renameSync(srcPath, dstPath);
    } catch {
      fs.copyFileSync(srcPath, dstPath);
      try { fs.unlinkSync(srcPath); } catch {}
    }
    return true;
  }

  isLegacyItemDeleted(itemId) {
    return this.legacyDeletedSet.has(String(itemId || ''));
  }

  getUser(userId) {
    if (!SAFE_USER_ID_RE.test(String(userId || ''))) return null;
    return this.usersData.users[userId] || null;
  }

  findUserByEmail(email) {
    const norm = normalizeEmail(email);
    if (!norm) return null;
    for (const u of Object.values(this.usersData.users)) {
      if (normalizeEmail(u.email) === norm) return u;
    }
    return null;
  }

  getLibrary(libId) {
    if (!SAFE_LIB_ID_RE.test(String(libId || ''))) return null;
    return this.librariesData.libraries[libId] || null;
  }

  ensureCustomLibDirs(libId) {
    if (!SAFE_LIB_ID_RE.test(String(libId || ''))) {
      throw new Error('Invalid library id');
    }
    const base = path.join(this.libsDir, libId);
    fs.mkdirSync(path.join(base, 'thumbs'), { recursive: true });
    fs.mkdirSync(path.join(base, 'previews'), { recursive: true });
    fs.mkdirSync(path.join(base, 'originals'), { recursive: true });
    return base;
  }

  getCustomLibMediaRoot(libId) {
    if (!SAFE_LIB_ID_RE.test(String(libId || ''))) return null;
    return path.join(this.libsDir, libId);
  }

  getCustomLibCatalogPath(libId) {
    const root = this.getCustomLibMediaRoot(libId);
    return root ? path.join(root, 'catalog.json') : null;
  }

  /**
   * Zero-loss automatic migration: ingests any V2 `libs/<libId>/catalog.json` into SQLite
   * and registers any local `originals/<id>.<ext>` into global CAS `blobs/`.
   * Keeps original file as `catalog.json.v2bak` for safety and also transparently picks up
   * any test fixture dropping a `catalog.json` at runtime.
   */
  ingestCatalogJsonIfPresent(libId) {
    const catPath = this.getCustomLibCatalogPath(libId);
    if (!catPath || !fs.existsSync(catPath)) return false;
    const root = this.getCustomLibMediaRoot(libId);
    try {
      const raw = readJsonSafe(catPath, { items: [] });
      const items = Array.isArray(raw.items) ? raw.items : [];
      const baseNow = Date.now();
      for (let i = 0; i < items.length; i++) {
        const row = { ...items[i] };
        const ext = row.ext || 'jpg';
        const origFile = root ? path.join(root, 'originals', `${row.id}.${ext}`) : '';
        if (origFile && fs.existsSync(origFile) && fs.statSync(origFile).isFile()) {
          const sha = row.sha256 && /^[0-9a-f]{64}$/.test(String(row.sha256).toLowerCase())
            ? String(row.sha256).toLowerCase()
            : sha256FileSync(origFile);
          row.sha256 = sha;
          const sz = fs.statSync(origFile).size;
          if (!row.size_bytes) row.size_bytes = sz;
          const blobPath = this.db.getBlobFilePath(sha, ext);
          if (blobPath) {
            this.linkOrCopySafe(origFile, blobPath);
            this.db.upsertBlob({
              sha256: sha,
              ext,
              mime: row.mime || EXT_MIME_MAP[ext] || 'image/jpeg',
              media_kind: row.media_kind || (ext === 'gif' ? 'gif' : VIDEO_EXTS.has(ext) ? 'video' : 'image'),
              size_bytes: sz,
              hot_present: 1,
              hot_path: blobPath,
            });
          }
        }
        // Preserve catalog.json ordering (index 0 = newest) if uploaded_at_ms missing
        if (!row.uploaded_at_ms) {
          const parsed = Date.parse(row.uploaded_at || '');
          row.uploaded_at_ms = Number.isFinite(parsed) && parsed > 0 ? parsed : (baseNow - i);
        }
        // Check hot thumb / preview presence
        if (root && fs.existsSync(path.join(root, 'thumbs', `${row.id}.jpg`))) {
          row.has_thumb = true;
          if (row.sha256) {
            const ht = this.db.getHotThumbPath(row.sha256);
            if (ht) this.linkOrCopySafe(path.join(root, 'thumbs', `${row.id}.jpg`), ht);
          }
        }
        if (root && fs.existsSync(path.join(root, 'previews', `${row.id}.jpg`))) {
          row.has_preview = true;
          if (row.sha256) {
            const hp = this.db.getHotPreviewPath(row.sha256);
            if (hp) this.linkOrCopySafe(path.join(root, 'previews', `${row.id}.jpg`), hp);
          }
        }
        this.db.upsertLibraryItem(libId, row);
      }
      const bakPath = `${catPath}.v2bak`;
      try {
        if (fs.existsSync(bakPath)) fs.unlinkSync(bakPath);
        fs.renameSync(catPath, bakPath);
      } catch {}
      this.invalidateLibraryCatalog(libId);
      return true;
    } catch (err) {
      console.warn(`[users_store] catalog migration warning (${libId}):`, err.message);
      return false;
    }
  }

  migrateAllCatalogJsonsToSqlite() {
    for (const libId of Object.keys(this.librariesData.libraries || {})) {
      this.ingestCatalogJsonIfPresent(libId);
    }
    if (fs.existsSync(this.libsDir)) {
      for (const name of fs.readdirSync(this.libsDir)) {
        if (SAFE_LIB_ID_RE.test(name)) {
          this.ingestCatalogJsonIfPresent(name);
        }
      }
    }
  }

  /**
   * Ingests a temp uploaded file into global CAS `blobs/<p2>/<sha256>.<ext>`
   * and attaches 0-extra-byte hardlinks into target libraries' `originals/` dirs.
   */
  ingestFileIntoCas(tmpPath, { sha256, ext, mime, mediaKind, sizeBytes, dhash = '' }) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    const blobPath = this.db.getBlobFilePath(cleanSha, ext);
    if (!blobPath) throw new Error('Invalid sha256 for CAS blob');
    fs.mkdirSync(path.dirname(blobPath), { recursive: true });
    if (fs.existsSync(blobPath)) {
      try { if (tmpPath && tmpPath !== blobPath && fs.existsSync(tmpPath)) fs.unlinkSync(tmpPath); } catch {}
    } else if (tmpPath && fs.existsSync(tmpPath)) {
      this.moveFileSafe(tmpPath, blobPath);
    }
    const blob = this.db.upsertBlob({
      sha256: cleanSha,
      ext,
      mime,
      media_kind: mediaKind,
      size_bytes: sizeBytes,
      dhash,
      hot_present: 1,
      hot_path: blobPath,
    });
    return { blobPath, blob };
  }

  linkBlobToLibrary(libId, assetId, ext, blobPath) {
    if (!blobPath || !fs.existsSync(blobPath)) return '';
    const libDir = this.ensureCustomLibDirs(libId);
    const dst = path.join(libDir, 'originals', `${assetId}.${ext}`);
    this.linkOrCopySafe(blobPath, dst);
    return dst;
  }

  resolveOriginalAsset(libId, itemId) {
    const row = this.db.getLibraryItem(libId, itemId);
    const root = this.getCustomLibMediaRoot(libId);
    if (row && row.sha256) {
      const blob = this.db.getBlob(row.sha256);
      if (blob) {
        const bp = blob.hot_path || this.db.getBlobFilePath(blob.sha256, blob.ext);
        if (blob.hot_present && bp && fs.existsSync(bp)) {
          this.db.touchBlobAccess(blob.sha256);
          return { status: 'hot', filePath: bp, rootDir: this.db.blobsDir, blob, row };
        }
        if (blob.cold_status === 'archived' && blob.cold_key) {
          return { status: 'cold', filePath: '', rootDir: this.db.blobsDir, blob, row };
        }
      }
    }
    if (row && root) {
      const ext = row.ext || 'jpg';
      const legPath = path.join(root, 'originals', `${row.id}.${ext}`);
      if (fs.existsSync(legPath)) {
        return { status: 'hot', filePath: legPath, rootDir: root, blob: null, row };
      }
    }
    return { status: 'missing', filePath: '', rootDir: root || this.db.blobsDir, blob: null, row };
  }

  resolveThumbFile(libId, itemId) {
    const row = this.db.getLibraryItem(libId, itemId);
    if (row?.sha256) {
      const ht = this.db.getHotThumbPath(row.sha256);
      if (ht && fs.existsSync(ht)) return { filePath: ht, rootDir: this.db.hotThumbsDir, row };
    }
    const root = this.getCustomLibMediaRoot(libId);
    if (root) {
      const p = path.join(root, 'thumbs', `${String(itemId).toLowerCase()}.jpg`);
      if (fs.existsSync(p)) return { filePath: p, rootDir: root, row };
    }
    return null;
  }

  resolvePreviewFile(libId, itemId) {
    const row = this.db.getLibraryItem(libId, itemId);
    if (row?.sha256) {
      const hp = this.db.getHotPreviewPath(row.sha256);
      if (hp && fs.existsSync(hp)) return { filePath: hp, rootDir: this.db.hotPreviewsDir, row };
    }
    const root = this.getCustomLibMediaRoot(libId);
    if (root) {
      const p = path.join(root, 'previews', `${String(itemId).toLowerCase()}.jpg`);
      if (fs.existsSync(p)) return { filePath: p, rootDir: root, row };
    }
    return null;
  }

  countTotalBlobReferences(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!/^[0-9a-f]{64}$/.test(cleanSha)) return 0;
    let refs = this.db.countActiveLibraryRefsForSha(cleanSha);
    for (const t of this.trashData.items) {
      if (!t.is_legacy && String(t.cas_sha256 || t.item?.sha256 || '').toLowerCase() === cleanSha) {
        refs++;
      }
    }
    return refs;
  }

  cleanupBlobIfUnreferenced(sha256) {
    const cleanSha = String(sha256 || '').trim().toLowerCase();
    if (!/^[0-9a-f]{64}$/.test(cleanSha)) return { cleaned: false };
    if (this.countTotalBlobReferences(cleanSha) > 0) return { cleaned: false };
    return { cleaned: true, ...this.db.markBlobDeletePendingOrRemove(cleanSha) };
  }

  /**
   * LRU hot-original cache pruner (Guangzhou SSD protection).
   * Strictly evicts ONLY blobs already SHA-256 verified archived in Google Drive (`cold_status='archived'`).
   * Protects starred items, recent uploads (<7d), and recently sent items (<7d) unless `emergency=true`.
   */
  pruneHotCache({ maxBytes = this.hotCacheMaxBytes, targetBytes = this.hotCacheLowBytes, freeBytesNeeded = 0, emergency = false, nowMs = Date.now() } = {}) {
    const statsBefore = this.db.getHotCacheStats();
    let curHot = statsBefore.hot_bytes;
    const needFree = Number(freeBytesNeeded || 0);
    if (!emergency && needFree <= 0 && curHot <= maxBytes) {
      return { evicted: 0, freed_bytes: 0, hot_bytes_before: curHot, hot_bytes_after: curHot };
    }

    const candidates = this.db.listEvictableBlobs({ emergency, nowMs });
    let evicted = 0;
    let freedBytes = 0;
    const touchedLibs = new Set();

    for (const b of candidates) {
      if (needFree > 0) {
        if (freedBytes >= needFree && curHot <= maxBytes) break;
      } else if (curHot <= targetBytes) {
        break;
      }

      // Unlink master CAS file AND all per-library hardlinks so OS immediately reclaims disk blocks!
      const refRows = this.db.db.prepare('SELECT library_id, id, ext FROM library_items WHERE sha256 = ?').all(b.sha256);
      for (const r of refRows) {
        const root = this.getCustomLibMediaRoot(r.library_id);
        if (root) {
          const p = path.join(root, 'originals', `${r.id}.${r.ext || b.ext}`);
          if (fs.existsSync(p)) {
            try { fs.unlinkSync(p); } catch {}
          }
        }
        touchedLibs.add(r.library_id);
      }
      const masterPath = b.hot_path || this.db.getBlobFilePath(b.sha256, b.ext);
      if (masterPath && fs.existsSync(masterPath)) {
        try { fs.unlinkSync(masterPath); } catch {}
      }
      this.db.markBlobHotState(b.sha256, false, '', nowMs);
      const sz = Number(b.size_bytes || 0);
      curHot = Math.max(0, curHot - sz);
      freedBytes += sz;
      evicted++;
    }

    for (const lid of touchedLibs) this.invalidateLibraryCatalog(lid);
    return {
      evicted,
      freed_bytes: freedBytes,
      hot_bytes_before: statsBefore.hot_bytes,
      hot_bytes_after: this.db.getHotCacheStats().hot_bytes,
    };
  }

  getCustomLibItems(libId, forceReload = false) {
    const lib = this.getLibrary(libId);
    if (!lib) return [];
    this.ingestCatalogJsonIfPresent(libId);
    const ver = this.libVersionCounter.get(libId) || 0;
    const cached = this.libCatalogCache.get(libId);
    if (!forceReload && cached && cached.version === ver) {
      return cached.items;
    }
    const rows = this.db.listLibraryItems(libId);
    const defaultScope = lib.kind === 'legacy_private' ? 'private_family' : 'sample';
    const items = rows.map((row) => {
      let hotPresent = true;
      let coldStatus = 'pending';
      if (row.sha256) {
        const b = this.db.getBlob(row.sha256);
        if (b) {
          hotPresent = Boolean(b.hot_present);
          coldStatus = b.cold_status || 'pending';
        }
      }
      return indexCatalogRow(
        { scope: defaultScope, ...row, hot_present: hotPresent, cold_status: coldStatus, media_origin: 'lib' },
        lib.owner_id,
        lib.id,
        lib.name,
        lib.tag_profile || defaultTagProfileForLib(lib)
      );
    });
    this.libCatalogCache.set(libId, { version: ver, items });
    return items;
  }

  invalidateLibraryCatalog(libId) {
    this.libVersionCounter.set(libId, (this.libVersionCounter.get(libId) || 0) + 1);
    this.libCatalogCache.delete(libId);
  }

  getUserLibraryPermission(auth, libId) {
    const lib = this.getLibrary(libId);
    if (!lib) return null;
    if (auth.role === 'staff') {
      return lib.id === LIB_LEGACY_SAMPLES ? 'read' : null;
    }
    if (lib.owner_id === auth.userId) return 'owner';
    // If owner switched shareable=false, shared recipients immediately lose access until re-enabled
    if (lib.shareable === false) return null;
    const share = lib.shares?.[auth.userId];
    if (!share) return null;
    return share.permission === 'write' ? 'write' : 'read';
  }

  canUserReadLibrary(auth, libId) {
    return this.getUserLibraryPermission(auth, libId) !== null;
  }

  canUserWriteLibrary(auth, libId) {
    const p = this.getUserLibraryPermission(auth, libId);
    return p === 'owner' || p === 'write';
  }

  isLibraryEnabledForUser(auth, libId) {
    if (auth.role === 'staff') return libId === LIB_LEGACY_SAMPLES;
    const user = this.getUser(auth.userId);
    if (!user) return false;
    const map = user.enabled_libraries || {};
    if (map[libId] !== undefined) return Boolean(map[libId]);
    if (libId === LIB_LEGACY_SAMPLES || libId === LIB_LEGACY_PRIVATE) return false;
    if (this.librariesData.libraries[libId]?.is_imagehost_lib) return false;
    return true;
  }

  findUserImageHostLibrary(userId) {
    const uid = String(userId || '').trim();
    if (!uid) return null;
    return (
      Object.values(this.librariesData.libraries).find(
        (l) => l.owner_id === uid && l.kind === 'custom' && l.is_imagehost_lib === true
      ) ||
      Object.values(this.librariesData.libraries).find(
        (l) => l.owner_id === uid && l.kind === 'custom' && l.name === '🌐 公共图床'
      ) ||
      null
    );
  }

  ensureUserImageHostLibrary(userId) {
    const user = this.getUser(userId);
    if (!user) return null;
    if (!user.enabled_libraries || typeof user.enabled_libraries !== 'object') {
      user.enabled_libraries = {};
    }

    let lib = this.findUserImageHostLibrary(user.id);
    if (lib) {
      if (!lib.is_imagehost_lib) {
        lib.is_imagehost_lib = true;
        this.saveLibraries();
      }
      this.ensureCustomLibDirs(lib.id);
      return lib;
    }

    // Auto-provision dedicated per-account "🌐 公共图床" library:
    // - Visible in that account's App Gallery for easy management
    // - WeChat floating search OFF (`enabled_libraries[libId] = false`)
    // - WeChat auto-suggest OFF (`auto_suggest_enabled = false`)
    // - AI auto-tagging OFF (`ai_auto_classify = false`, `tag_profile = 'manual_only'`)
    const libId = this.generateLibId();
    lib = {
      id: libId,
      name: '🌐 公共图床',
      kind: 'custom',
      is_imagehost_lib: true,
      owner_id: user.id,
      shareable: false,
      ai_auto_classify: false,
      tag_profile: 'manual_only',
      auto_suggest_enabled: false,
      deletable: true,
      shares: {},
      created_at: new Date().toISOString(),
    };
    this.librariesData.libraries[libId] = lib;
    this.ensureCustomLibDirs(libId);
    user.enabled_libraries[libId] = false;
    this.saveLibraries();
    this.saveUsers();
    return lib;
  }

  /**
   * Returns all valid writable library IDs currently selected as Upload Targets by this user.
   * Equal rights across ALL libraries (custom + legacy samples + legacy private)!
   * Completely independent from enabled_libraries (Search/Use repositories).
   */
  getUserUploadTargetLibIds(auth) {
    if (auth.role === 'staff') return [];
    const user = this.getUser(auth.userId);
    if (!user) return [];
    const raw = Array.isArray(user.upload_library_ids) ? user.upload_library_ids : [];
    const valid = [];
    for (const id of raw) {
      const lib = this.getLibrary(id);
      if (lib && this.canUserWriteLibrary(auth, id) && !valid.includes(id)) {
        valid.push(id);
      }
    }
    return valid;
  }

  listAccessibleLibraries(auth, legacyInfo = { sample: 0, private: 0, sampleCovers: [], privateCovers: [] }) {
    const out = [];
    const uploadSet = new Set(this.getUserUploadTargetLibIds(auth));

    for (const lib of Object.values(this.librariesData.libraries)) {
      const perm = this.getUserLibraryPermission(auth, lib.id);
      if (!perm) continue;

      const diskItems = this.getCustomLibItems(lib.id);
      let usedBytes = 0;
      for (const it of diskItems) usedBytes += Number(it.size_bytes || 0);

      let itemCount = diskItems.length;
      const coverUrls = [];
      for (const it of diskItems) {
        if (coverUrls.length >= 4) break;
        coverUrls.push(`/media/lib/${lib.id}/thumbs/${it.id}.jpg`);
      }

      if (lib.kind === 'legacy_sample') {
        itemCount += Number(legacyInfo.sample || 0);
        for (const u of legacyInfo.sampleCovers || []) {
          if (coverUrls.length >= 4) break;
          coverUrls.push(u);
        }
      } else if (lib.kind === 'legacy_private') {
        itemCount += Number(legacyInfo.private || 0);
        for (const u of legacyInfo.privateCovers || []) {
          if (coverUrls.length >= 4) break;
          coverUrls.push(u);
        }
      }

      const ownerUser = this.getUser(lib.owner_id);
      const sharesList = perm === 'owner'
        ? Object.values(lib.shares || {}).map((s) => ({
            user_id: s.user_id,
            email: this.getUser(s.user_id)?.email || s.email || '',
            display_name: this.getUser(s.user_id)?.display_name || s.user_id,
            permission: s.permission === 'write' ? 'write' : 'read',
            shared_at: s.shared_at || '',
          }))
        : [];

      // Equal rights: ANY library where user is owner or write collaborator can be an upload target!
      const canBeUploadTarget = perm === 'owner' || perm === 'write';
      out.push({
        id: lib.id,
        name: lib.name,
        kind: lib.kind,
        owner_id: lib.owner_id,
        owner_email: ownerUser?.email || (lib.owner_id === 'owner' ? '主管理员' : lib.owner_id),
        is_owner: perm === 'owner',
        permission: perm,
        enabled: this.isLibraryEnabledForUser(auth, lib.id),
        is_upload_target: canBeUploadTarget && uploadSet.has(lib.id),
        can_upload: canBeUploadTarget,
        ai_auto_classify: lib.ai_auto_classify !== false && lib.tag_profile !== 'manual_only',
        tag_profile: VALID_TAG_PROFILES.has(lib.tag_profile) ? lib.tag_profile : defaultTagProfileForLib(lib),
        auto_suggest_enabled: lib.auto_suggest_enabled !== undefined ? Boolean(lib.auto_suggest_enabled) : defaultAutoSuggestForLib(lib),
        item_count: itemCount,
        used_bytes: usedBytes,
        cover_urls: coverUrls,
        shareable: lib.shareable !== false,
        deletable: lib.kind === 'custom',
        shares: sharesList,
        created_at: lib.created_at || '',
      });
    }

    return out.sort((a, b) => {
      const rank = (x) => (x.kind === 'custom' && x.is_owner ? 0 : x.kind === 'custom' ? 1 : x.kind === 'legacy_sample' ? 2 : 3);
      return rank(a) - rank(b) || (b.created_at || '').localeCompare(a.created_at || '');
    });
  }

  createLibrary(auth, { name, enabled = true, isUploadTarget = false, shareable = true, aiAutoClassify = true, tagProfile, autoSuggestEnabled }) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法创建图片仓库' };
    }
    const cleanName = String(name || '').trim().slice(0, 40);
    if (!cleanName) {
      return { ok: false, status: 400, error: '请输入仓库名称' };
    }
    let resolvedProfile;
    let resolvedAi;
    if (tagProfile !== undefined) {
      const p = String(tagProfile || '').trim();
      if (!VALID_TAG_PROFILES.has(p)) {
        return { ok: false, status: 400, error: `无效的 tag_profile：${p}` };
      }
      resolvedProfile = p;
      resolvedAi = p !== 'manual_only';
    } else {
      resolvedAi = Boolean(aiAutoClassify);
      resolvedProfile = resolvedAi ? 'universal' : 'manual_only';
    }
    const resolvedAutoSuggest = autoSuggestEnabled !== undefined ? Boolean(autoSuggestEnabled) : true;

    const ownedCount = Object.values(this.librariesData.libraries).filter(
      (l) => l.owner_id === auth.userId && l.kind === 'custom'
    ).length;
    if (ownedCount >= 30) {
      return { ok: false, status: 400, error: '单个账号最多创建 30 个图片仓库' };
    }

    const libId = this.generateLibId();
    const lib = {
      id: libId,
      name: cleanName,
      kind: 'custom',
      owner_id: auth.userId,
      shareable: Boolean(shareable),
      shareable_user_set: true,
      ai_auto_classify: resolvedAi,
      tag_profile: resolvedProfile,
      auto_suggest_enabled: resolvedAutoSuggest,
      deletable: true,
      shares: {},
      created_at: new Date().toISOString(),
    };
    this.librariesData.libraries[libId] = lib;
    this.ensureCustomLibDirs(libId);
    this.saveLibraries();

    const user = this.getUser(auth.userId);
    if (user) {
      if (!user.enabled_libraries) user.enabled_libraries = {};
      user.enabled_libraries[libId] = Boolean(enabled);
      if (!Array.isArray(user.upload_library_ids)) user.upload_library_ids = [];
      if (isUploadTarget && !user.upload_library_ids.includes(libId)) {
        user.upload_library_ids.push(libId);
      }
      this.saveUsers();
    }
    return { ok: true, status: 201, library: lib };
  }

  /**
   * Independent per-library controls:
   *  - enabled (per-user Search/Use toggle — does NOT force upload target!)
   *  - is_upload_target (per-user multi-select Upload target toggle — does NOT force search enabled!)
   *  - shareable (owner toggle — default true; controls whether this library can be shared/accessed via shares)
   *  - ai_auto_classify (owner/write toggle — default true; controls whether new uploads enter AI tagging queue)
   *  - name (owner rename)
   */
  updateLibrary(auth, libId, { name, enabled, isUploadTarget, shareable, aiAutoClassify, tagProfile, autoSuggestEnabled }) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法修改仓库设置' };
    }
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    const perm = this.getUserLibraryPermission(auth, libId);
    if (!perm) return { ok: false, status: 403, error: '无权访问该图片仓库' };

    let libDirty = false;
    let userDirty = false;

    if (name !== undefined) {
      if (perm !== 'owner') return { ok: false, status: 403, error: '只有仓库所有者可以修改名称' };
      const cleanName = String(name).trim().slice(0, 40);
      if (!cleanName) return { ok: false, status: 400, error: '仓库名称不能为空' };
      lib.name = cleanName;
      libDirty = true;
      this.invalidateLibraryCatalog(libId);
    }

    if (shareable !== undefined) {
      if (perm !== 'owner') return { ok: false, status: 403, error: '只有仓库所有者可以设置是否允许分享' };
      lib.shareable = Boolean(shareable);
      lib.shareable_user_set = true;
      libDirty = true;
    }

    if (tagProfile !== undefined) {
      if (perm !== 'owner' && perm !== 'write') {
        return { ok: false, status: 403, error: '无权修改该仓库的 AI 打标模式' };
      }
      const p = String(tagProfile || '').trim();
      if (!VALID_TAG_PROFILES.has(p)) {
        return { ok: false, status: 400, error: `无效的 tag_profile：${p}` };
      }
      lib.tag_profile = p;
      lib.ai_auto_classify = p !== 'manual_only';
      libDirty = true;
      this.invalidateLibraryCatalog(libId);
    } else if (aiAutoClassify !== undefined) {
      if (perm !== 'owner' && perm !== 'write') {
        return { ok: false, status: 403, error: '无权修改该仓库的 AI 分类设置' };
      }
      lib.ai_auto_classify = Boolean(aiAutoClassify);
      if (!lib.ai_auto_classify) {
        lib.tag_profile = 'manual_only';
      } else if (lib.tag_profile === 'manual_only' || !VALID_TAG_PROFILES.has(lib.tag_profile)) {
        lib.tag_profile = lib.kind === 'legacy_sample' ? 'car_mod' : 'universal';
      }
      libDirty = true;
      this.invalidateLibraryCatalog(libId);
    }

    if (autoSuggestEnabled !== undefined) {
      if (perm !== 'owner' && perm !== 'write') {
        return { ok: false, status: 403, error: '无权修改该仓库的自动联想设置' };
      }
      lib.auto_suggest_enabled = Boolean(autoSuggestEnabled);
      libDirty = true;
    }

    const user = this.getUser(auth.userId);
    if (user) {
      if (!user.enabled_libraries) user.enabled_libraries = {};
      if (enabled !== undefined) {
        user.enabled_libraries[libId] = Boolean(enabled);
        userDirty = true;
      }
      if (isUploadTarget !== undefined) {
        if (!Array.isArray(user.upload_library_ids)) user.upload_library_ids = [];
        if (isUploadTarget) {
          if (perm !== 'owner' && perm !== 'write') {
            return { ok: false, status: 403, error: '无该仓库的写权限，不能勾选为上传目标' };
          }
          if (!user.upload_library_ids.includes(libId)) {
            user.upload_library_ids.push(libId);
          }
        } else {
          user.upload_library_ids = user.upload_library_ids.filter((id) => id !== libId);
        }
        userDirty = true;
      }
    }

    if (libDirty) this.saveLibraries();
    if (userDirty) this.saveUsers();
    return { ok: true, status: 200, library: lib };
  }

  deleteOrLeaveLibrary(auth, libId) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法删除仓库' };
    }
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    const perm = this.getUserLibraryPermission(auth, libId);
    if (!perm) return { ok: false, status: 403, error: '无权操作该图片仓库' };

    if (perm !== 'owner') {
      delete lib.shares[auth.userId];
      this.saveLibraries();
      const user = this.getUser(auth.userId);
      if (user) {
        delete user.enabled_libraries?.[libId];
        if (Array.isArray(user.upload_library_ids)) {
          user.upload_library_ids = user.upload_library_ids.filter((id) => id !== libId);
        }
        this.saveUsers();
      }
      return { ok: true, status: 200, action: 'left_shared' };
    }

    if (lib.kind !== 'custom') {
      return { ok: false, status: 400, error: '系统历史只读库不支持物理删除，请直接取消勾选「使用」即可隐藏' };
    }

    const removedItems = this.db.deleteAllLibraryItems(libId);
    const root = this.getCustomLibMediaRoot(libId);
    if (root && fs.existsSync(root)) {
      fs.rmSync(root, { recursive: true, force: true });
    }
    this.invalidateLibraryCatalog(libId);
    delete this.librariesData.libraries[libId];
    this.saveLibraries();

    for (const it of removedItems) {
      if (it.sha256) this.cleanupBlobIfUnreferenced(it.sha256);
    }

    for (const u of Object.values(this.usersData.users)) {
      if (u.enabled_libraries) delete u.enabled_libraries[libId];
      if (Array.isArray(u.upload_library_ids)) {
        u.upload_library_ids = u.upload_library_ids.filter((id) => id !== libId);
      }
    }
    this.recomputeUserUsedBytes(auth.userId);
    this.saveUsers();
    return { ok: true, status: 200, action: 'deleted' };
  }

  shareLibrary(auth, libId, { email, permission = 'read' }) {
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    if (lib.owner_id !== auth.userId || auth.role === 'staff') {
      return { ok: false, status: 403, error: '只有仓库所有者可以分享该仓库' };
    }
    if (lib.shareable === false) {
      return { ok: false, status: 403, error: '该仓库当前已关闭「允许分享」开关，请先打开后再分享' };
    }
    const targetUser = this.findUserByEmail(email);
    if (!targetUser) {
      return { ok: false, status: 404, error: '对方邮箱尚未注册账号，请先发邀请码让对方注册' };
    }
    if (targetUser.id === auth.userId) {
      return { ok: false, status: 400, error: '不能把仓库分享给自己' };
    }
    const perm = permission === 'write' ? 'write' : 'read';
    if (!lib.shares) lib.shares = {};
    lib.shares[targetUser.id] = {
      user_id: targetUser.id,
      email: targetUser.email,
      permission: perm,
      shared_at: new Date().toISOString(),
    };
    this.saveLibraries();

    if (!targetUser.enabled_libraries) targetUser.enabled_libraries = {};
    if (targetUser.enabled_libraries[libId] === undefined) {
      targetUser.enabled_libraries[libId] = true;
      this.saveUsers();
    }
    return { ok: true, status: 200, share: lib.shares[targetUser.id] };
  }

  revokeShare(auth, libId, targetUserId) {
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    if (lib.owner_id !== auth.userId || auth.role === 'staff') {
      return { ok: false, status: 403, error: '只有仓库所有者可以取消分享' };
    }
    if (lib.shares && lib.shares[targetUserId]) {
      delete lib.shares[targetUserId];
      this.saveLibraries();
      const targetUser = this.getUser(targetUserId);
      if (targetUser) {
        delete targetUser.enabled_libraries?.[libId];
        if (Array.isArray(targetUser.upload_library_ids)) {
          targetUser.upload_library_ids = targetUser.upload_library_ids.filter((id) => id !== libId);
        }
        this.saveUsers();
      }
      return { ok: true, status: 200 };
    }
    return { ok: false, status: 404, error: '未找到该分享记录' };
  }

  /**
   * Soft-deletes an item from a library into the 30-day Recycle Bin (一个月滞留期).
   * - Immediately disappears from search/folders/library counts.
   * - Can be restored cleanly within 30 days, or manually permanently deleted anytime.
   * - After 30 days, purgeExpiredTrash() physically deletes files from disk (or keeps legacy tombstone).
   */
  deleteItemFromLibrary(auth, libId, itemId, legacyItemMeta = null, nowMs = Date.now()) {
    const cleanItemId = String(itemId || '').trim().toLowerCase();
    if (!/^[0-9a-f]{16,64}$/.test(cleanItemId)) {
      return { ok: false, status: 400, error: '无效的文件 ID' };
    }
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    const perm = this.getUserLibraryPermission(auth, libId);
    if (perm !== 'owner' && perm !== 'write') {
      return { ok: false, status: 403, error: '无权删除该仓库中的图片（仅所有者或可写协作者可删除）' };
    }

    const deletedAtIso = new Date(nowMs).toISOString();
    const expiresAtMs = nowMs + this.trashRetentionMs;
    const expiresAtIso = new Date(expiresAtMs).toISOString();

    // First check if this item lives in SQLite for this library (works uniformly for ALL libraries!)
    this.ingestCatalogJsonIfPresent(libId);
    const removed = this.db.deleteLibraryItem(libId, cleanItemId);
    const root = this.getCustomLibMediaRoot(libId);
    if (removed) {
      this.invalidateLibraryCatalog(libId);

      const trashId = this.generateTrashId();
      const trashItemDir = path.join(this.trashFilesDir, trashId);
      fs.mkdirSync(trashItemDir, { recursive: true });

      const ext = removed.ext || 'jpg';
      const casSha = removed.sha256 && /^[0-9a-f]{64}$/.test(removed.sha256) ? removed.sha256 : '';
      const hasCasBlob = Boolean(casSha && this.db.getBlob(casSha));
      const origSrc = root ? path.join(root, 'originals', `${removed.id}.${ext}`) : '';
      const thumbSrc = root ? path.join(root, 'thumbs', `${removed.id}.jpg`) : '';
      const previewSrc = root ? path.join(root, 'previews', `${removed.id}.jpg`) : '';

      const origFilename = `orig.${ext}`;
      const thumbFilename = 'thumb.jpg';
      const previewFilename = 'preview.jpg';

      let hasMovedOrig = false;
      if (hasCasBlob) {
        // CAS blob remains deduplicated in blobs/; just unlink this library's hardlink!
        if (origSrc && fs.existsSync(origSrc)) {
          try { fs.unlinkSync(origSrc); } catch {}
        }
      } else if (origSrc && fs.existsSync(origSrc)) {
        hasMovedOrig = this.moveFileSafe(origSrc, path.join(trashItemDir, origFilename));
      }

      let hasMovedThumb = false;
      if (thumbSrc && fs.existsSync(thumbSrc)) {
        hasMovedThumb = this.moveFileSafe(thumbSrc, path.join(trashItemDir, thumbFilename));
      } else if (casSha) {
        const ht = this.db.getHotThumbPath(casSha);
        if (ht && fs.existsSync(ht)) {
          hasMovedThumb = this.linkOrCopySafe(ht, path.join(trashItemDir, thumbFilename));
        }
      }

      let hasMovedPreview = false;
      if (previewSrc && fs.existsSync(previewSrc)) {
        hasMovedPreview = this.moveFileSafe(previewSrc, path.join(trashItemDir, previewFilename));
      }

      this.trashData.items.unshift({
        trash_id: trashId,
        item_id: removed.id,
        cas_sha256: casSha,
        library_id: lib.id,
        library_name: lib.name,
        library_owner_id: lib.owner_id,
        deleted_by: auth.userId,
        is_legacy: false,
        legacy_scope: '',
        deleted_at: deletedAtIso,
        expires_at: expiresAtIso,
        expires_at_ms: expiresAtMs,
        orig_filename: hasMovedOrig ? origFilename : '',
        thumb_filename: hasMovedThumb ? thumbFilename : '',
        preview_filename: hasMovedPreview ? previewFilename : '',
        item: removed,
      });
      this.saveTrash();

      this.recomputeUserUsedBytes(lib.owner_id);
      this.saveUsers();
      return {
        ok: true,
        status: 200,
        mode: 'moved_to_trash',
        trash_id: trashId,
        retention_days: TRASH_RETENTION_DAYS,
        expires_at: expiresAtIso,
        size_bytes: Number(removed.size_bytes || 0),
      };
    }

    // Fallback for legacy base catalog items (read-only source disk untouched, tracked via legacyDeletedSet + 30d trash)
    if (lib.kind === 'legacy_sample' || lib.kind === 'legacy_private') {
      if (this.legacyDeletedSet.has(cleanItemId)) {
        return { ok: false, status: 404, error: '图片已删除或在回收站中' };
      }
      this.legacyDeletedSet.add(cleanItemId);
      this.saveLegacyDeleted();

      const trashId = this.generateTrashId();
      const snap = legacyItemMeta
        ? {
            id: cleanItemId,
            folder: legacyItemMeta.folder || '',
            orig_name: legacyItemMeta.orig_name || `${cleanItemId}.jpg`,
            summary: legacyItemMeta.summary || legacyItemMeta.folder || cleanItemId,
            ext: legacyItemMeta.ext || 'jpg',
            mime: legacyItemMeta.mime || 'image/jpeg',
            media_kind: legacyItemMeta.media_kind || 'image',
            size_bytes: Number(legacyItemMeta.size_bytes || 0),
          }
        : {
            id: cleanItemId,
            folder: '',
            orig_name: `${cleanItemId}.jpg`,
            summary: cleanItemId,
            ext: 'jpg',
            mime: 'image/jpeg',
            media_kind: 'image',
            size_bytes: 0,
          };

      this.trashData.items.unshift({
        trash_id: trashId,
        item_id: cleanItemId,
        library_id: lib.id,
        library_name: lib.name,
        library_owner_id: lib.owner_id,
        deleted_by: auth.userId,
        is_legacy: true,
        legacy_scope: lib.kind === 'legacy_private' ? 'private_family' : 'sample',
        deleted_at: deletedAtIso,
        expires_at: expiresAtIso,
        expires_at_ms: expiresAtMs,
        orig_filename: '',
        thumb_filename: '',
        item: snap,
      });
      this.saveTrash();
      return {
        ok: true,
        status: 200,
        mode: 'moved_to_trash',
        trash_id: trashId,
        retention_days: TRASH_RETENTION_DAYS,
        expires_at: expiresAtIso,
      };
    }

    return { ok: false, status: 404, error: '图片已不存在' };
  }

  canUserAccessTrashEntry(auth, entry) {
    if (!entry || auth.role === 'staff') return false;
    if (entry.library_owner_id === auth.userId || entry.deleted_by === auth.userId) return true;
    if (entry.library_id && this.canUserWriteLibrary(auth, entry.library_id)) return true;
    return false;
  }

  getTrashEntry(trashId) {
    const clean = String(trashId || '').trim();
    if (!SAFE_TRASH_ID_RE.test(clean)) return null;
    return this.trashData.items.find((t) => t.trash_id === clean) || null;
  }

  getTrashItemDir(trashId) {
    if (!SAFE_TRASH_ID_RE.test(String(trashId || ''))) return null;
    return path.join(this.trashFilesDir, trashId);
  }

  purgeExpiredTrash(nowMs = Date.now()) {
    const keep = [];
    let purgedCount = 0;
    const affectedOwners = new Set();
    const expiredShas = [];

    for (const entry of this.trashData.items) {
      const exp = Number(entry.expires_at_ms || Date.parse(entry.expires_at || '') || 0);
      if (exp > 0 && exp <= nowMs) {
        if (!entry.is_legacy) {
          const dir = this.getTrashItemDir(entry.trash_id);
          if (dir && fs.existsSync(dir)) {
            try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
          }
          const sha = entry.cas_sha256 || entry.item?.sha256 || '';
          if (sha) expiredShas.push(sha);
          if (entry.library_owner_id) affectedOwners.add(entry.library_owner_id);
        }
        purgedCount++;
      } else {
        keep.push(entry);
      }
    }

    if (purgedCount > 0) {
      this.trashData.items = keep;
      this.saveTrash();
      for (const sha of expiredShas) {
        this.cleanupBlobIfUnreferenced(sha);
      }
      for (const ownerId of affectedOwners) {
        this.recomputeUserUsedBytes(ownerId);
      }
      if (affectedOwners.size > 0) this.saveUsers();
    }
    return { purged_count: purgedCount };
  }

  listTrash(auth, nowMs = Date.now()) {
    this.purgeExpiredTrash(nowMs);
    const items = [];
    let totalBytes = 0;
    for (const entry of this.trashData.items) {
      if (!this.canUserAccessTrashEntry(auth, entry)) continue;
      const expMs = Number(entry.expires_at_ms || Date.parse(entry.expires_at || '') || (nowMs + this.trashRetentionMs));
      const msLeft = Math.max(0, expMs - nowMs);
      const daysLeft = Math.max(1, Math.ceil(msLeft / (24 * 60 * 60 * 1000)));
      const sz = Number(entry.item?.size_bytes || 0);
      totalBytes += sz;
      items.push({
        trash_id: entry.trash_id,
        item_id: entry.item_id,
        library_id: entry.library_id,
        library_name: entry.library_name || '已删仓库',
        orig_name: entry.item?.orig_name || `${entry.item_id}.${entry.item?.ext || 'jpg'}`,
        folder: entry.item?.folder || '',
        summary: entry.item?.summary || '',
        media_kind: entry.item?.media_kind || 'image',
        ext: entry.item?.ext || 'jpg',
        size_bytes: sz,
        is_legacy: Boolean(entry.is_legacy),
        deleted_at: entry.deleted_at || '',
        expires_at: entry.expires_at || '',
        days_left: daysLeft,
        thumb_url: `/api/trash/${entry.trash_id}/thumb`,
        orig_url: `/api/trash/${entry.trash_id}/original`,
      });
    }
    return {
      retention_days: TRASH_RETENTION_DAYS,
      total: items.length,
      total_bytes: totalBytes,
      items,
    };
  }

  getTrashCountForUser(auth, nowMs = Date.now()) {
    this.purgeExpiredTrash(nowMs);
    let count = 0;
    for (const entry of this.trashData.items) {
      if (this.canUserAccessTrashEntry(auth, entry)) count++;
    }
    return count;
  }

  restoreTrashItem(auth, trashId, nowMs = Date.now()) {
    this.purgeExpiredTrash(nowMs);
    const clean = String(trashId || '').trim();
    const idx = this.trashData.items.findIndex((t) => t.trash_id === clean);
    if (idx < 0) return { ok: false, status: 404, error: '回收站中未找到该项目（可能已过期或已清理）' };
    const entry = this.trashData.items[idx];
    if (!this.canUserAccessTrashEntry(auth, entry)) {
      return { ok: false, status: 403, error: '无权恢复该回收站项目' };
    }

    if (entry.is_legacy) {
      this.legacyDeletedSet.delete(String(entry.item_id).toLowerCase());
      this.saveLegacyDeleted();
      this.trashData.items.splice(idx, 1);
      this.saveTrash();
      return {
        ok: true,
        status: 200,
        restored_library_id: entry.library_id,
        restored_library_name: entry.library_name,
      };
    }

    // Resolve destination library (original library if still exists & writable; else owner's first custom library)
    let targetLib = this.getLibrary(entry.library_id);
    if (!targetLib || !this.canUserWriteLibrary(auth, targetLib.id)) {
      targetLib = Object.values(this.librariesData.libraries).find(
        (l) => l.owner_id === auth.userId && l.kind === 'custom'
      ) || null;
      if (!targetLib) {
        const created = this.createLibrary(auth, { name: '恢复的图库', enabled: true, isUploadTarget: false });
        if (!created.ok) return { ok: false, status: 500, error: '无法创建用于恢复的目标仓库' };
        targetLib = created.library;
      }
    }

    const libDir = this.ensureCustomLibDirs(targetLib.id);
    const trashDir = this.getTrashItemDir(entry.trash_id);
    const row = { ...(entry.item || {}) };
    const ext = row.ext || 'jpg';
    const casSha = String(entry.cas_sha256 || row.sha256 || '').toLowerCase();

    if (casSha) {
      const blob = this.db.getBlob(casSha);
      const bp = blob?.hot_path || this.db.getBlobFilePath(casSha, ext);
      if (blob?.hot_present && bp && fs.existsSync(bp)) {
        this.linkBlobToLibrary(targetLib.id, row.id, ext, bp);
      }
    }
    if (trashDir && entry.orig_filename) {
      const srcOrig = path.join(trashDir, entry.orig_filename);
      const dstOrig = path.join(libDir, 'originals', `${row.id}.${ext}`);
      if (fs.existsSync(srcOrig)) {
        if (!fs.existsSync(dstOrig)) {
          this.moveFileSafe(srcOrig, dstOrig);
        } else {
          try { fs.unlinkSync(srcOrig); } catch {}
        }
      }
    }
    if (trashDir && entry.thumb_filename) {
      const srcThumb = path.join(trashDir, entry.thumb_filename);
      const dstThumb = path.join(libDir, 'thumbs', `${row.id}.jpg`);
      if (fs.existsSync(srcThumb)) {
        if (!fs.existsSync(dstThumb)) {
          this.moveFileSafe(srcThumb, dstThumb);
        } else {
          try { fs.unlinkSync(srcThumb); } catch {}
        }
      }
    }
    if (trashDir && entry.preview_filename) {
      const srcPrev = path.join(trashDir, entry.preview_filename);
      const dstPrev = path.join(libDir, 'previews', `${row.id}.jpg`);
      if (fs.existsSync(srcPrev)) {
        if (!fs.existsSync(dstPrev)) {
          this.moveFileSafe(srcPrev, dstPrev);
        } else {
          try { fs.unlinkSync(srcPrev); } catch {}
        }
      }
    }
    if (trashDir && fs.existsSync(trashDir)) {
      try { fs.rmSync(trashDir, { recursive: true, force: true }); } catch {}
    }

    const existsAlready = this.db.findLibraryItemByShaOrId(targetLib.id, row.sha256, row.id);
    if (!existsAlready) {
      this.db.upsertLibraryItem(targetLib.id, row);
      this.invalidateLibraryCatalog(targetLib.id);
    }

    this.trashData.items.splice(idx, 1);
    this.saveTrash();
    this.recomputeUserUsedBytes(targetLib.owner_id);
    this.saveUsers();
    return {
      ok: true,
      status: 200,
      restored_library_id: targetLib.id,
      restored_library_name: targetLib.name,
    };
  }

  permanentlyDeleteTrashItem(auth, trashId, nowMs = Date.now()) {
    this.purgeExpiredTrash(nowMs);
    const clean = String(trashId || '').trim();
    const idx = this.trashData.items.findIndex((t) => t.trash_id === clean);
    if (idx < 0) return { ok: false, status: 404, error: '回收站中未找到该项目' };
    const entry = this.trashData.items[idx];
    if (!this.canUserAccessTrashEntry(auth, entry)) {
      return { ok: false, status: 403, error: '无权彻底删除该回收站项目' };
    }

    if (!entry.is_legacy) {
      const trashDir = this.getTrashItemDir(entry.trash_id);
      if (trashDir && fs.existsSync(trashDir)) {
        try { fs.rmSync(trashDir, { recursive: true, force: true }); } catch {}
      }
    }
    const freedBytes = Number(entry.item?.size_bytes || 0);
    const casSha = entry.cas_sha256 || entry.item?.sha256 || '';
    this.trashData.items.splice(idx, 1);
    this.saveTrash();
    if (!entry.is_legacy && casSha) {
      this.cleanupBlobIfUnreferenced(casSha);
    }
    if (entry.library_owner_id) {
      this.recomputeUserUsedBytes(entry.library_owner_id);
      this.saveUsers();
    }
    return { ok: true, status: 200, freed_bytes: freedBytes };
  }

  emptyTrash(auth, nowMs = Date.now()) {
    this.purgeExpiredTrash(nowMs);
    let purged = 0;
    let freedBytes = 0;
    const keep = [];
    const affectedOwners = new Set();
    const deletedShas = [];

    for (const entry of this.trashData.items) {
      if (this.canUserAccessTrashEntry(auth, entry)) {
        if (!entry.is_legacy) {
          const trashDir = this.getTrashItemDir(entry.trash_id);
          if (trashDir && fs.existsSync(trashDir)) {
            try { fs.rmSync(trashDir, { recursive: true, force: true }); } catch {}
          }
          const sha = entry.cas_sha256 || entry.item?.sha256 || '';
          if (sha) deletedShas.push(sha);
          if (entry.library_owner_id) affectedOwners.add(entry.library_owner_id);
        }
        freedBytes += Number(entry.item?.size_bytes || 0);
        purged++;
      } else {
        keep.push(entry);
      }
    }

    if (purged > 0) {
      this.trashData.items = keep;
      this.saveTrash();
      for (const sha of deletedShas) {
        this.cleanupBlobIfUnreferenced(sha);
      }
      for (const ownerId of affectedOwners) {
        this.recomputeUserUsedBytes(ownerId);
      }
      if (affectedOwners.size > 0) this.saveUsers();
    }
    return { ok: true, status: 200, purged, freed_bytes: freedBytes };
  }

  recomputeUserUsedBytes(ownerId) {
    const u = this.getUser(ownerId);
    if (!u) return 0;
    const total = this.getUserUsedBytes(ownerId);
    u.used_bytes = total;
    return total;
  }

  getUserUsedBytes(userId) {
    // CAS deduplicated quota accounting per owner: identical SHA-256 across libraries counts once!
    const seenSha = new Set();
    let total = 0;
    for (const lib of Object.values(this.librariesData.libraries)) {
      if (lib.owner_id === userId) {
        const items = this.getCustomLibItems(lib.id);
        for (const it of items) {
          const sha = String(it.sha256 || '').toLowerCase();
          if (sha) {
            if (seenSha.has(sha)) continue;
            seenSha.add(sha);
          }
          total += Number(it.size_bytes || 0);
        }
      }
    }
    for (const entry of this.trashData.items) {
      if (!entry.is_legacy && entry.library_owner_id === userId) {
        const sha = String(entry.cas_sha256 || entry.item?.sha256 || '').toLowerCase();
        if (sha) {
          if (seenSha.has(sha)) continue;
          seenSha.add(sha);
        }
        total += Number(entry.item?.size_bytes || 0);
      }
    }
    return total;
  }

  getUserQuotaBytes(userId) {
    const u = this.getUser(userId);
    if (!u) return DEFAULT_USER_QUOTA_BYTES;
    return Number(u.quota_max_bytes || (u.role === 'owner' ? DEFAULT_OWNER_QUOTA_BYTES : DEFAULT_USER_QUOTA_BYTES));
  }

  /**
   * Resolves 1..N writable target libraries for multi-target upload or copy/move.
   * Equal rights: ALL libraries where user has owner/write permission are accepted!
   */
  resolveWritableTargetLibs(auth, requestedIds = []) {
    const cleanReq = (requestedIds || []).map((s) => String(s || '').trim()).filter(Boolean);
    const ids = cleanReq.length > 0 ? cleanReq : this.getUserUploadTargetLibIds(auth);
    const libs = [];
    for (const id of ids) {
      const lib = this.getLibrary(id);
      if (lib && this.canUserWriteLibrary(auth, id) && !libs.some((x) => x.id === id)) {
        libs.push(lib);
      }
    }
    return libs;
  }

  linkOrCopySafe(srcPath, dstPath) {
    if (!srcPath || !fs.existsSync(srcPath)) return false;
    if (fs.existsSync(dstPath)) return true;
    fs.mkdirSync(path.dirname(dstPath), { recursive: true });
    try {
      fs.linkSync(srcPath, dstPath);
    } catch {
      fs.copyFileSync(srcPath, dstPath);
    }
    return true;
  }

  /**
   * Lossless cross-library Copy or Move (works uniformly across ALL libraries:
   * custom <-> custom, legacy <-> custom, legacy <-> legacy!).
   */
  transferItems(auth, { action = 'copy', items = [], targetLibraryIds = [], legacyLookup = null }) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法复制或迁移图片' };
    }
    const cleanAction = action === 'move' ? 'move' : 'copy';
    const targetLibs = this.resolveWritableTargetLibs(auth, targetLibraryIds);
    if (targetLibs.length === 0) {
      return { ok: false, status: 400, error: '请至少选择 1 个可写的目标图库' };
    }

    let transferred = 0;
    let skipped = 0;
    let failed = 0;
    const errors = [];
    const affectedOwners = new Set();

    for (const entry of items.slice(0, 100)) {
      const srcLibId = String(entry?.library_id || '').trim();
      const itemId = String(entry?.item_id || '').trim().toLowerCase();
      if (!srcLibId || !/^[0-9a-f]{16,64}$/.test(itemId)) {
        failed++;
        errors.push('无效的项目 ID');
        continue;
      }
      const srcLib = this.getLibrary(srcLibId);
      if (!srcLib) {
        failed++;
        errors.push('源图库不存在');
        continue;
      }
      const srcPerm = this.getUserLibraryPermission(auth, srcLibId);
      if (!srcPerm) {
        failed++;
        errors.push(`无权访问源图库「${srcLib.name}」`);
        continue;
      }
      if (cleanAction === 'move' && srcPerm !== 'owner' && srcPerm !== 'write') {
        failed++;
        errors.push(`源图库「${srcLib.name}」为只读权限，仅支持复制不支持迁移`);
        continue;
      }

      // Exclude self-target safely
      const destLibs = targetLibs.filter((l) => l.id !== srcLibId);
      if (destLibs.length === 0) {
        skipped++;
        continue;
      }

      // Resolve source file & metadata: check SQLite library_items first, then legacy base catalog
      let srcOrigPath = '';
      let srcThumbPath = '';
      let srcPreviewPath = '';
      let srcRow = null;
      let isLegacyBase = false;
      let isColdOnly = false;

      this.ingestCatalogJsonIfPresent(srcLibId);
      const found = this.db.getLibraryItem(srcLibId, itemId);
      const srcRoot = this.getCustomLibMediaRoot(srcLibId);
      if (found) {
        srcRow = found;
        const origRes = this.resolveOriginalAsset(srcLibId, found.id);
        if (origRes.status === 'hot') {
          srcOrigPath = origRes.filePath;
        } else if (origRes.status === 'cold') {
          isColdOnly = true; // Cold-archived CAS blob can STILL be copied/moved with 0 bytes downloaded!
        }
        const thRes = this.resolveThumbFile(srcLibId, found.id);
        if (thRes) srcThumbPath = thRes.filePath;
        const pvRes = this.resolvePreviewFile(srcLibId, found.id);
        if (pvRes) srcPreviewPath = pvRes.filePath;
      }

      if (!srcRow && (srcLib.kind === 'legacy_sample' || srcLib.kind === 'legacy_private') && typeof legacyLookup === 'function') {
        const leg = legacyLookup(srcLibId, itemId);
        if (leg && leg.origPath && fs.existsSync(leg.origPath)) {
          isLegacyBase = true;
          srcOrigPath = leg.origPath;
          srcThumbPath = leg.thumbPath && fs.existsSync(leg.thumbPath) ? leg.thumbPath : '';
          const st = fs.statSync(srcOrigPath);
          const legSha = sha256FileSync(srcOrigPath);
          const meta = leg.meta || {};
          // Ingest copy into CAS blob cleanly (source read-only legacy file stays untouched!)
          const casPath = this.db.getBlobFilePath(legSha, 'jpg');
          if (casPath) {
            this.linkOrCopySafe(srcOrigPath, casPath);
            this.db.upsertBlob({
              sha256: legSha,
              ext: 'jpg',
              mime: 'image/jpeg',
              media_kind: 'image',
              size_bytes: st.size,
              hot_present: 1,
              hot_path: casPath,
            });
            srcOrigPath = casPath;
          }
          srcRow = {
            id: itemId,
            sha256: legSha,
            scope: meta.scope || (srcLib.kind === 'legacy_private' ? 'private_family' : 'sample'),
            pool: meta.pool || 'legacy_copy',
            folder: meta.folder || '未分类',
            orig_name: meta.orig_name || `${itemId}.jpg`,
            ext: 'jpg',
            mime: 'image/jpeg',
            media_kind: 'image',
            size_bytes: st.size,
            duration_ms: 0,
            w: Number(meta.w || 0),
            h: Number(meta.h || 0),
            cap: meta.cap || new Date().toISOString().slice(0, 10),
            brand: meta.brand || '',
            model: meta.model || '',
            year: meta.year || '',
            kit: meta.kit || '',
            parts: Array.isArray(meta.parts) ? meta.parts : [],
            color: meta.color || '',
            standalone: Boolean(meta.standalone),
            summary: meta.summary || '',
            aliases: Array.isArray(meta.aliases) ? meta.aliases : [],
            has_thumb: Boolean(srcThumbPath),
            has_preview: false,
            tag_status: 'done',
          };
        }
      }

      if (!srcRow || (!isColdOnly && (!srcOrigPath || !fs.existsSync(srcOrigPath)))) {
        failed++;
        errors.push('源文件不存在或已被删除');
        continue;
      }

      let copiedAny = false;
      for (const dstLib of destLibs) {
        const dstDir = this.ensureCustomLibDirs(dstLib.id);
        const ext = srcRow.ext || 'jpg';
        if (!isColdOnly && srcOrigPath && fs.existsSync(srcOrigPath)) {
          this.linkBlobToLibrary(dstLib.id, srcRow.id, ext, srcOrigPath);
        }
        let hasThumb = false;
        if (srcThumbPath && fs.existsSync(srcThumbPath)) {
          hasThumb = this.linkOrCopySafe(srcThumbPath, path.join(dstDir, 'thumbs', `${srcRow.id}.jpg`));
        }
        let hasPreview = false;
        if (srcPreviewPath && fs.existsSync(srcPreviewPath)) {
          hasPreview = this.linkOrCopySafe(srcPreviewPath, path.join(dstDir, 'previews', `${srcRow.id}.jpg`));
        }

        const dup = this.db.findLibraryItemByShaOrId(dstLib.id, srcRow.sha256, srcRow.id);
        if (!dup) {
          const nowIso = new Date().toISOString();
          const clonedRow = {
            ...srcRow,
            scope: dstLib.kind === 'legacy_private' ? 'private_family' : 'sample',
            has_thumb: hasThumb || Boolean(srcRow.has_thumb),
            has_preview: hasPreview || Boolean(srcRow.has_preview),
            transferred_from: srcLibId,
            transferred_by: auth.userId,
            transferred_at: nowIso,
            uploaded_at: nowIso,
            uploaded_at_ms: Date.now(),
          };
          this.db.upsertLibraryItem(dstLib.id, clonedRow);
          this.invalidateLibraryCatalog(dstLib.id);
          affectedOwners.add(dstLib.owner_id);
        }
        copiedAny = true;
      }

      if (copiedAny) {
        transferred++;
        if (cleanAction === 'move') {
          if (isLegacyBase) {
            this.legacyDeletedSet.add(itemId);
            this.saveLegacyDeleted();
          } else {
            const rmRow = this.db.deleteLibraryItem(srcLibId, itemId);
            if (rmRow) {
              this.invalidateLibraryCatalog(srcLibId);
              if (srcRoot) {
                for (const p of [
                  path.join(srcRoot, 'originals', `${rmRow.id}.${rmRow.ext || 'jpg'}`),
                  path.join(srcRoot, 'thumbs', `${rmRow.id}.jpg`),
                  path.join(srcRoot, 'previews', `${rmRow.id}.jpg`),
                ]) {
                  if (fs.existsSync(p)) {
                    try { fs.unlinkSync(p); } catch {}
                  }
                }
              }
              affectedOwners.add(srcLib.owner_id);
            }
          }
        }
      }
    }

    for (const ownerId of affectedOwners) {
      this.recomputeUserUsedBytes(ownerId);
    }
    if (affectedOwners.size > 0) this.saveUsers();

    return {
      ok: transferred > 0 || (skipped > 0 && failed === 0),
      status: transferred > 0 || failed === 0 ? 200 : 400,
      action: cleanAction,
      transferred,
      skipped,
      failed,
      target_library_names: targetLibs.map((l) => l.name),
      error: errors[0] || '',
    };
  }

  /**
   * For multi-target upload deduplication:
   * A hash is treated as already synced ONLY when it already exists in ALL target libraries!
   * (If a hash is in lib A but not yet in newly checked lib B, uploading populates lib B without re-adding to lib A.)
   */
  checkExistingHashesAcrossLibs(libIds, hashes) {
    if (!libIds.length || !hashes.length) return [];
    const perLibSets = libIds.map((libId) => {
      const items = this.getCustomLibItems(libId);
      const set = new Set();
      for (const it of items) {
        if (it.sha256) set.add(String(it.sha256).toLowerCase());
        if (it.id) set.add(String(it.id).toLowerCase());
      }
      return set;
    });
    const existing = [];
    for (const raw of hashes) {
      const h = String(raw || '').trim().toLowerCase();
      if (!/^[0-9a-f]{16,64}$/.test(h)) continue;
      const prefix = h.slice(0, 16);
      if (perLibSets.every((s) => s.has(h) || s.has(prefix))) {
        existing.push(h);
      }
    }
    return existing;
  }

  upsertUploadedAsset(lib, uploaderUserId, assetMeta) {
    this.ensureCustomLibDirs(lib.id);
    this.ingestCatalogJsonIfPresent(lib.id);

    const existing = this.db.findLibraryItemByShaOrId(lib.id, assetMeta.sha256, assetMeta.id);
    if (existing) {
      return {
        deduplicated: true,
        item: indexCatalogRow({ ...existing, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name),
      };
    }

    // Smart near-duplicate dedup & lossless upgrade (guards against Android EXIF GPS redaction drift & cloud thumbnails)
    const nearDup = this.db.findNearDuplicateLibraryItem(lib.id, {
      origName: assetMeta.orig_name,
      takenAtMs: assetMeta.taken_at_ms,
      dhash: assetMeta.dhash,
      sizeBytes: assetMeta.size_bytes,
      mediaKind: assetMeta.media_kind,
    });
    if (nearDup) {
      const newSize = Number(assetMeta.size_bytes || 0);
      const oldSize = Number(nearDup.size_bytes || 0);
      const newSha = String(assetMeta.sha256 || '').toLowerCase();
      if (newSize > oldSize * 1.15 && /^[0-9a-f]{64}$/.test(newSha)) {
        const upgradedRow = {
          ...nearDup,
          sha256: newSha,
          ext: assetMeta.ext || nearDup.ext,
          mime: assetMeta.mime || nearDup.mime,
          size_bytes: newSize,
          w: Number(assetMeta.w || nearDup.w || 0),
          h: Number(assetMeta.h || nearDup.h || 0),
          dhash: assetMeta.dhash || nearDup.dhash || '',
        };
        this.db.upsertLibraryItem(lib.id, upgradedRow);
        const blobPath = this.db.getBlobFilePath(newSha, upgradedRow.ext);
        if (blobPath && fs.existsSync(blobPath)) {
          this.linkBlobToLibrary(lib.id, nearDup.id, upgradedRow.ext, blobPath);
        }
        this.invalidateLibraryCatalog(lib.id);
        this.recomputeUserUsedBytes(lib.owner_id);
        this.saveUsers();
        return {
          deduplicated: true,
          upgraded: true,
          item: indexCatalogRow({ ...upgradedRow, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name),
        };
      }
      return {
        deduplicated: true,
        upgraded: false,
        item: indexCatalogRow({ ...nearDup, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name),
      };
    }

    const isVideo = assetMeta.media_kind === 'video';
    const wantAi = !isVideo && lib.ai_auto_classify !== false && lib.tag_profile !== 'manual_only';
    const nowMs = Date.now();
    const nowIso = new Date(nowMs).toISOString();
    const takenAtMs = Number(assetMeta.taken_at_ms || 0) > 946684800000
      ? Number(assetMeta.taken_at_ms)
      : nowMs;

    const row = {
      id: assetMeta.id,
      sha256: String(assetMeta.sha256 || '').toLowerCase(),
      scope: lib.kind === 'legacy_private' ? 'private_family' : (assetMeta.scope || 'sample'),
      pool: 'user_upload',
      folder: assetMeta.folder || '未分类',
      orig_name: assetMeta.orig_name || `${assetMeta.id}.${assetMeta.ext}`,
      ext: assetMeta.ext,
      mime: assetMeta.mime,
      media_kind: assetMeta.media_kind,
      size_bytes: Number(assetMeta.size_bytes || 0),
      duration_ms: Number(assetMeta.duration_ms || 0),
      w: Number(assetMeta.w || 0),
      h: Number(assetMeta.h || 0),
      cap: assetMeta.cap || new Date(takenAtMs).toISOString().slice(0, 10),
      taken_at_ms: takenAtMs,
      uploaded_at_ms: nowMs,
      uploaded_at: nowIso,
      uploaded_by: uploaderUserId,
      brand: '',
      model: '',
      year: '',
      kit: '',
      parts: [],
      color: '',
      standalone: false,
      summary: assetMeta.summary || `${assetMeta.folder || '本地同步'} · ${assetMeta.orig_name || assetMeta.id}`,
      aliases: assetMeta.aliases || [],
      user_tags: [],
      blocked_tags: [],
      dhash: assetMeta.dhash || '',
      has_thumb: Boolean(assetMeta.has_thumb),
      has_preview: Boolean(assetMeta.has_preview),
      starred: false,
      send_count: 0,
      last_sent_at_ms: 0,
      // V3 T3: Videos NEVER auto-tag (manual tagging only!); images/GIFs follow library ai_auto_classify
      tag_status: isVideo ? 'manual' : (wantAi ? 'pending' : 'disabled'),
    };

    this.db.upsertLibraryItem(lib.id, row);
    this.invalidateLibraryCatalog(lib.id);
    this.recomputeUserUsedBytes(lib.owner_id);
    this.saveUsers();

    // Only enqueue images/GIFs when library has ai_auto_classify enabled (videos strictly skipped per T3!)
    if (wantAi) {
      try {
        const queueEntry = JSON.stringify({
          library_id: lib.id,
          owner_id: lib.owner_id,
          user_id: uploaderUserId,
          id: row.id,
          ext: row.ext,
          mime: row.mime,
          media_kind: row.media_kind,
          folder: row.folder,
          orig_name: row.orig_name,
          queued_at: row.uploaded_at,
        });
        fs.appendFileSync(this.taggingQueueFile, `${queueEntry}\n`, 'utf8');
      } catch (err) {
        console.warn('[users_store] failed to append tagging queue:', err.message);
      }
    }

    return {
      deduplicated: false,
      item: indexCatalogRow(
        { ...row, media_origin: 'lib' },
        lib.owner_id,
        lib.id,
        lib.name,
        lib.tag_profile || defaultTagProfileForLib(lib)
      ),
    };
  }

  markAssetHasThumb(libId, assetId) {
    const ok = this.db.markItemMediaFlag(libId, assetId, { hasThumb: true });
    if (ok) this.invalidateLibraryCatalog(libId);
    return ok;
  }

  markAssetHasPreview(libId, assetId) {
    const ok = this.db.markItemMediaFlag(libId, assetId, { hasPreview: true });
    if (ok) this.invalidateLibraryCatalog(libId);
    return ok;
  }

  // ==================== Pluggable Async AI Tagging Queue (SQLite-backed, Videos Strictly Manual) ====================

  getTaggingStats(nowMs = Date.now()) {
    return this.db.getTaggingStats(this.librariesData.libraries || {}, this.tagLeaseMs, nowMs);
  }

  claimPendingTaggingItems(limit = 10, workerId = 'worker', opts = {}) {
    const nowMs = Number(opts.nowMs || Date.now());
    const { touchedLibs, claimed } = this.db.claimPendingTaggingItems(
      this.librariesData.libraries || {},
      limit,
      workerId,
      this.tagLeaseMs,
      nowMs
    );
    for (const lid of touchedLibs) this.invalidateLibraryCatalog(lid);
    return claimed;
  }

  applyTaggingResults(results = [], defaultModel = '') {
    if (!Array.isArray(results) || results.length === 0) {
      return { applied: 0, failed: 0, missing: 0 };
    }
    const cleanField = (v, maxLen = 40) => {
      const s = String(v || '').trim().slice(0, maxLen);
      if (!s || /^(未知|无|none|null|n\/a|unknown)$/i.test(s)) return '';
      return s;
    };
    const normConf = (v) => {
      if (typeof v === 'number' && Number.isFinite(v)) return Math.max(0, Math.min(1, v));
      const s = String(v || '').toLowerCase().trim();
      if (s === 'high') return 0.92;
      if (s === 'medium') return 0.72;
      if (s === 'low') return 0.45;
      return 0.75;
    };
    const catAliasesMap = {
      car_mod_sample: ['汽车改装', '改装样品'],
      meme_or_sticker: ['表情包', '梗图', '斗图'],
      anime_or_illustration: ['二次元', '动漫', '插画'],
      product_or_part: ['配件', '零件', '实物'],
      chat_screenshot: ['截图', '聊天记录'],
      document_or_receipt: ['文档', '单据', '截图'],
      portrait_or_life: ['人像', '生活照'],
      scene_or_pet: ['风景', '日常'],
    };

    const nowIso = new Date().toISOString();
    let applied = 0;
    let failed = 0;
    let missing = 0;
    const finalizedKeys = new Set();
    const touchedLibs = new Set();

    for (const r of results) {
      if (!r || !r.library_id || !r.id) continue;
      const libId = String(r.library_id).trim();
      const row = this.db.getLibraryItem(libId, String(r.id).trim());
      if (!row) {
        missing++;
        continue;
      }

      const st = String(r.status || 'done').toLowerCase();
      if (st === 'failed' || st === 'error') {
        const attempts = Number(row.tag_attempts || 1);
        row.tag_status = attempts >= 3 ? 'failed' : 'pending';
        row.tag_error = String(r.error || 'tagging failed').slice(0, 200);
        row.tag_claimed_at = '';
        this.db.upsertLibraryItem(libId, row);
        touchedLibs.add(libId);
        if (row.tag_status === 'failed') finalizedKeys.add(`${libId}|${row.id}`);
        failed++;
        continue;
      }

      const cat = String(r.category || r.media_category || 'other').trim().slice(0, 40);
      const brand = cleanField(r.brand, 32);
      const model = cleanField(r.model, 40);
      const year = cleanField(r.year || r.generation_or_year, 24);
      const kit = cleanField(r.kit || r.kit_or_style, 40);
      const color = cleanField(r.color, 24);
      const rawParts = Array.isArray(r.parts)
        ? r.parts
        : Array.isArray(r.part_or_view)
          ? r.part_or_view
          : Array.isArray(r.scene_tags)
            ? r.scene_tags
            : [];
      const parts = [...new Set(rawParts.map((x) => cleanField(x, 28)).filter(Boolean))].slice(0, 12);
      const ocrText = String(r.ocr_text || '').trim().replace(/\s+/g, ' ').slice(0, 240);
      const summary = String(r.summary || r.summary_zh || '').trim().slice(0, 180);

      const rawAliases = [
        ...(Array.isArray(r.aliases) ? r.aliases : []),
        ...(Array.isArray(r.search_aliases) ? r.search_aliases : []),
        ...(catAliasesMap[cat] || []),
        ...parts,
      ];
      if (ocrText) {
        rawAliases.push(ocrText);
        for (const seg of ocrText.split(/[，。！？、,.;:!?/|\\()\s]+/)) {
          const s = seg.trim();
          if (s.length >= 2) rawAliases.push(s);
        }
      }
      const preservedUserTags = Array.isArray(row.user_tags) ? [...row.user_tags] : [];
      const preservedBlockedTags = Array.isArray(row.blocked_tags) ? [...row.blocked_tags] : [];
      const blockedSet = new Set(
        preservedBlockedTags
          .flatMap((t) => [String(t).trim().toLowerCase(), normalizeText(t).replace(/\s+/g, '')])
          .filter(Boolean)
      );
      const isBlockedVal = (x) => {
        const low = String(x || '').trim().toLowerCase();
        const norm = normalizeText(x).replace(/\s+/g, '');
        return blockedSet.has(low) || (norm && blockedSet.has(norm));
      };
      const aliases = [...new Set(rawAliases.map((x) => String(x || '').trim().slice(0, 48)).filter(Boolean))]
        .filter((x) => !isBlockedVal(x))
        .slice(0, 36);

      row.cat = cat;
      row.brand = brand;
      row.model = model;
      row.year = year;
      row.kit = kit;
      row.parts = parts.filter((x) => !isBlockedVal(x));
      row.color = color;
      row.standalone = Boolean(r.standalone ?? r.is_standalone_part);
      if (summary) row.summary = summary;
      if (ocrText) row.ocr_text = ocrText;
      row.aliases = aliases;
      // V3 T2 invariant: AI re-tagging NEVER overwrites manual user_tags or blocked_tags!
      row.user_tags = preservedUserTags;
      row.blocked_tags = preservedBlockedTags;
      row.conf = normConf(r.conf ?? r.confidence);
      row.tag_status = 'done';
      row.tagged_at = nowIso;
      row.tag_model = String(r.model_name || defaultModel || '').slice(0, 64);
      row.tag_claimed_at = '';
      row.tag_error = '';
      this.db.upsertLibraryItem(libId, row);
      touchedLibs.add(libId);
      finalizedKeys.add(`${libId}|${row.id}`);
      applied++;
    }

    for (const lid of touchedLibs) this.invalidateLibraryCatalog(lid);

    // Compact tagging_queue.jsonl by removing completed/finalized entries
    if (finalizedKeys.size > 0 && fs.existsSync(this.taggingQueueFile)) {
      try {
        const lines = fs.readFileSync(this.taggingQueueFile, 'utf8').split('\n').filter(Boolean);
        const kept = [];
        for (const line of lines) {
          try {
            const obj = JSON.parse(line);
            if (!finalizedKeys.has(`${obj.library_id}|${obj.id}`)) kept.push(line);
          } catch {}
        }
        const tmpQ = `${this.taggingQueueFile}.tmp_${process.pid}`;
        fs.writeFileSync(tmpQ, kept.length ? `${kept.join('\n')}\n` : '', 'utf8');
        fs.renameSync(tmpQ, this.taggingQueueFile);
      } catch (err) {
        console.warn('[users_store] failed to compact tagging queue:', err.message);
      }
    }

    return { applied, failed, missing };
  }

  issueSession(userId, deviceLabel = 'Client') {
    const rawToken = `pmu_${crypto.randomBytes(24).toString('hex')}`;
    const tokenHash = hashSessionToken(rawToken);
    const now = new Date().toISOString();
    this.sessionsData.sessions[tokenHash] = {
      user_id: userId,
      device_label: String(deviceLabel || 'Client').slice(0, 64),
      created_at: now,
      last_used_at: now,
    };
    this.saveSessions();
    return { rawToken, tokenHash };
  }

  resolveSessionToken(rawToken) {
    if (!rawToken || !rawToken.startsWith('pmu_')) return null;
    const tokenHash = hashSessionToken(rawToken);
    const sess = this.sessionsData.sessions[tokenHash];
    if (!sess) return null;
    const user = this.getUser(sess.user_id);
    if (!user) return null;
    return { user, tokenHash, session: sess };
  }

  revokeSessionToken(rawToken) {
    if (!rawToken || !rawToken.startsWith('pmu_')) return false;
    const tokenHash = hashSessionToken(rawToken);
    if (this.sessionsData.sessions[tokenHash]) {
      delete this.sessionsData.sessions[tokenHash];
      this.saveSessions();
      return true;
    }
    return false;
  }

  createInvite(createdBy, note = '', maxUses = 1) {
    let code = randomInviteCode();
    while (this.invitesData.invites[code]) {
      code = randomInviteCode();
    }
    const rec = {
      code,
      created_by: createdBy,
      note: String(note || '').trim().slice(0, 60),
      max_uses: Math.max(1, Math.min(100, Number(maxUses) || 1)),
      used_count: 0,
      used_by: [],
      created_at: new Date().toISOString(),
    };
    this.invitesData.invites[code] = rec;
    this.saveInvites();
    return rec;
  }

  listInvites() {
    return {
      require_invite: this.invitesData.require_invite !== false,
      invites: Object.values(this.invitesData.invites).sort((a, b) =>
        (b.created_at || '').localeCompare(a.created_at || '')
      ),
    };
  }

  registerUser({ email, password, inviteCode, displayName, deviceLabel }) {
    const normEmail = normalizeEmail(email);
    if (!isValidEmail(normEmail)) {
      return { ok: false, status: 400, error: '请输入正确的邮箱地址' };
    }
    const pwd = String(password || '');
    if (pwd.length < 6 || pwd.length > 72) {
      return { ok: false, status: 400, error: '密码长度需在 6 到 72 位之间' };
    }
    if (this.findUserByEmail(normEmail)) {
      return { ok: false, status: 409, error: '该邮箱已注册，请直接登录' };
    }

    const requireInvite = this.invitesData.require_invite !== false;
    const cleanCode = String(inviteCode || '').trim().toUpperCase();
    let inviteRec = null;
    if (requireInvite) {
      if (!cleanCode) {
        return { ok: false, status: 403, error: '当前需要管理员邀请码才能注册新图库' };
      }
      inviteRec = this.invitesData.invites[cleanCode];
      if (!inviteRec || inviteRec.used_count >= inviteRec.max_uses) {
        return { ok: false, status: 403, error: '邀请码无效或已用完' };
      }
    }

    let userId = `u_${crypto.randomBytes(6).toString('hex')}`;
    while (this.usersData.users[userId]) {
      userId = `u_${crypto.randomBytes(6).toString('hex')}`;
    }

    const libId = this.generateLibId();
    const now = new Date().toISOString();
    const name = String(displayName || '').trim().slice(0, 32) || normEmail.split('@')[0];
    const user = {
      id: userId,
      email: normEmail,
      display_name: name,
      role: 'user',
      password_hash: hashPassword(pwd),
      quota_max_items: 10000,
      quota_max_bytes: DEFAULT_USER_QUOTA_BYTES,
      used_bytes: 0,
      enabled_libraries: { [libId]: true },
      upload_library_ids: [libId],
      created_at: now,
    };
    this.usersData.users[userId] = user;

    this.librariesData.libraries[libId] = {
      id: libId,
      name: '我的图库',
      kind: 'custom',
      owner_id: userId,
      shareable: true,
      ai_auto_classify: true,
      tag_profile: 'universal',
      auto_suggest_enabled: true,
      deletable: true,
      shares: {},
      created_at: now,
    };
    this.ensureCustomLibDirs(libId);
    this.saveLibraries();
    this.saveUsers();

    if (inviteRec) {
      inviteRec.used_count += 1;
      inviteRec.used_by.push({ user_id: userId, email: normEmail, at: now });
      this.saveInvites();
    }

    const { rawToken } = this.issueSession(userId, deviceLabel || 'Android');
    return { ok: true, status: 201, token: rawToken, user: this.publicUser(user) };
  }

  loginWithEmail({ email, password, deviceLabel }) {
    const normEmail = normalizeEmail(email);
    if (!isValidEmail(normEmail)) {
      return { ok: false, status: 400, error: '请输入正确的邮箱地址' };
    }
    const user = this.findUserByEmail(normEmail);
    if (!user || !user.password_hash || !verifyPassword(password, user.password_hash)) {
      return { ok: false, status: 401, error: '邮箱或密码不正确' };
    }
    const { rawToken } = this.issueSession(user.id, deviceLabel || 'Android');
    return { ok: true, status: 200, token: rawToken, user: this.publicUser(user) };
  }

  bindEmailForUser(userId, { email, password, currentPassword, displayName, bypassCurrentPwd = false }) {
    const user = this.getUser(userId);
    if (!user) return { ok: false, status: 404, error: '账号不存在' };
    const normEmail = normalizeEmail(email);
    if (!isValidEmail(normEmail)) {
      return { ok: false, status: 400, error: '请输入正确的邮箱地址' };
    }
    const existing = this.findUserByEmail(normEmail);
    if (existing && existing.id !== user.id) {
      return { ok: false, status: 409, error: '该邮箱已被其他账号绑定' };
    }

    if (user.password_hash && !bypassCurrentPwd) {
      if (!verifyPassword(currentPassword, user.password_hash)) {
        return { ok: false, status: 401, error: '当前密码不正确' };
      }
    }

    if (password !== undefined && String(password).length > 0) {
      const pwd = String(password);
      if (pwd.length < 6 || pwd.length > 72) {
        return { ok: false, status: 400, error: '新密码长度需在 6 到 72 位之间' };
      }
      user.password_hash = hashPassword(pwd);
    } else if (!user.password_hash) {
      return { ok: false, status: 400, error: '首次绑定邮箱必须同时设置至少 6 位登录密码' };
    }

    user.email = normEmail;
    if (displayName && String(displayName).trim()) {
      user.display_name = String(displayName).trim().slice(0, 32);
    }
    user.updated_at = new Date().toISOString();
    this.saveUsers();

    const { rawToken } = this.issueSession(user.id, 'EmailBind');
    return { ok: true, status: 200, token: rawToken, user: this.publicUser(user) };
  }

  // ==================== Manual Tags & Quick Tags (V3 Stage 2 T2/T6) ====================

  canUserEditItemTags(auth, libId) {
    if (!auth || auth.role === 'staff') return false;
    const lib = this.getLibrary(libId);
    if (!lib) return false;
    const perm = this.getUserLibraryPermission(auth, libId);
    if (lib.kind === 'custom') return perm === 'owner' || perm === 'write';
    return perm === 'owner';
  }

  updateItemTags(auth, libId, itemId, patch = {}, isLegacyItem = false) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法修改标签' };
    }
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    if (!this.canUserEditItemTags(auth, libId)) {
      return { ok: false, status: 403, error: '无权修改该仓库中的图片标签' };
    }
    const cleanId = String(itemId || '').trim().toLowerCase();
    if (!/^[0-9a-f]{16,64}$/.test(cleanId)) {
      return { ok: false, status: 400, error: '无效的文件 ID' };
    }

    this.ingestCatalogJsonIfPresent(libId);
    const existing = this.db.getLibraryItem(libId, cleanId);
    const addedTags = [
      ...(Array.isArray(patch.add_user_tags) ? patch.add_user_tags : []),
      ...(Array.isArray(patch.user_tags) ? patch.user_tags : []),
    ];

    if (existing) {
      const updated = this.db.updateItemTags(libId, cleanId, patch);
      this.invalidateLibraryCatalog(libId);
      if (addedTags.length > 0) this.db.bumpQuickTagsUsage(auth.userId, addedTags);
      const indexed = indexCatalogRow(
        { ...updated, media_origin: 'lib' },
        lib.owner_id,
        lib.id,
        lib.name,
        lib.tag_profile || defaultTagProfileForLib(lib)
      );
      return { ok: true, status: 200, is_legacy: false, item: indexed };
    }

    if (isLegacyItem && (lib.kind === 'legacy_sample' || lib.kind === 'legacy_private')) {
      const prefs = this.db.upsertLegacyItemPrefs(libId, cleanId, patch);
      if (addedTags.length > 0) this.db.bumpQuickTagsUsage(auth.userId, addedTags);
      return { ok: true, status: 200, is_legacy: true, prefs };
    }

    return { ok: false, status: 404, error: '图片不存在' };
  }

  batchUpdateItemTags(auth, { items = [], add_user_tags, remove_user_tags, add_blocked_tags, remove_blocked_tags } = {}, legacyChecker = null) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法批量修改标签' };
    }
    const list = Array.isArray(items) ? items.slice(0, 200) : [];
    if (list.length === 0) {
      return { ok: false, status: 400, error: '请至少选择 1 张图片' };
    }

    const allowedEntries = [];
    const errors = [];
    let failed = 0;

    for (const raw of list) {
      const libId = String(raw?.library_id || '').trim();
      const itemId = String(raw?.id || raw?.item_id || '').trim().toLowerCase();
      if (!libId || !/^[0-9a-f]{16,64}$/.test(itemId)) {
        failed++;
        errors.push('无效的项目 ID');
        continue;
      }
      if (!this.canUserEditItemTags(auth, libId)) {
        failed++;
        errors.push(`无权修改仓库 ${libId} 中的图片标签`);
        continue;
      }
      this.ingestCatalogJsonIfPresent(libId);
      const isLeg = typeof legacyChecker === 'function' ? Boolean(legacyChecker(libId, itemId)) : false;
      allowedEntries.push({ library_id: libId, id: itemId, is_legacy: isLeg });
    }

    const patch = { add_user_tags, remove_user_tags, add_blocked_tags, remove_blocked_tags };
    const txResults = allowedEntries.length > 0
      ? this.db.batchUpdateItemTags(allowedEntries, patch)
      : [];

    let updated = 0;
    const touchedLibs = new Set();
    const touchedLegacy = [];
    for (const r of txResults) {
      if (r.ok) {
        updated++;
        if (r.is_legacy) touchedLegacy.push({ library_id: r.library_id, id: r.id });
        else touchedLibs.add(r.library_id);
      } else {
        failed++;
        errors.push(r.error || '更新失败');
      }
    }
    for (const lid of touchedLibs) this.invalidateLibraryCatalog(lid);
    if (updated > 0 && Array.isArray(add_user_tags) && add_user_tags.length > 0) {
      this.db.bumpQuickTagsUsage(auth.userId, add_user_tags);
    }

    return {
      ok: updated > 0 || failed === 0,
      status: updated > 0 || failed === 0 ? 200 : 403,
      updated,
      failed,
      touched_legacy: touchedLegacy,
      error: errors[0] || '',
    };
  }

  // ==================== Stage 3: Star, Send Frequency Stats & Reset (S4/S5) ====================

  setItemStarred(auth, libId, itemId, starred, isLegacyItem = false) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法收藏或置顶图片' };
    }
    const lib = this.getLibrary(libId);
    if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
    if (!this.canUserEditItemTags(auth, libId)) {
      return { ok: false, status: 403, error: '无权修改该仓库中的图片收藏状态' };
    }
    const cleanId = String(itemId || '').trim().toLowerCase();
    if (!/^[0-9a-f]{16,64}$/.test(cleanId)) {
      return { ok: false, status: 400, error: '无效的文件 ID' };
    }

    this.ingestCatalogJsonIfPresent(libId);
    const res = this.db.setItemStarred(
      libId,
      cleanId,
      Boolean(starred),
      Boolean(isLegacyItem && (lib.kind === 'legacy_sample' || lib.kind === 'legacy_private'))
    );
    if (!res) return { ok: false, status: 404, error: '图片不存在' };
    if (!res.is_legacy) {
      this.invalidateLibraryCatalog(libId);
      const indexed = indexCatalogRow(
        { ...res.item, media_origin: 'lib' },
        lib.owner_id,
        lib.id,
        lib.name,
        lib.tag_profile || defaultTagProfileForLib(lib)
      );
      return { ok: true, status: 200, is_legacy: false, starred: res.starred, item: indexed };
    }
    return { ok: true, status: 200, is_legacy: true, starred: res.starred, prefs: res.prefs };
  }

  recordItemsSent(auth, items = [], legacyChecker = null, nowMs = Date.now()) {
    const list = Array.isArray(items) ? items.slice(0, 100) : [];
    if (list.length === 0) {
      return { ok: false, status: 400, error: '缺少待统计的图片列表' };
    }
    const allowedEntries = [];
    let failed = 0;
    const errors = [];

    for (const raw of list) {
      const libId = String(raw?.library_id || '').trim();
      const itemId = String(raw?.id || raw?.item_id || '').trim().toLowerCase();
      if (!libId || !/^[0-9a-f]{16,64}$/.test(itemId)) {
        failed++;
        errors.push('无效的项目 ID');
        continue;
      }
      if (!this.canUserReadLibrary(auth, libId)) {
        failed++;
        errors.push(`无权访问仓库 ${libId}`);
        continue;
      }
      this.ingestCatalogJsonIfPresent(libId);
      const isLeg = typeof legacyChecker === 'function' ? Boolean(legacyChecker(libId, itemId)) : false;
      allowedEntries.push({ library_id: libId, id: itemId, is_legacy: isLeg });
    }

    const txResults = allowedEntries.length > 0
      ? this.db.recordItemsSent(allowedEntries, nowMs)
      : [];

    let recorded = 0;
    const touchedLibs = new Set();
    const touchedLegacy = [];
    for (const r of txResults) {
      if (r.ok) {
        recorded++;
        if (r.is_legacy) touchedLegacy.push({ library_id: r.library_id, id: r.id });
        else touchedLibs.add(r.library_id);
      } else {
        failed++;
        errors.push(r.error || '统计失败');
      }
    }
    for (const lid of touchedLibs) this.invalidateLibraryCatalog(lid);

    return {
      ok: recorded > 0 || failed === 0,
      status: recorded > 0 || failed === 0 ? 200 : 403,
      recorded,
      failed,
      touched_legacy: touchedLegacy,
      error: errors[0] || '',
    };
  }

  resetSendStats(auth, { library_id = '', id = '' } = {}, legacyChecker = null) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法重置发图频次统计' };
    }
    const cleanLib = String(library_id || '').trim();
    const cleanId = String(id || '').trim().toLowerCase();

    if (cleanLib) {
      const lib = this.getLibrary(cleanLib);
      if (!lib) return { ok: false, status: 404, error: '图片仓库不存在' };
      if (!this.canUserEditItemTags(auth, cleanLib)) {
        return { ok: false, status: 403, error: '无权重置该仓库的发图频次统计' };
      }
      this.ingestCatalogJsonIfPresent(cleanLib);
      const isLegLib = lib.kind === 'legacy_sample' || lib.kind === 'legacy_private';
      const isLegItem = cleanId
        ? (typeof legacyChecker === 'function' ? Boolean(legacyChecker(cleanLib, cleanId)) : isLegLib)
        : false;
      const res = this.db.resetSendStats({
        libraryId: cleanLib,
        itemId: cleanId,
        isLegacy: isLegItem,
        includeLegacyLibs: isLegLib ? [cleanLib] : [],
      });
      for (const lid of res.touched_libs) this.invalidateLibraryCatalog(lid);
      return { ok: true, status: 200, ...res };
    }

    // Reset all editable libraries for this user
    const allLibs = Object.values(this.librariesData.libraries || {});
    const editableLibIds = [];
    const editableLegacyIds = [];
    for (const lib of allLibs) {
      if (this.canUserEditItemTags(auth, lib.id)) {
        this.ingestCatalogJsonIfPresent(lib.id);
        editableLibIds.push(lib.id);
        if (lib.kind === 'legacy_sample' || lib.kind === 'legacy_private') {
          editableLegacyIds.push(lib.id);
        }
      }
    }
    const res = this.db.resetSendStats({
      libraryIds: editableLibIds,
      includeLegacyLibs: editableLegacyIds,
    });
    for (const lid of res.touched_libs) this.invalidateLibraryCatalog(lid);
    return { ok: true, status: 200, ...res };
  }

  publicUser(u) {
    return {
      user_id: u.id,
      email: u.email || '',
      email_bound: Boolean(u.email),
      display_name: u.display_name || u.id,
      role: u.role || 'user',
      is_owner: u.role === 'owner',
      can_access_private: u.role !== 'staff',
      quota_max_items: u.quota_max_items || 10000,
      quota_max_bytes: u.quota_max_bytes || (u.role === 'owner' ? DEFAULT_OWNER_QUOTA_BYTES : DEFAULT_USER_QUOTA_BYTES),
      used_bytes: u.used_bytes || 0,
      upload_library_ids: Array.isArray(u.upload_library_ids) ? u.upload_library_ids : [],
    };
  }
}
