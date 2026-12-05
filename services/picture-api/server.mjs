import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  parseQuery,
  buildItemSearchIndex,
  scoreItemAgainstQuery,
} from './fuzzy_search.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT || 8088);
const API_TOKEN = (process.env.PM_API_TOKEN || '').trim();
const STAFF_TOKEN = (process.env.PM_STAFF_TOKEN || '').trim();
const SAMPLES_ROOT = path.resolve(process.env.SAMPLES_ROOT || '/data/samples');
const PRIVATE_ROOT = path.resolve(process.env.PRIVATE_ROOT || '/data/private-media');
const APK_ROOT = path.resolve(process.env.APK_ROOT || '/data/apk');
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

let state = {
  loadedAt: null,
  totalActive: 0,
  sampleActive: 0,
  privateActive: 0,
  items: [],
  brandCounts: [],
};

function loadCatalog() {
  if (!fs.existsSync(CATALOG_PATH)) {
    console.warn('Catalog file not found yet:', CATALOG_PATH);
    return;
  }
  const t0 = Date.now();
  const raw = JSON.parse(fs.readFileSync(CATALOG_PATH, 'utf8'));
  const items = [];
  const brandMap = new Map();

  for (const row of raw.items || []) {
    const idxInput = {
      sample_id: row.id,
      pool: row.pool,
      ground_truth_folder: row.folder || '',
      brand: row.brand || '',
      model: row.model || '',
      generation_or_year: row.year || '',
      kit_or_style: row.kit || '',
      color: row.color || '',
      is_standalone_part: Boolean(row.standalone),
      summary_zh: row.summary || '',
      reason: '',
      part_or_view: row.parts || [],
      search_aliases: row.aliases || [],
      media_category: row.cat || '',
    };
    const _idx = buildItemSearchIndex(idxInput);
    items.push({ ...row, _idx });

    if (row.scope === 'sample' && row.brand && row.brand !== '未知') {
      brandMap.set(row.brand, (brandMap.get(row.brand) || 0) + 1);
    }
  }

  const brandCounts = [...brandMap.entries()]
    .sort((a, b) => b[1] - a[1])
    .slice(0, 20)
    .map(([brand, count]) => ({ brand, count }));

  state = {
    loadedAt: new Date().toISOString(),
    totalActive: items.length,
    sampleActive: items.filter((i) => i.scope === 'sample').length,
    privateActive: items.filter((i) => i.scope === 'private_family').length,
    items,
    brandCounts,
  };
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

// Returns 'admin' | 'staff' | null
function getAuthRole(req, urlObj) {
  const candidates = [];
  const auth = req.headers.authorization || '';
  if (auth.startsWith('Bearer ')) candidates.push(auth.slice(7).trim());
  const xTok = req.headers['x-api-token'];
  if (xTok) candidates.push(String(xTok).trim());
  const qTok = urlObj.searchParams.get('token');
  if (qTok) candidates.push(qTok.trim());

  for (const tok of candidates) {
    if (safeEq(tok, API_TOKEN)) return 'admin';
    if (STAFF_TOKEN && safeEq(tok, STAFF_TOKEN)) return 'staff';
  }
  const cookies = parseCookies(req);
  const ck = cookies[SESSION_COOKIE_NAME] || '';
  if (ck && safeEq(ck, SESSION_SIG_ADMIN)) return 'admin';
  if (SESSION_SIG_STAFF && ck && safeEq(ck, SESSION_SIG_STAFF)) return 'staff';
  return null;
}

function sendJson(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

function readBody(req, maxBytes = 8192) {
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
  if (!/^[0-9a-f]{16}\.jpg$/i.test(filename)) {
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
<title>取宝宝图库 · 内部访问验证</title>
<style>
  body { margin:0; min-height:100vh; display:flex; align-items:center; justify-content:center; background:#0b0f17; color:#e6edf7; font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif; }
  .box { width:92%; max-width:360px; background:#131926; border:1px solid #263147; border-radius:14px; padding:24px; }
  h1 { margin:0 0 8px; font-size:19px; }
  p { margin:0 0 16px; font-size:13px; color:#94a3b8; }
  input { width:100%; box-sizing:border-box; padding:11px 12px; border-radius:8px; border:1px solid #334155; background:#0b0f17; color:#fff; font-size:15px; margin-bottom:12px; }
  button { width:100%; padding:11px; border:0; border-radius:8px; background:#38bdf8; color:#082f49; font-weight:700; font-size:15px; cursor:pointer; }
  .err { color:#f87171; font-size:12px; margin-top:10px; min-height:18px; }
</style>
</head>
<body>
<div class="box">
  <h1>内部样品图库验证</h1>
  <p>请输入访问口令（仅限内部验收与家人使用）</p>
  <form id="f">
    <input type="password" id="tok" placeholder="输入访问口令" autocomplete="current-password" required />
    <button type="submit">进入图库</button>
    <div class="err" id="err"></div>
  </form>
</div>
<script>
document.getElementById('f').addEventListener('submit', async (e) => {
  e.preventDefault();
  const r = await fetch('/api/login', { method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({ token: document.getElementById('tok').value.trim() }) });
  if (r.ok) location.href = '/';
  else document.getElementById('err').textContent = '口令不正确，请重试';
});
</script>
</body>
</html>`;

const server = http.createServer(async (req, res) => {
  try {
    const urlObj = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
    const pathname = urlObj.pathname;

    if (pathname === '/health') {
      return sendJson(res, 200, {
        status: 'ok',
        loaded_at: state.loadedAt,
        sample_active: state.sampleActive,
        private_active: state.privateActive,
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

    if (pathname === '/api/logout' && req.method === 'POST') {
      res.writeHead(200, {
        'Content-Type': 'application/json; charset=utf-8',
        'Set-Cookie': `${SESSION_COOKIE_NAME}=; Path=/; HttpOnly; Max-Age=0`,
      });
      return res.end(JSON.stringify({ ok: true }));
    }

    // All remaining routes require authentication
    const role = getAuthRole(req, urlObj);
    if (!role) {
      if (pathname === '/' || pathname === '/index.html') {
        res.writeHead(302, { Location: '/login' });
        return res.end();
      }
      return sendJson(res, 401, { error: 'Authentication required' });
    }
    const canAccessPrivate = role === 'admin';

    if ((pathname === '/' || pathname === '/index.html') && req.method === 'GET') {
      const html = fs.readFileSync(INDEX_HTML_PATH, 'utf8');
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
      return res.end(html);
    }

    if (pathname === '/api/admin/reload' && req.method === 'POST') {
      if (role !== 'admin') return sendJson(res, 403, { error: 'Admin role required' });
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
      return sendJson(res, 200, {
        loaded_at: state.loadedAt,
        role,
        can_access_private: canAccessPrivate,
        total_active: canAccessPrivate ? state.totalActive : state.sampleActive,
        sample_active: state.sampleActive,
        private_active: canAccessPrivate ? state.privateActive : 0,
        top_brands: state.brandCounts,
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

      const rawParsed = q ? parseQuery(q) : null;
      // In sentence mode (watching live WeChat chat text), extract ONLY automotive domain concepts
      // and ignore casual conversational residuals ("老板我给你发一下...的照片").
      // Require at least 1 automotive concept (excluding screenshot/private_photo) so casual chat stays silent.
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

      const matched = [];

      for (const item of state.items) {
        if (scope === 'sample' && item.scope !== 'sample') continue;
        if (scope === 'private' && item.scope !== 'private_family') continue;
        if (standaloneOnly && !item.standalone) continue;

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
        const mediaPrefix = isPriv ? '/media/private' : '/media/samples';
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

    // Authenticated media streaming
    const mSample = pathname.match(/^\/media\/samples\/(thumbs|previews)\/([0-9a-f]{16}\.jpg)$/i);
    if (mSample && req.method === 'GET') {
      return serveMediaFile(res, SAMPLES_ROOT, mSample[1], mSample[2]);
    }
    const mPrivate = pathname.match(/^\/media\/private\/(thumbs|previews)\/([0-9a-f]{16}\.jpg)$/i);
    if (mPrivate && req.method === 'GET') {
      if (!canAccessPrivate) return sendJson(res, 403, { error: 'Private media forbidden for staff token' });
      return serveMediaFile(res, PRIVATE_ROOT, mPrivate[1], mPrivate[2]);
    }

    return sendJson(res, 404, { error: 'Not found' });
  } catch (err) {
    console.error('Request error:', err);
    return sendJson(res, 500, { error: 'Internal server error' });
  }
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`[picture-api] listening on 0.0.0.0:${PORT}`);
});
