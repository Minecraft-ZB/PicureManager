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
const { buildItemSearchIndex } = fuzzyMod;

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;
const SAFE_USER_ID_RE = /^(owner|u_[0-9a-f]{8,16})$/;
const SAFE_LIB_ID_RE = /^(lib_legacy_samples|lib_legacy_private|lib_[0-9a-f]{8,16})$/;

export const LIB_LEGACY_SAMPLES = 'lib_legacy_samples';
export const LIB_LEGACY_PRIVATE = 'lib_legacy_private';
export const DEFAULT_OWNER_QUOTA_BYTES = 22 * 1024 * 1024 * 1024; // 22 GB
export const DEFAULT_USER_QUOTA_BYTES = 3 * 1024 * 1024 * 1024; // 3 GB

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

export function indexCatalogRow(row, ownerId, libraryId, libraryName = '') {
  const mediaKind = row.media_kind || (row.ext === 'gif' ? 'gif' : VIDEO_EXTS.has(row.ext) ? 'video' : 'image');
  const origBase = row.orig_name ? path.basename(row.orig_name, path.extname(row.orig_name)) : '';
  const extraAliases = [];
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
  };
}

export class UsersStore {
  constructor(usersRoot) {
    this.usersRoot = path.resolve(usersRoot);
    this.libsDir = path.join(this.usersRoot, 'libs');
    this.usersFile = path.join(this.usersRoot, 'users.json');
    this.sessionsFile = path.join(this.usersRoot, 'sessions.json');
    this.invitesFile = path.join(this.usersRoot, 'invites.json');
    this.librariesFile = path.join(this.usersRoot, 'libraries.json');
    this.legacyDeletedFile = path.join(this.usersRoot, 'legacy_deleted_ids.json');
    this.taggingQueueFile = path.join(this.usersRoot, 'tagging_queue.jsonl');

    this.usersData = { users: {} };
    this.sessionsData = { sessions: {} };
    this.invitesData = { require_invite: true, invites: {} };
    this.librariesData = { libraries: {} };
    this.legacyDeletedSet = new Set();
    // Map<libId, { mtimeMs, items }>
    this.libCatalogCache = new Map();

    this.init();
  }

