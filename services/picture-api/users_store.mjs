import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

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
export const DEFAULT_OWNER_QUOTA_BYTES = 22 * 1024 * 1024 * 1024; // 22 GB
export const DEFAULT_USER_QUOTA_BYTES = 3 * 1024 * 1024 * 1024; // 3 GB
export const TRASH_RETENTION_DAYS = 30;
export const DEFAULT_TRASH_RETENTION_MS = TRASH_RETENTION_DAYS * 24 * 60 * 60 * 1000;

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
  if (row.media_origin === 'legacy') return [];
  const rawList = [];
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
  const byNorm = new Map();
  for (const raw of rawList) {
    const display = String(raw || '').trim();
    if (!display) continue;
    const norm = normalizeText(display).replace(/\s+/g, '');
    if (!norm || /^\d+$/.test(norm) || SENTENCE_AUTO_STOPWORDS.has(norm)) continue;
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

export function indexCatalogRow(row, ownerId, libraryId, libraryName = '') {
  const mediaKind = row.media_kind || (row.ext === 'gif' ? 'gif' : VIDEO_EXTS.has(row.ext) ? 'video' : 'image');
  const origBase = row.orig_name ? path.basename(row.orig_name, path.extname(row.orig_name)) : '';
  const extraAliases = [];
  if (row.folder) extraAliases.push(row.folder);
  if (row.ocr_text) extraAliases.push(row.ocr_text);
  if (origBase) extraAliases.push(origBase);
  if (row.ext) extraAliases.push(row.ext);
  if (mediaKind === 'gif') extraAliases.push('gif', '动图', '表情', '动态图');
  if (mediaKind === 'video') extraAliases.push('video', '视频', '录像', '短片');
  const mergedAliases = [...new Set([...(Array.isArray(row.aliases) ? row.aliases : []), ...extraAliases])];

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
    reason: '',
    part_or_view: Array.isArray(row.parts) ? row.parts : [],
    search_aliases: mergedAliases,
    media_category: row.cat || mediaKind,
  };
  const _idx = buildItemSearchIndex(idxInput);
  const _autoTags = buildAutoSentenceTags(row);
  return {
    ...row,
    owner_id: ownerId,
    library_id: libraryId,
    library_name: libraryName || row.library_name || '',
    scope: row.scope || 'sample',
    folder: row.folder || '',
    ext: row.ext || 'jpg',
    mime: row.mime || EXT_MIME_MAP[row.ext || 'jpg'] || 'image/jpeg',
    media_kind: mediaKind,
    size_bytes: Number(row.size_bytes || 0),
    duration_ms: Number(row.duration_ms || 0),
    orig_name: row.orig_name || '',
    tag_status: row.tag_status || 'done',
    parts: Array.isArray(row.parts) ? row.parts : [],
    aliases: mergedAliases,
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

    this.usersData = { users: {} };
    this.sessionsData = { sessions: {} };
    this.invitesData = { require_invite: true, invites: {} };
    this.librariesData = { libraries: {} };
    this.legacyDeletedSet = new Set();
    this.trashData = { version: 1, items: [] };
    // Map<libId, { mtimeMs, items }>
    this.libCatalogCache = new Map();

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
    this.purgeExpiredTrash();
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
        deletable: false,
        shares: {},
        created_at: now,
      };
      libDirty = true;
    }

    // Backfill shareable / ai_auto_classify defaults cleanly across all libraries
    for (const lib of Object.values(this.librariesData.libraries)) {
      if (lib.shareable === undefined) {
        lib.shareable = true;
        libDirty = true;
      }
      if (lib.ai_auto_classify === undefined) {
        lib.ai_auto_classify = true;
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
    fs.mkdirSync(path.join(base, 'originals'), { recursive: true });
    const catPath = path.join(base, 'catalog.json');
    if (!fs.existsSync(catPath)) {
      atomicWriteJson(catPath, { version: 3, library_id: libId, items: [] });
    }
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

  getCustomLibItems(libId, forceReload = false) {
    const lib = this.getLibrary(libId);
    if (!lib) return [];
    const catPath = this.getCustomLibCatalogPath(libId);
    if (!catPath || !fs.existsSync(catPath)) {
      this.libCatalogCache.set(libId, { mtimeMs: 0, items: [] });
      return [];
    }
    const mtimeMs = fs.statSync(catPath).mtimeMs;
    const cached = this.libCatalogCache.get(libId);
    if (!forceReload && cached && cached.mtimeMs === mtimeMs) {
      return cached.items;
    }
    const raw = readJsonSafe(catPath, { items: [] });
    const defaultScope = lib.kind === 'legacy_private' ? 'private_family' : 'sample';
    const items = (raw.items || []).map((row) =>
      indexCatalogRow({ scope: defaultScope, ...row, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name)
    );
    this.libCatalogCache.set(libId, { mtimeMs, items });
    return items;
  }

  invalidateLibraryCatalog(libId) {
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
    return true;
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
        ai_auto_classify: lib.ai_auto_classify !== false,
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

  createLibrary(auth, { name, enabled = true, isUploadTarget = false, shareable = true, aiAutoClassify = true }) {
    if (auth.role === 'staff') {
      return { ok: false, status: 403, error: '只读口令无法创建图片仓库' };
    }
    const cleanName = String(name || '').trim().slice(0, 40);
    if (!cleanName) {
      return { ok: false, status: 400, error: '请输入仓库名称' };
    }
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
      ai_auto_classify: Boolean(aiAutoClassify),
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
  updateLibrary(auth, libId, { name, enabled, isUploadTarget, shareable, aiAutoClassify }) {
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

    if (aiAutoClassify !== undefined) {
      if (perm !== 'owner' && perm !== 'write') {
        return { ok: false, status: 403, error: '无权修改该仓库的 AI 分类设置' };
      }
      lib.ai_auto_classify = Boolean(aiAutoClassify);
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

    const root = this.getCustomLibMediaRoot(libId);
    if (root && fs.existsSync(root)) {
      fs.rmSync(root, { recursive: true, force: true });
    }
    this.invalidateLibraryCatalog(libId);
    delete this.librariesData.libraries[libId];
    this.saveLibraries();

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

    // First check if this item lives in this library's writable disk catalog (works uniformly for ALL libraries!)
    const catPath = this.getCustomLibCatalogPath(libId);
    const root = this.getCustomLibMediaRoot(libId);
    if (catPath && root && fs.existsSync(catPath)) {
      const doc = readJsonSafe(catPath, { version: 3, library_id: libId, items: [] });
      const idx = (doc.items || []).findIndex((it) => String(it.id).toLowerCase() === cleanItemId);
      if (idx >= 0) {
        const [removed] = doc.items.splice(idx, 1);
        atomicWriteJson(catPath, doc);
        this.invalidateLibraryCatalog(libId);

        const trashId = this.generateTrashId();
        const trashItemDir = path.join(this.trashFilesDir, trashId);
        fs.mkdirSync(trashItemDir, { recursive: true });

        const ext = removed.ext || 'jpg';
        const origSrc = path.join(root, 'originals', `${removed.id}.${ext}`);
        const thumbSrc = path.join(root, 'thumbs', `${removed.id}.jpg`);
        const origFilename = `orig.${ext}`;
        const thumbFilename = 'thumb.jpg';
        const hasMovedOrig = this.moveFileSafe(origSrc, path.join(trashItemDir, origFilename));
        const hasMovedThumb = this.moveFileSafe(thumbSrc, path.join(trashItemDir, thumbFilename));

        this.trashData.items.unshift({
          trash_id: trashId,
          item_id: removed.id,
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

    for (const entry of this.trashData.items) {
      const exp = Number(entry.expires_at_ms || Date.parse(entry.expires_at || '') || 0);
      if (exp > 0 && exp <= nowMs) {
        if (!entry.is_legacy) {
          const dir = this.getTrashItemDir(entry.trash_id);
          if (dir && fs.existsSync(dir)) {
            try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
          }
          if (entry.library_owner_id) affectedOwners.add(entry.library_owner_id);
        }
        // For legacy items, keeping item_id in legacyDeletedSet permanently hides it while source disk stays untouched.
        purgedCount++;
      } else {
        keep.push(entry);
      }
    }

    if (purgedCount > 0) {
      this.trashData.items = keep;
      this.saveTrash();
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
    if (trashDir && fs.existsSync(trashDir)) {
      try { fs.rmSync(trashDir, { recursive: true, force: true }); } catch {}
    }

    const catPath = this.getCustomLibCatalogPath(targetLib.id);
    const doc = readJsonSafe(catPath, { version: 3, library_id: targetLib.id, items: [] });
    if (!Array.isArray(doc.items)) doc.items = [];
    const existsAlready = doc.items.some(
      (it) => it.id === row.id || (row.sha256 && it.sha256 === row.sha256)
    );
    if (!existsAlready) {
      doc.items.unshift(row);
      atomicWriteJson(catPath, doc);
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
    this.trashData.items.splice(idx, 1);
    this.saveTrash();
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

    for (const entry of this.trashData.items) {
      if (this.canUserAccessTrashEntry(auth, entry)) {
        if (!entry.is_legacy) {
          const trashDir = this.getTrashItemDir(entry.trash_id);
          if (trashDir && fs.existsSync(trashDir)) {
            try { fs.rmSync(trashDir, { recursive: true, force: true }); } catch {}
          }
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
    let total = 0;
    for (const lib of Object.values(this.librariesData.libraries)) {
      if (lib.owner_id === userId) {
        const items = this.getCustomLibItems(lib.id);
        for (const it of items) total += Number(it.size_bytes || 0);
      }
    }
    // Include disk-backed trashed files still occupying SSD during 30-day retention
    for (const entry of this.trashData.items) {
      if (!entry.is_legacy && entry.library_owner_id === userId) {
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

      // Resolve source file & metadata: check writable disk catalog first, then legacy catalog
      let srcOrigPath = '';
      let srcThumbPath = '';
      let srcRow = null;
      let isLegacyBase = false;

      const srcCatPath = this.getCustomLibCatalogPath(srcLibId);
      const srcRoot = this.getCustomLibMediaRoot(srcLibId);
      if (srcCatPath && srcRoot && fs.existsSync(srcCatPath)) {
        const srcDoc = readJsonSafe(srcCatPath, { version: 3, library_id: srcLibId, items: [] });
        const found = (srcDoc.items || []).find((it) => String(it.id).toLowerCase() === itemId);
        if (found) {
          srcRow = found;
          const ext = found.ext || 'jpg';
          srcOrigPath = path.join(srcRoot, 'originals', `${found.id}.${ext}`);
          const tCandidate = path.join(srcRoot, 'thumbs', `${found.id}.jpg`);
          if (fs.existsSync(tCandidate)) srcThumbPath = tCandidate;
        }
      }

      if (!srcRow && (srcLib.kind === 'legacy_sample' || srcLib.kind === 'legacy_private') && typeof legacyLookup === 'function') {
        const leg = legacyLookup(srcLibId, itemId);
        if (leg && leg.origPath && fs.existsSync(leg.origPath)) {
          isLegacyBase = true;
          srcOrigPath = leg.origPath;
          srcThumbPath = leg.thumbPath && fs.existsSync(leg.thumbPath) ? leg.thumbPath : '';
          const st = fs.statSync(srcOrigPath);
          const meta = leg.meta || {};
          srcRow = {
            id: itemId,
            sha256: '',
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
            tag_status: 'done',
          };
        }
      }

      if (!srcRow || !srcOrigPath || !fs.existsSync(srcOrigPath)) {
        failed++;
        errors.push('源文件不存在或已被删除');
        continue;
      }

      let copiedAny = false;
      for (const dstLib of destLibs) {
        const dstDir = this.ensureCustomLibDirs(dstLib.id);
        const ext = srcRow.ext || 'jpg';
        const dstOrig = path.join(dstDir, 'originals', `${srcRow.id}.${ext}`);
        this.linkOrCopySafe(srcOrigPath, dstOrig);
        let hasThumb = false;
        if (srcThumbPath && fs.existsSync(srcThumbPath)) {
          hasThumb = this.linkOrCopySafe(srcThumbPath, path.join(dstDir, 'thumbs', `${srcRow.id}.jpg`));
        }

        const dstCatPath = this.getCustomLibCatalogPath(dstLib.id);
        const dstDoc = readJsonSafe(dstCatPath, { version: 3, library_id: dstLib.id, items: [] });
        if (!Array.isArray(dstDoc.items)) dstDoc.items = [];
        const dup = dstDoc.items.some(
          (it) => String(it.id).toLowerCase() === String(srcRow.id).toLowerCase() || (srcRow.sha256 && it.sha256 === srcRow.sha256)
        );
        if (!dup) {
          const clonedRow = {
            ...srcRow,
            scope: dstLib.kind === 'legacy_private' ? 'private_family' : 'sample',
            has_thumb: hasThumb || Boolean(srcRow.has_thumb),
            transferred_from: srcLibId,
            transferred_by: auth.userId,
            transferred_at: new Date().toISOString(),
          };
          dstDoc.items.unshift(clonedRow);
          atomicWriteJson(dstCatPath, dstDoc);
          this.invalidateLibraryCatalog(dstLib.id);
          affectedOwners.add(dstLib.owner_id);
        }
        copiedAny = true;
      }

      if (copiedAny) {
        transferred++;
        if (cleanAction === 'move') {
          if (isLegacyBase) {
            // Legacy base moved into target library -> hide from legacy base (source D: drive untouched!)
            this.legacyDeletedSet.add(itemId);
            this.saveLegacyDeleted();
          } else if (srcCatPath && srcRoot && fs.existsSync(srcCatPath)) {
            const srcDoc = readJsonSafe(srcCatPath, { version: 3, library_id: srcLibId, items: [] });
            const rmIdx = (srcDoc.items || []).findIndex((it) => String(it.id).toLowerCase() === itemId);
            if (rmIdx >= 0) {
              const [rmRow] = srcDoc.items.splice(rmIdx, 1);
              atomicWriteJson(srcCatPath, srcDoc);
              this.invalidateLibraryCatalog(srcLibId);
              try {
                const o = path.join(srcRoot, 'originals', `${rmRow.id}.${rmRow.ext || 'jpg'}`);
                if (fs.existsSync(o)) fs.unlinkSync(o);
              } catch {}
              try {
                const t = path.join(srcRoot, 'thumbs', `${rmRow.id}.jpg`);
                if (fs.existsSync(t)) fs.unlinkSync(t);
              } catch {}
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
    const catPath = this.getCustomLibCatalogPath(lib.id);
    const doc = readJsonSafe(catPath, { version: 3, library_id: lib.id, items: [] });
    if (!Array.isArray(doc.items)) doc.items = [];

    const existing = doc.items.find(
      (it) => (assetMeta.sha256 && it.sha256 === assetMeta.sha256) || it.id === assetMeta.id
    );
    if (existing) {
      return {
        deduplicated: true,
        item: indexCatalogRow({ ...existing, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name),
      };
    }

    const wantAi = lib.ai_auto_classify !== false;
    const row = {
      id: assetMeta.id,
      sha256: assetMeta.sha256,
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
      cap: assetMeta.cap || new Date().toISOString().slice(0, 10),
      brand: '',
      model: '',
      year: '',
      kit: '',
      parts: [],
      color: '',
      standalone: false,
      summary: assetMeta.summary || `${assetMeta.folder || '本地同步'} · ${assetMeta.orig_name || assetMeta.id}`,
      aliases: assetMeta.aliases || [],
      has_thumb: Boolean(assetMeta.has_thumb),
      tag_status: wantAi ? 'pending' : 'disabled',
      uploaded_by: uploaderUserId,
      uploaded_at: new Date().toISOString(),
    };

    doc.items.unshift(row);
    atomicWriteJson(catPath, doc);
    this.invalidateLibraryCatalog(lib.id);
    this.recomputeUserUsedBytes(lib.owner_id);
    this.saveUsers();

    // Only enqueue into AI tagging queue when this library has ai_auto_classify enabled!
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
      item: indexCatalogRow({ ...row, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name),
    };
  }

  markAssetHasThumb(libId, assetId) {
    const catPath = this.getCustomLibCatalogPath(libId);
    if (!catPath || !fs.existsSync(catPath)) return false;
    const doc = readJsonSafe(catPath, { version: 3, library_id: libId, items: [] });
    const row = (doc.items || []).find((it) => it.id === assetId);
    if (!row) return false;
    row.has_thumb = true;
    atomicWriteJson(catPath, doc);
    this.invalidateLibraryCatalog(libId);
    return true;
  }

  // ==================== Pluggable Async AI Tagging Queue ====================

  getTaggingStats(nowMs = Date.now()) {
    let pending = 0;
    let processing = 0;
    let done = 0;
    let failed = 0;
    let disabled = 0;
    let recentTaggedAt = '';

    for (const lib of Object.values(this.librariesData.libraries || {})) {
      const catPath = this.getCustomLibCatalogPath(lib.id);
      if (!catPath || !fs.existsSync(catPath)) continue;
      const doc = readJsonSafe(catPath, { items: [] });
      const aiOn = lib.ai_auto_classify !== false;
      for (const row of doc.items || []) {
        const st = String(row.tag_status || 'done');
        if (st === 'done') {
          done++;
          if (row.tagged_at && row.tagged_at > recentTaggedAt) recentTaggedAt = row.tagged_at;
        } else if (st === 'failed') {
          failed++;
        } else if (st === 'disabled' || !aiOn) {
          disabled++;
        } else if (st === 'processing') {
          const claimedMs = Date.parse(row.tag_claimed_at || '') || 0;
          if (nowMs - claimedMs >= this.tagLeaseMs && (row.tag_attempts || 0) < 3) {
            pending++;
          } else {
            processing++;
          }
        } else {
          pending++;
        }
      }
    }
    return {
      pending,
      processing,
      done,
      failed,
      disabled,
      recent_tagged_at: recentTaggedAt,
    };
  }

  claimPendingTaggingItems(limit = 10, workerId = 'worker', opts = {}) {
    const maxItems = Math.max(1, Math.min(30, Number(limit) || 10));
    const nowMs = Number(opts.nowMs || Date.now());
    const nowIso = new Date(nowMs).toISOString();
    const skipGrace = Boolean(opts.skipThumbGrace);
    const candidates = [];

    for (const lib of Object.values(this.librariesData.libraries || {})) {
      if (lib.ai_auto_classify === false) continue;
      const catPath = this.getCustomLibCatalogPath(lib.id);
      if (!catPath || !fs.existsSync(catPath)) continue;
      const doc = readJsonSafe(catPath, { version: 3, library_id: lib.id, items: [] });
      for (const row of doc.items || []) {
        const st = String(row.tag_status || 'done');
        const attempts = Number(row.tag_attempts || 0);
        if (attempts >= 3) continue;
        let eligible = false;
        if (st === 'pending') {
          eligible = true;
        } else if (st === 'processing') {
          const claimedMs = Date.parse(row.tag_claimed_at || '') || 0;
          if (nowMs - claimedMs >= this.tagLeaseMs) eligible = true;
        }
        if (!eligible) continue;

        // Give newly uploaded videos a brief grace window so Android finishes uploading thumbs/<id>.jpg
        if (!skipGrace && row.media_kind === 'video' && !row.has_thumb) {
          const upMs = Date.parse(row.uploaded_at || '') || 0;
          if (upMs > 0 && nowMs - upMs < this.videoThumbGraceMs) continue;
        }
        candidates.push({
          lib,
          catPath,
          row,
          sortKey: row.uploaded_at || '',
        });
      }
    }

    candidates.sort((a, b) => a.sortKey.localeCompare(b.sortKey));
    const picked = candidates.slice(0, maxItems);
    if (picked.length === 0) return [];

    // Group mutations by library so each catalog.json is written atomically once
    const byLib = new Map();
    for (const c of picked) {
      if (!byLib.has(c.lib.id)) byLib.set(c.lib.id, []);
      byLib.get(c.lib.id).push(c);
    }

    const claimed = [];
    for (const [libId, entries] of byLib.entries()) {
      const catPath = entries[0].catPath;
      const lib = entries[0].lib;
      const doc = readJsonSafe(catPath, { version: 3, library_id: libId, items: [] });
      const wantedIds = new Set(entries.map((e) => e.row.id));
      let touched = false;
      for (const row of doc.items || []) {
        if (!wantedIds.has(row.id)) continue;
        row.tag_status = 'processing';
        row.tag_claimed_at = nowIso;
        row.tag_worker = String(workerId || 'worker').slice(0, 64);
        row.tag_attempts = Number(row.tag_attempts || 0) + 1;
        touched = true;
        claimed.push({
          library_id: libId,
          library_name: lib.name,
          owner_id: lib.owner_id,
          scope: row.scope || (lib.kind === 'legacy_private' ? 'private_family' : 'sample'),
          id: row.id,
          ext: row.ext || 'jpg',
          mime: row.mime || EXT_MIME_MAP[row.ext || 'jpg'] || 'image/jpeg',
          media_kind: row.media_kind || 'image',
          folder: row.folder || '',
          orig_name: row.orig_name || '',
          size_bytes: Number(row.size_bytes || 0),
          duration_ms: Number(row.duration_ms || 0),
          has_thumb: Boolean(row.has_thumb),
          uploaded_at: row.uploaded_at || '',
          media_url: `/api/tagging/media/${libId}/${row.id}?variant=auto`,
          thumb_url: `/api/tagging/media/${libId}/${row.id}?variant=thumb`,
          original_url: `/api/tagging/media/${libId}/${row.id}?variant=original`,
        });
      }
      if (touched) {
        atomicWriteJson(catPath, doc);
        this.invalidateLibraryCatalog(libId);
      }
    }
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

    const byLib = new Map();
    for (const r of results) {
      if (!r || !r.library_id || !r.id) continue;
      const lid = String(r.library_id).trim();
      if (!byLib.has(lid)) byLib.set(lid, []);
      byLib.get(lid).push(r);
    }

    const nowIso = new Date().toISOString();
    let applied = 0;
    let failed = 0;
    let missing = 0;
    const finalizedKeys = new Set();

    for (const [libId, batch] of byLib.entries()) {
      const catPath = this.getCustomLibCatalogPath(libId);
      if (!catPath || !fs.existsSync(catPath)) {
        missing += batch.length;
        continue;
      }
      const doc = readJsonSafe(catPath, { version: 3, library_id: libId, items: [] });
      const rowMap = new Map((doc.items || []).map((it) => [it.id, it]));
      let touched = false;

      for (const r of batch) {
        const row = rowMap.get(String(r.id).trim());
        if (!row) {
          missing++;
          continue;
        }
        const st = String(r.status || 'done').toLowerCase();
        if (st === 'failed' || st === 'error') {
          const attempts = Number(row.tag_attempts || 1);
          row.tag_status = attempts >= 3 ? 'failed' : 'pending';
          row.tag_error = String(r.error || 'tagging failed').slice(0, 200);
          delete row.tag_claimed_at;
          if (row.tag_status === 'failed') finalizedKeys.add(`${libId}|${row.id}`);
          failed++;
          touched = true;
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
        const aliases = [...new Set(rawAliases.map((x) => String(x || '').trim().slice(0, 48)).filter(Boolean))].slice(0, 36);

        row.cat = cat;
        row.brand = brand;
        row.model = model;
        row.year = year;
        row.kit = kit;
        row.parts = parts;
        row.color = color;
        row.standalone = Boolean(r.standalone ?? r.is_standalone_part);
        if (summary) row.summary = summary;
        if (ocrText) row.ocr_text = ocrText;
        row.aliases = aliases;
        row.conf = normConf(r.conf ?? r.confidence);
        row.tag_status = 'done';
        row.tagged_at = nowIso;
        row.tag_model = String(r.model_name || defaultModel || '').slice(0, 64);
        delete row.tag_claimed_at;
        delete row.tag_error;
        finalizedKeys.add(`${libId}|${row.id}`);
        applied++;
        touched = true;
      }

      if (touched) {
        atomicWriteJson(catPath, doc);
        this.invalidateLibraryCatalog(libId);
      }
    }

    // Compact tagging_queue.jsonl by removing completed/finalized entries
    if (finalizedKeys.size > 0 && fs.existsSync(this.taggingQueueFile)) {
      try {
        const lines = fs.readFileSync(this.taggingQueueFile, 'utf8').split('\n').filter(Boolean);
        const kept = [];
        for (const line of lines) {
          try {
            const obj = JSON.parse(line);
            if (!finalizedKeys.has(`${obj.library_id}|${obj.id}`)) kept.push(line);
          } catch {
            // drop malformed queue lines cleanly
          }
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
