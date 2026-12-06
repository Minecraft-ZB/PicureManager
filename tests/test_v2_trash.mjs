import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v2-trash-test-'));
const usersRoot = path.join(tmpRoot, 'users');
const samplesRoot = path.join(tmpRoot, 'samples');
const privateRoot = path.join(tmpRoot, 'private');
const catalogDir = path.join(tmpRoot, 'catalog');

fs.mkdirSync(path.join(samplesRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'previews'), { recursive: true });
fs.mkdirSync(catalogDir, { recursive: true });

// Dummy legacy sample image & thumb
const legacySampleId = 'aaaa111122223333';
const fakeJpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(128, 0x42), Buffer.from([0xff, 0xd9])]);
fs.writeFileSync(path.join(samplesRoot, 'thumbs', `${legacySampleId}.jpg`), fakeJpeg);
fs.writeFileSync(path.join(samplesRoot, 'previews', `${legacySampleId}.jpg`), fakeJpeg);

const catalogPath = path.join(catalogDir, 'search_catalog.json');
fs.writeFileSync(
  catalogPath,
  JSON.stringify({
    items: [
      {
        id: legacySampleId,
        scope: 'sample',
        folder: '库里南',
        brand: '劳斯莱斯',
        model: '库里南',
        summary: '库里南经典实拍',
        cap: '2026-01-01',
      },
    ],
  }),
  'utf8'
);

process.env.PM_API_TOKEN = 'test-owner-token-trash-9999';
process.env.PM_STAFF_TOKEN = 'test-staff-token-trash-8888';
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = catalogPath;
process.env.APK_ROOT = path.join(tmpRoot, 'apk');

const { createAppServer } = await import('../services/picture-api/server.mjs');
const { UsersStore, TRASH_RETENTION_DAYS } = await import('../services/picture-api/users_store.mjs');

const server = createAppServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const port = server.address().port;
const baseUrl = `http://127.0.0.1:${port}`;
const ownerHeaders = { 'X-API-Token': process.env.PM_API_TOKEN };

async function api(method, urlPath, { headers = ownerHeaders, json = null, rawBody = null } = {}) {
  const h = { ...headers };
  let body = rawBody;
  if (json !== null) {
    h['Content-Type'] = 'application/json';
    body = JSON.stringify(json);
  }
  const r = await fetch(`${baseUrl}${urlPath}`, { method, headers: h, body });
  const text = await r.text();
  let data = null;
  try { data = JSON.parse(text); } catch { data = text; }
  return { status: r.status, data, headers: r.headers };
}