  init() {
    fs.mkdirSync(this.usersRoot, { recursive: true });
    fs.mkdirSync(this.libsDir, { recursive: true });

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

    this.librariesData = readJsonSafe(this.librariesFile, { libraries: {} });
    if (!this.librariesData.libraries || typeof this.librariesData.libraries !== 'object') {
      this.librariesData.libraries = {};
    }
    this.ensureDefaultLibraries();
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
    if (!SAFE_LIB_ID_RE.test(libId) || libId.startsWith('lib_legacy_')) {
      throw new Error('Invalid custom library id');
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
    if (!SAFE_LIB_ID_RE.test(String(libId || '')) || libId.startsWith('lib_legacy_')) return null;
    return path.join(this.libsDir, libId);
  }

  getCustomLibCatalogPath(libId) {
    const root = this.getCustomLibMediaRoot(libId);
    return root ? path.join(root, 'catalog.json') : null;
  }

  getCustomLibItems(libId, forceReload = false) {
    const lib = this.getLibrary(libId);
    if (!lib || lib.kind !== 'custom') return [];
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
    const items = (raw.items || []).map((row) =>
      indexCatalogRow({ ...row, media_origin: 'lib' }, lib.owner_id, lib.id, lib.name)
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
   * Returns all valid writable custom library IDs currently selected as Upload Targets by this user.
   * Completely independent from enabled_libraries (Search/Use repositories)!
   */
  getUserUploadTargetLibIds(auth) {
    if (auth.role === 'staff') return [];
    const user = this.getUser(auth.userId);
    if (!user) return [];
    const raw = Array.isArray(user.upload_library_ids) ? user.upload_library_ids : [];
    const valid = [];
    for (const id of raw) {
      const lib = this.getLibrary(id);
      if (lib && lib.kind === 'custom' && this.canUserWriteLibrary(auth, id) && !valid.includes(id)) {
        valid.push(id);
      }
    }
    return valid;
  }

  listAccessibleLibraries(auth, legacyCounts = { sample: 0, private: 0 }) {
    const out = [];
    const uploadSet = new Set(this.getUserUploadTargetLibIds(auth));

    for (const lib of Object.values(this.librariesData.libraries)) {
      const perm = this.getUserLibraryPermission(auth, lib.id);
      if (!perm) continue;
      let itemCount = 0;
      let usedBytes = 0;
      if (lib.kind === 'legacy_sample') {
        itemCount = legacyCounts.sample;
      } else if (lib.kind === 'legacy_private') {
        itemCount = legacyCounts.private;
      } else {
        const items = this.getCustomLibItems(lib.id);
        itemCount = items.length;
        for (const it of items) usedBytes += Number(it.size_bytes || 0);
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

      const canBeUploadTarget = lib.kind === 'custom' && (perm === 'owner' || perm === 'write');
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
          if (lib.kind !== 'custom' || (perm !== 'owner' && perm !== 'write')) {
            return { ok: false, status: 400, error: '该仓库为只读历史库或无写权限，不能勾选为上传仓库' };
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
    const perm = lib.kind === 'custom' && permission === 'write' ? 'write' : 'read';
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

  deleteItemFromLibrary(auth, libId, itemId) {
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

    if (lib.kind === 'legacy_sample' || lib.kind === 'legacy_private') {
      if (perm !== 'owner') {
        return { ok: false, status: 403, error: '仅主管理员可删除历史库条目' };
      }
      this.legacyDeletedSet.add(cleanItemId);
      this.saveLegacyDeleted();
      return { ok: true, status: 200, mode: 'legacy_hidden' };
    }

    const catPath = this.getCustomLibCatalogPath(libId);
    const root = this.getCustomLibMediaRoot(libId);
    if (!catPath || !root || !fs.existsSync(catPath)) {
      return { ok: false, status: 404, error: '文件不存在' };
    }
    const doc = readJsonSafe(catPath, { version: 3, library_id: libId, items: [] });
    const idx = (doc.items || []).findIndex((it) => String(it.id).toLowerCase() === cleanItemId);
    if (idx < 0) {
      return { ok: false, status: 404, error: '图片已不存在' };
    }
    const [removed] = doc.items.splice(idx, 1);
    atomicWriteJson(catPath, doc);
    this.invalidateLibraryCatalog(libId);

    const origPath = path.join(root, 'originals', `${removed.id}.${removed.ext || 'jpg'}`);
    const thumbPath = path.join(root, 'thumbs', `${removed.id}.jpg`);
    try { if (fs.existsSync(origPath)) fs.unlinkSync(origPath); } catch {}
    try { if (fs.existsSync(thumbPath)) fs.unlinkSync(thumbPath); } catch {}

    this.recomputeUserUsedBytes(lib.owner_id);
    this.saveUsers();
    return { ok: true, status: 200, mode: 'deleted_from_disk', freed_bytes: Number(removed.size_bytes || 0) };
  }

  recomputeUserUsedBytes(ownerId) {
    const u = this.getUser(ownerId);
    if (!u) return 0;
    let total = 0;
    for (const lib of Object.values(this.librariesData.libraries)) {
      if (lib.owner_id === ownerId && lib.kind === 'custom') {
        const items = this.getCustomLibItems(lib.id);
        for (const it of items) total += Number(it.size_bytes || 0);
      }
    }
    u.used_bytes = total;
    return total;
  }

  getUserUsedBytes(userId) {
    let total = 0;
    for (const lib of Object.values(this.librariesData.libraries)) {
      if (lib.owner_id === userId && lib.kind === 'custom') {
        const items = this.getCustomLibItems(lib.id);
        for (const it of items) total += Number(it.size_bytes || 0);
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
   * Resolves 1..N writable target libraries for multi-target upload.
   * Accepts an explicit list of requested IDs OR uses the user's configured upload_library_ids.
   */
  resolveWritableTargetLibs(auth, requestedIds = []) {
    const cleanReq = (requestedIds || []).map((s) => String(s || '').trim()).filter(Boolean);
    const ids = cleanReq.length > 0 ? cleanReq : this.getUserUploadTargetLibIds(auth);
    const libs = [];
    for (const id of ids) {
      const lib = this.getLibrary(id);
      if (lib && lib.kind === 'custom' && this.canUserWriteLibrary(auth, id) && !libs.some((x) => x.id === id)) {
        libs.push(lib);
      }
    }
    return libs;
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
      scope: 'sample',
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
