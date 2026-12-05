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

function atomicWriteJson(filePath, obj) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  const tmp = `${filePath}.${process.pid}.${Date.now()}.tmp`;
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

export function indexCatalogRow(row, ownerId) {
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
    summary_zh: row.summary || '',
    reason: '',
    part_or_view: Array.isArray(row.parts) ? row.parts : [],
    search_aliases: Array.isArray(row.aliases) ? row.aliases : [],
    media_category: row.cat || '',
  };
  const _idx = buildItemSearchIndex(idxInput);
  return {
    ...row,
    owner_id: ownerId,
    scope: row.scope || 'sample',
    folder: row.folder || '',
    parts: Array.isArray(row.parts) ? row.parts : [],
    aliases: Array.isArray(row.aliases) ? row.aliases : [],
    _idx,
  };
}

export class UsersStore {
  constructor(usersRoot) {
    this.usersRoot = path.resolve(usersRoot);
    this.usersFile = path.join(this.usersRoot, 'users.json');
    this.sessionsFile = path.join(this.usersRoot, 'sessions.json');
    this.invitesFile = path.join(this.usersRoot, 'invites.json');

    this.usersData = { users: {} };
    this.sessionsData = { sessions: {} };
    this.invitesData = { require_invite: true, invites: {} };
    // Map<userId, { loadedAt, items }>
    this.userCatalogCache = new Map();

    this.init();
  }

  init() {
    fs.mkdirSync(this.usersRoot, { recursive: true });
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

  ensureUserDirs(userId) {
    if (!SAFE_USER_ID_RE.test(userId)) {
      throw new Error('Invalid userId');
    }
    const base = path.join(this.usersRoot, userId);
    fs.mkdirSync(path.join(base, 'thumbs'), { recursive: true });
    fs.mkdirSync(path.join(base, 'previews'), { recursive: true });
    const catPath = path.join(base, 'catalog.json');
    if (!fs.existsSync(catPath)) {
      atomicWriteJson(catPath, { version: 2, user_id: userId, items: [] });
    }
    return base;
  }

  getUserMediaRoot(userId) {
    if (!SAFE_USER_ID_RE.test(userId)) return null;
    return path.join(this.usersRoot, userId);
  }

  getUserPersonalItems(userId, forceReload = false) {
    if (!SAFE_USER_ID_RE.test(userId)) return [];
    const catPath = path.join(this.usersRoot, userId, 'catalog.json');
    if (!fs.existsSync(catPath)) {
      this.userCatalogCache.set(userId, { mtimeMs: 0, items: [] });
      return [];
    }
    const mtimeMs = fs.statSync(catPath).mtimeMs;
    const cached = this.userCatalogCache.get(userId);
    if (!forceReload && cached && cached.mtimeMs === mtimeMs) {
      return cached.items;
    }
    const raw = readJsonSafe(catPath, { items: [] });
    const items = (raw.items || []).map((row) =>
      indexCatalogRow({ ...row, media_origin: 'user' }, userId)
    );
    this.userCatalogCache.set(userId, { mtimeMs, items });
    return items;
  }

  invalidateUserCatalog(userId) {
    this.userCatalogCache.delete(userId);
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

    const name = String(displayName || '').trim().slice(0, 32) || normEmail.split('@')[0];
    const user = {
      id: userId,
      email: normEmail,
      display_name: name,
      role: 'user',
      password_hash: hashPassword(pwd),
      quota_max_items: 10000,
      created_at: new Date().toISOString(),
    };
    this.usersData.users[userId] = user;
    this.ensureUserDirs(userId);
    this.saveUsers();

    if (inviteRec) {
      inviteRec.used_count += 1;
      inviteRec.used_by.push({ user_id: userId, email: normEmail, at: new Date().toISOString() });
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
    };
  }
}
