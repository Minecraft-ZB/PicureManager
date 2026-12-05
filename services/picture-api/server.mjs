import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  UsersStore,
  indexCatalogRow,
} from './users_store.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const fuzzyMod = await import(
  fs.existsSync(path.join(__dirname, 'fuzzy_search.mjs'))
    ? './fuzzy_search.mjs'
    : '../../src/search/fuzzy_search.mjs'
);
const { parseQuery, scoreItemAgainstQuery } = fuzzyMod;
const PORT = Number(process.env.PORT || 8088);
const API_TOKEN = (process.env.PM_API_TOKEN || '').trim();
const STAFF_TOKEN = (process.env.PM_STAFF_TOKEN || '').trim();
const SAMPLES_ROOT = path.resolve(process.env.SAMPLES_ROOT || '/data/samples');
const PRIVATE_ROOT = path.resolve(process.env.PRIVATE_ROOT || '/data/private-media');
const APK_ROOT = path.resolve(process.env.APK_ROOT || '/data/apk');
const USERS_ROOT = path.resolve(process.env.USERS_ROOT || '/data/users');
const CATALOG_PATH = path.resolve(process.env.CATALOG_PATH || '/data/catalog/search_catalog.json');
const INDEX_HTML_PATH = path.join(__dirname, 'public', 'index.html');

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