try {
  // 1. Create clean test library + register second user (Bob) for ACL check
  const cLib = await api('POST', '/api/libraries', {
    json: { name: '回收站测试库', enabled: true, is_upload_target: true },
  });
  assert.equal(cLib.status, 201);
  const libId = cLib.data.library.id;

  const inv = await api('POST', '/api/admin/invites', { json: { note: 'bob', max_uses: 1 } });
  const regBob = await api('POST', '/api/auth/register', {
    headers: {},
    json: { email: 'bob-trash@example.com', password: 'password123', invite_code: inv.data.invite.code },
  });
  assert.equal(regBob.status, 201);
  const bobHeaders = { 'X-API-Token': regBob.data.token };

  // 2. Upload lossless PNG + thumb into libId
  const pngBytes = Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    crypto.randomBytes(2048),
  ]);
  const pngSha = crypto.createHash('sha256').update(pngBytes).digest('hex');

  const up = await api('POST', '/api/sync/upload', {
    headers: {
      ...ownerHeaders,
      'X-Library-Ids': libId,
      'X-Filename': encodeURIComponent('sunset_test.png'),
      'X-Folder': encodeURIComponent('测试目录'),
      'X-Mime-Type': 'image/png',
      'X-File-Sha256': pngSha,
    },
    rawBody: pngBytes,
  });
  assert.equal(up.status, 201);
  const assetId = up.data.id;

  const upThumb = await api('POST', `/api/sync/thumb?id=${assetId}&library_ids=${libId}`, {
    headers: { ...ownerHeaders, 'Content-Type': 'image/jpeg' },
    rawBody: fakeJpeg,
  });
  assert.equal(upThumb.status, 200);

  // 3. Soft-delete item -> must enter 30-day Recycle Bin & disappear immediately from search
  const del = await api('DELETE', `/api/libraries/${libId}/items/${assetId}`);
  assert.equal(del.status, 200);
  assert.equal(del.data.mode, 'moved_to_trash');
  assert.equal(del.data.retention_days, 30);
  assert.ok(del.data.trash_id.startsWith('tr_'));
  const trashId = del.data.trash_id;

  const searchAfterDel = await api('GET', `/api/search?library_id=${libId}`);
  assert.equal(searchAfterDel.data.total, 0);

  const trashList = await api('GET', '/api/trash');
  assert.equal(trashList.status, 200);
  assert.equal(trashList.data.retention_days, 30);
  assert.equal(trashList.data.total, 1);
  assert.equal(trashList.data.items[0].trash_id, trashId);
  assert.equal(trashList.data.items[0].days_left, 30);
  assert.equal(trashList.data.items[0].orig_name, 'sunset_test.png');

  // Stats & /api/auth/me should report trash_count=1
  const meAfterDel = await api('GET', '/api/auth/me');
  assert.equal(meAfterDel.data.trash_count, 1);
  assert.equal(meAfterDel.data.trash_retention_days, 30);

  // 4. Recycle Bin ACL isolation: Owner gets 200 on thumb/original; Bob gets 403 & empty trash list
  const ownerThumb = await fetch(`${baseUrl}/api/trash/${trashId}/thumb`, { headers: ownerHeaders });
  assert.equal(ownerThumb.status, 200);
  const ownerOrig = await fetch(`${baseUrl}/api/trash/${trashId}/original`, { headers: ownerHeaders });
  assert.equal(ownerOrig.status, 200);
  const trashedOrigBuf = Buffer.from(await ownerOrig.arrayBuffer());
  assert.equal(crypto.createHash('sha256').update(trashedOrigBuf).digest('hex'), pngSha);

  const bobTrashList = await api('GET', '/api/trash', { headers: bobHeaders });
  assert.equal(bobTrashList.data.total, 0);
  const bobThumb = await fetch(`${baseUrl}/api/trash/${trashId}/thumb`, { headers: bobHeaders });
  assert.equal(bobThumb.status, 403);
  const bobRestore = await api('POST', `/api/trash/${trashId}/restore`, { headers: bobHeaders });
  assert.equal(bobRestore.status, 403);

  // 5. Restore from Recycle Bin -> returns lossless byte-for-byte original & thumb to libId
  const restore = await api('POST', `/api/trash/${trashId}/restore`);
  assert.equal(restore.status, 200);
  assert.equal(restore.data.restored_library_id, libId);

  const searchAfterRestore = await api('GET', `/api/search?library_id=${libId}`);
  assert.equal(searchAfterRestore.data.total, 1);
  const restoredOrigResp = await fetch(`${baseUrl}${searchAfterRestore.data.items[0].original_url}`, { headers: ownerHeaders });
  assert.equal(restoredOrigResp.status, 200);
  const restoredBuf = Buffer.from(await restoredOrigResp.arrayBuffer());
  assert.equal(crypto.createHash('sha256').update(restoredBuf).digest('hex'), pngSha);

  const trashAfterRestore = await api('GET', '/api/trash');
  assert.equal(trashAfterRestore.data.total, 0);

  // 6. Legacy sample soft-delete -> hidden from search -> visible in trash -> restored back to legacy search
  await api('PATCH', '/api/libraries/lib_legacy_samples', { json: { enabled: true } });
  const legBefore = await api('GET', '/api/search?library_id=lib_legacy_samples');
  assert.equal(legBefore.data.total, 1);

  const legDel = await api('DELETE', `/api/libraries/lib_legacy_samples/items/${legacySampleId}`);
  assert.equal(legDel.status, 200);
  assert.equal(legDel.data.mode, 'moved_to_trash');
  const legTrashId = legDel.data.trash_id;

  const legAfterDel = await api('GET', '/api/search?library_id=lib_legacy_samples');
  assert.equal(legAfterDel.data.total, 0);

  const legTrashThumb = await fetch(`${baseUrl}/api/trash/${legTrashId}/thumb`, { headers: ownerHeaders });
  assert.equal(legTrashThumb.status, 200);

  const legRestore = await api('POST', `/api/trash/${legTrashId}/restore`);
  assert.equal(legRestore.status, 200);
  const legAfterRestore = await api('GET', '/api/search?library_id=lib_legacy_samples');
  assert.equal(legAfterRestore.data.total, 1);

  // 7. Batch delete + Manual permanent delete physically removes disk files & frees space
  const batchDel = await api('POST', '/api/items/delete', {
    json: { items: [{ library_id: libId, item_id: assetId }] },
  });
  assert.equal(batchDel.status, 200);
  assert.equal(batchDel.data.deleted, 1);
  assert.equal(batchDel.data.retention_days, 30);
  const tid2 = batchDel.data.trash_ids[0];
  const trashDir2 = path.join(usersRoot, 'trash_files', tid2);
  assert.equal(fs.existsSync(trashDir2), true);

  const permDel = await api('DELETE', `/api/trash/${tid2}`);
  assert.equal(permDel.status, 200);
  assert.equal(fs.existsSync(trashDir2), false);
  const trashAfterPerm = await api('GET', '/api/trash');
  assert.equal(trashAfterPerm.data.total, 0);

  // 8. Deterministic 30-day expiry purge verification (unit-level check on UsersStore with simulated clock +31 days)
  const expRoot = path.join(tmpRoot, 'expiry-store');
  const expStore = new UsersStore(expRoot);
  const ownerAuth = { userId: 'owner', role: 'admin', isOwner: true };
  const c2 = expStore.createLibrary(ownerAuth, { name: '过期测试库', enabled: true, isUploadTarget: true });
  assert.equal(c2.ok, true);
  const expLib = c2.library;
  const expLibDir = expStore.ensureCustomLibDirs(expLib.id);
  const dummyId = 'bbbb111122223333';
  fs.writeFileSync(path.join(expLibDir, 'originals', `${dummyId}.png`), pngBytes);
  expStore.upsertUploadedAsset(expLib, 'owner', {
    id: dummyId,
    sha256: pngSha,
    folder: '到期测',
    orig_name: 'expire_me.png',
    ext: 'png',
    mime: 'image/png',
    media_kind: 'image',
    size_bytes: pngBytes.length,
  });

  const t0 = Date.parse('2026-12-06T00:00:00Z');
  const dExp = expStore.deleteItemFromLibrary(ownerAuth, expLib.id, dummyId, null, t0);
  assert.equal(dExp.ok, true);
  const expTrashDir = path.join(expRoot, 'trash_files', dExp.trash_id);
  assert.equal(fs.existsSync(expTrashDir), true);

  // At day 29 -> MUST still exist with days_left = 1
  const atDay29 = t0 + (TRASH_RETENTION_DAYS - 1) * 24 * 60 * 60 * 1000;
  const listDay29 = expStore.listTrash(ownerAuth, atDay29);
  assert.equal(listDay29.total, 1);
  assert.equal(listDay29.items[0].days_left, 1);
  assert.equal(fs.existsSync(expTrashDir), true);

  // At day 30 + 1 second -> MUST auto-purge from trash.json AND physically delete from disk!
  const atDay30Plus = t0 + TRASH_RETENTION_DAYS * 24 * 60 * 60 * 1000 + 1000;
  const listDay30 = expStore.listTrash(ownerAuth, atDay30Plus);
  assert.equal(listDay30.total, 0);
  assert.equal(fs.existsSync(expTrashDir), false);
  assert.equal(expStore.getUserUsedBytes('owner'), 0);
  expStore.close();

  console.log('ALL_V2_TRASH_TESTS_PASSED=8/8');
} finally {
  server.close();
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}