let state = {
  loadedAt: null,
  totalActive: 0,
  sampleActive: 0,
  privateActive: 0,
  items: [],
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

function loadCatalog() {
  if (!fs.existsSync(CATALOG_PATH)) {
    console.warn('Catalog file not found yet:', CATALOG_PATH);
    return;
  }
  const t0 = Date.now();
  const raw = JSON.parse(fs.readFileSync(CATALOG_PATH, 'utf8'));
  const items = [];

  for (const row of raw.items || []) {
    items.push(indexCatalogRow({ ...row, media_origin: 'legacy' }, 'owner'));
  }

  state = {
    loadedAt: new Date().toISOString(),
    totalActive: items.length,
    sampleActive: items.filter((i) => i.scope === 'sample').length,
    privateActive: items.filter((i) => i.scope === 'private_family').length,
    items,
    brandCounts: computeBrandCounts(items),
  };
  usersStore.invalidateUserCatalog('owner');
  console.log(
    `[catalog] loaded ${state.totalActive} active items (sample=${state.sampleActive}, private=${state.privateActive}) in ${Date.now() - t0}ms`
  );
}

loadCatalog();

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

/**
 * Resolves the authenticated identity:
 * - Legacy PM_API_TOKEN / admin cookie -> owner account (inherits all legacy V1 photos)
 * - Legacy PM_STAFF_TOKEN / staff cookie -> read-only staff view of owner's sample pool
 * - V2 Email session token (pmu_...) -> exact isolated user account (owner or user)
 */
function resolveAuth(req, urlObj) {
  const { candidates, cookieVal } = extractBearerOrTokenCandidates(req, urlObj);

  for (const tok of candidates) {
    if (!tok) continue;
    if (safeEq(tok, API_TOKEN)) {
      const owner = usersStore.getUser('owner');
      return {
        userId: 'owner',
        role: 'admin', // keep 'admin' string for V1 API compat
        isOwner: true,
        canAccessPrivate: true,
        email: owner?.email || '',
        displayName: owner?.display_name || '主管理员',
        quotaMaxItems: owner?.quota_max_items || 100000,
        authType: 'legacy_token',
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
      authType: 'cookie',
      rawSessionToken: '',
    };
  }
  return null;
}

function getItemsForAuth(auth) {
  if (auth.role === 'staff') {
    return state.items.filter((i) => i.scope === 'sample');
  }
  if (auth.userId === 'owner') {
    const personal = usersStore.getUserPersonalItems('owner');
    if (personal.length === 0) return state.items;
    const seen = new Set(personal.map((x) => x.id));
    return [...personal, ...state.items.filter((x) => !seen.has(x.id))];
  }
  return usersStore.getUserPersonalItems(auth.userId);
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

function sendJson(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

function readBody(req, maxBytes = 16384) {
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

function serveMediaFile(res, rootDir, kind, filename) {
  if (!/^[0-9a-f]{16,64}\.jpg$/i.test(filename)) {
    return sendJson(res, 400, { error: 'Invalid asset filename' });
  }
  if (kind !== 'thumbs' && kind !== 'previews') {
    return sendJson(res, 400, { error: 'Invalid media kind' });
  }
  const full = path.join(rootDir, kind, filename);
  if (!full.startsWith(rootDir + path.sep) || !fs.existsSync(full)) {
    return sendJson(res, 404, { error: 'Media file not found' });
  }
  const stat = fs.statSync(full);
  res.writeHead(200, {
    'Content-Type': 'image/jpeg',
    'Content-Length': stat.size,
    'Cache-Control': 'private, max-age=2592000, immutable',
  });
  fs.createReadStream(full).pipe(res);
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
        return sendJson(res, 200, {
          status: 'ok',
          version: 'v2-stage1',
          loaded_at: state.loadedAt,
          sample_active: state.sampleActive,
          private_active: state.privateActive,
        });
      }

      if (pathname === '/login' && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
        return res.end(LOGIN_HTML);
      }

      // Legacy V1 token login (Web cookie)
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

      // V2 Email Registration (invite-code gated by default)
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

      // V2 Email + Password Login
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

      // All remaining routes require authentication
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

      // Current account profile & quota
      if (pathname === '/api/auth/me' && req.method === 'GET') {
        const items = getItemsForAuth(auth);
        return sendJson(res, 200, {
          user_id: auth.userId,
          email: auth.email,
          email_bound: Boolean(auth.email),
          display_name: auth.displayName,
          role: auth.role,
          is_owner: auth.isOwner,
          can_access_private: canAccessPrivate,
          auth_type: auth.authType,
          total_items: items.length,
          quota_max_items: auth.quotaMaxItems,
        });
      }

      // Bind or update email + password for the currently signed-in account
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
          // Owner signing in with legacy PM_API_TOKEN can bind/reset owner email directly
          bypassCurrentPwd: auth.isOwner && auth.authType === 'legacy_token',
        });
        if (!result.ok) {
          return sendJson(res, result.status, { ok: false, error: result.error });
        }
        return sendJson(res, 200, { ok: true, token: result.token, user: result.user });
      }

      // Owner invite code management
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
        return sendJson(res, 200, {
          ok: true,
          sample_active: state.sampleActive,
          private_active: state.privateActive,
        });
      }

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
        const userItems = getItemsForAuth(auth);
        const sampleActive = userItems.filter((i) => i.scope === 'sample').length;
        const privateActive = canAccessPrivate
          ? userItems.filter((i) => i.scope === 'private_family').length
          : 0;
        const folderInfo = listFoldersForItems(userItems, canAccessPrivate ? 'all' : 'sample');
        return sendJson(res, 200, {
          loaded_at: state.loadedAt,
          user_id: auth.userId,
          email: auth.email,
          email_bound: Boolean(auth.email),
          display_name: auth.displayName,
          role: auth.role,
          is_owner: auth.isOwner,
          can_access_private: canAccessPrivate,
          total_active: sampleActive + privateActive,
          sample_active: sampleActive,
          private_active: privateActive,
          folder_count: folderInfo.folders.length,
          quota_max_items: auth.quotaMaxItems,
          top_brands: auth.userId === 'owner' ? state.brandCounts : computeBrandCounts(userItems),
        });
      }

      // Per-user folder listing for folder-scoped search
      if (pathname === '/api/folders' && req.method === 'GET') {
        const rawScope = (urlObj.searchParams.get('scope') || 'sample').toLowerCase();
        const scope = !canAccessPrivate
          ? 'sample'
          : ['sample', 'private', 'all'].includes(rawScope) ? rawScope : 'sample';
        const userItems = getItemsForAuth(auth);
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
        const mode = (urlObj.searchParams.get('mode') || 'query').toLowerCase(); // 'query' | 'sentence'
        const isSentenceMode = mode === 'sentence';
        // Default strictly to 'sample'; staff tokens & auto-sentence suggestions are ALWAYS hard-locked to 'sample'
        const rawScope = (urlObj.searchParams.get('scope') || 'sample').toLowerCase();
        const scope = (!canAccessPrivate || isSentenceMode)
          ? 'sample'
          : ['sample', 'private', 'all'].includes(rawScope) ? rawScope : 'sample';
        const standaloneOnly = urlObj.searchParams.get('standalone') === '1';
        const limit = Math.min(120, Math.max(1, Number(urlObj.searchParams.get('limit') || 60)));
        const offset = Math.max(0, Number(urlObj.searchParams.get('offset') || 0));

        // Optional folder-scope filter: ?folders=dirA,dirB
        const rawFolders = (urlObj.searchParams.get('folders') || '').trim();
        const activeFolders = rawFolders
          ? rawFolders.split(',').map((s) => s.trim()).filter(Boolean)
          : [];
        const folderSet = activeFolders.length > 0 ? new Set(activeFolders) : null;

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

        if (isSentenceMode && !parsed) {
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

        const userItems = getItemsForAuth(auth);
        const matched = [];

        for (const item of userItems) {
          if (scope === 'sample' && item.scope !== 'sample') continue;
          if (scope === 'private' && item.scope !== 'private_family') continue;
          if (standaloneOnly && !item.standalone) continue;
          if (folderSet && !folderSet.has(normalizeFolderName(item.folder))) continue;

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

        const page = matched.slice(offset, offset + limit).map(({ item, score, reasons }) => {
          const isPriv = item.scope === 'private_family';
          let mediaPrefix;
          if (item.media_origin === 'user') {
            mediaPrefix = `/media/u/${item.owner_id}`;
          } else {
            mediaPrefix = isPriv ? '/media/private' : '/media/samples';
          }
          return {
            id: item.id,
            scope: item.scope,
            is_private: isPriv,
            pool: item.pool,
            folder: item.folder || '',
            brand: item.brand,
            model: item.model,
            year: item.year,
            kit: item.kit,
            parts: item.parts,
            color: item.color,
            standalone: item.standalone,
            summary: item.summary,
            conf: item.conf,
            w: item.w,
            h: item.h,
            cap: item.cap,
            score,
            match_reasons: reasons,
            thumb_url: `${mediaPrefix}/thumbs/${item.id}.jpg`,
            preview_url: `${mediaPrefix}/previews/${item.id}.jpg`,
          };
        });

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

      // Per-user isolated media streaming (strict owner match)
      const mUserMedia = pathname.match(/^\/media\/u\/(owner|u_[0-9a-f]{8,16})\/(thumbs|previews)\/([0-9a-f]{16,64}\.jpg)$/i);
      if (mUserMedia && req.method === 'GET') {
        const targetUid = mUserMedia[1];
        if (auth.userId !== targetUid || auth.role === 'staff') {
          return sendJson(res, 403, { error: 'Forbidden: cross-account media access denied' });
        }
        const root = usersStore.getUserMediaRoot(targetUid);
        if (!root) return sendJson(res, 404, { error: 'User media root not found' });
        return serveMediaFile(res, root, mUserMedia[2], mUserMedia[3]);
      }

      // Legacy owner media streaming (strictly locked to owner / staff)
      const mSample = pathname.match(/^\/media\/samples\/(thumbs|previews)\/([0-9a-f]{16}\.jpg)$/i);
      if (mSample && req.method === 'GET') {
        if (auth.userId !== 'owner') {
          return sendJson(res, 403, { error: 'Forbidden: account library isolated' });
        }
        return serveMediaFile(res, SAMPLES_ROOT, mSample[1], mSample[2]);
      }
      const mPrivate = pathname.match(/^\/media\/private\/(thumbs|previews)\/([0-9a-f]{16}\.jpg)$/i);
      if (mPrivate && req.method === 'GET') {
        if (!auth.isOwner || !canAccessPrivate) {
          return sendJson(res, 403, { error: 'Private media forbidden' });
        }
        return serveMediaFile(res, PRIVATE_ROOT, mPrivate[1], mPrivate[2]);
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
    console.log(`[picture-api] listening on 0.0.0.0:${PORT} (users=${USERS_ROOT})`);
  });
}
