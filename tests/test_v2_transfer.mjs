import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v2-transfer-test-'));
const usersRoot = path.join(tmpRoot, 'users');
const samplesRoot = path.join(tmpRoot, 'samples');
const privateRoot = path.join(tmpRoot, 'private');
const catalogDir = path.join(tmpRoot, 'catalog');

fs.mkdirSync(path.join(samplesRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'previews'), { recursive: true });
fs.mkdirSync(catalogDir, { recursive: true });

const legSample1 = '1111aaaa2222bbbb';
const legSample2 = '3333cccc4444dddd';
const legPriv1 = '5555eeee6666ffff';
const fakeJpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(256, 0x55), Buffer.from([0xff, 0xd9])]);

for (const id of [legSample1, legSample2]) {
  fs.writeFileSync(path.join(samplesRoot, 'thumbs', `${id}.jpg`), fakeJpeg);
  fs.writeFileSync(path.join(samplesRoot, 'previews', `${id}.jpg`), fakeJpeg);
}
fs.writeFileSync(path.join(privateRoot, 'thumbs', `${legPriv1}.jpg`), fakeJpeg);
fs.writeFileSync(path.join(privateRoot, 'previews', `${legPriv1}.jpg`), fakeJpeg);

const catalogPath = path.join(catalogDir, 'search_catalog.json');
fs.writeFileSync(
  catalogPath,
  JSON.stringify({
    items: [
      { id: legSample1, scope: 'sample', folder: '库里南', brand: '劳斯莱斯', model: '库里南', summary: '库里南曼索里前杠', cap: '2026-01-01' },
      { id: legSample2, scope: 'sample', folder: '大G', brand: '奔驰', model: 'G63', summary: '奔驰大G宽体套件', cap: '2026-01-02' },
      { id: legPriv1, scope: 'private_family', folder: '家人', summary: '周末海边合影', cap: '2026-01-03' },
    ],
  }),
  'utf8'
);

process.env.PM_API_TOKEN = 'test-owner-token-transfer-9999';
process.env.PM_STAFF_TOKEN = 'test-staff-token-transfer-8888';
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = catalogPath;
process.env.APK_ROOT = path.join(tmpRoot, 'apk');

const { createAppServer } = await import('../services/picture-api/server.mjs');
const server = createAppServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const baseUrl = `http://127.0.0.1:${server.address().port}`;
const ownerHeaders = { 'X-API-Token': process.env.PM_API_TOKEN };

async function api(method, p, { headers = ownerHeaders, json = null, raw = null } = {}) {
  const h = { ...headers };
  let body = raw;
  if (json !== null) {
    h['Content-Type'] = 'application/json';
    body = JSON.stringify(json);
  }
  const r = await fetch(`${baseUrl}${p}`, { method, headers: h, body });
  const text = await r.text();
  let data = text;
  try { data = JSON.parse(text); } catch {}
  return { status: r.status, data };
}

try {
  // 1. Equal rights: legacy_samples & legacy_private report can_upload=true, shareable=true, and populated cover_urls
  const libs0 = (await api('GET', '/api/libraries')).data.libraries;
  const legS = libs0.find((l) => l.id === 'lib_legacy_samples');
  const legP = libs0.find((l) => l.id === 'lib_legacy_private');
  assert.equal(legS.can_upload, true);
  assert.equal(legP.can_upload, true);
  assert.equal(legS.shareable, true);
  assert.equal(legP.shareable, true);
  assert.equal(legS.cover_urls.length, 2);
  assert.equal(legP.cover_urls.length, 1);

  // 2. Toggle BOTH legacy_samples & legacy_private as upload targets (equal rights!)
  const pS = await api('PATCH', '/api/libraries/lib_legacy_samples', { json: { is_upload_target: true } });
  const pP = await api('PATCH', '/api/libraries/lib_legacy_private', { json: { is_upload_target: true } });
  assert.equal(pS.status, 200);
  assert.equal(pP.status, 200);
  assert.equal(pS.data.library.is_upload_target, true);
  assert.equal(pP.data.library.is_upload_target, true);

  // 3. Upload lossless PNG directly into BOTH legacy_samples and legacy_private!
  const pngBytes = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), crypto.randomBytes(1024)]);
  const pngSha = crypto.createHash('sha256').update(pngBytes).digest('hex');
  const up = await api('POST', '/api/sync/upload', {
    headers: {
      ...ownerHeaders,
      'X-Library-Ids': 'lib_legacy_samples,lib_legacy_private',
      'X-Filename': encodeURIComponent('new_in_legacy.png'),
      'X-Folder': encodeURIComponent('新拍'),
      'X-Mime-Type': 'image/png',
      'X-File-Sha256': pngSha,
    },
    raw: pngBytes,
  });
  assert.equal(up.status, 201);
  assert.deepEqual(up.data.library_ids, ['lib_legacy_samples', 'lib_legacy_private']);
  const newAssetId = up.data.id;

  // Verify lossless media serving from /media/lib/lib_legacy_private/originals/...
  const dlPriv = await fetch(`${baseUrl}/media/lib/lib_legacy_private/originals/${newAssetId}.png`, { headers: ownerHeaders });
  assert.equal(dlPriv.status, 200);
  assert.equal(crypto.createHash('sha256').update(Buffer.from(await dlPriv.arrayBuffer())).digest('hex'), pngSha);

  // 4. Browsing lib_legacy_private via ?library_id=lib_legacy_private (without scope param) shows ALL items (legacy + newly uploaded!)
  const privItems = await api('GET', '/api/search?library_id=lib_legacy_private');
  assert.equal(privItems.status, 200);
  assert.equal(privItems.data.total, 2);

  // 5. Soft-delete newly uploaded item inside lib_legacy_private -> enters 30d trash -> restores right back into lib_legacy_private!
  const delPriv = await api('DELETE', `/api/libraries/lib_legacy_private/items/${newAssetId}`);
  assert.equal(delPriv.status, 200);
  assert.equal(delPriv.data.mode, 'moved_to_trash');
  assert.equal((await api('GET', '/api/search?library_id=lib_legacy_private')).data.total, 1);

  const restPriv = await api('POST', `/api/trash/${delPriv.data.trash_id}/restore`);
  assert.equal(restPriv.status, 200);
  assert.equal(restPriv.data.restored_library_id, 'lib_legacy_private');
  assert.equal((await api('GET', '/api/search?library_id=lib_legacy_private')).data.total, 2);

  // 6. Copy legacy sample base item into custom LibA -> keeps metadata & keeps source intact!
  const libA = (await api('POST', '/api/libraries', { json: { name: '目标仓A', enabled: true } })).data.library;
  const libB = (await api('POST', '/api/libraries', { json: { name: '目标仓B', enabled: true } })).data.library;

  const cpRes = await api('POST', '/api/items/transfer', {
    json: {
      action: 'copy',
      items: [{ library_id: 'lib_legacy_samples', item_id: legSample1 }],
      target_library_ids: [libA.id],
    },
  });
  assert.equal(cpRes.status, 200);
  assert.equal(cpRes.data.transferred, 1);

  const libASearch = await api('GET', `/api/search?library_id=${libA.id}`);
  assert.equal(libASearch.data.total, 1);
  assert.equal(libASearch.data.items[0].brand, '劳斯莱斯');
  assert.equal(libASearch.data.items[0].model, '库里南');
  // Original still present in lib_legacy_samples (2 legacy + 1 uploaded = 3)
  assert.equal((await api('GET', '/api/search?library_id=lib_legacy_samples')).data.total, 3);

  // 7. Move item from LibA -> LibB (source removed, dest populated, ZERO trash entries created!)
  const mvRes = await api('POST', '/api/items/transfer', {
    json: {
      action: 'move',
      items: [{ library_id: libA.id, item_id: legSample1 }],
      target_library_ids: [libB.id],
    },
  });
  assert.equal(mvRes.status, 200);
  assert.equal(mvRes.data.transferred, 1);
  assert.equal((await api('GET', `/api/search?library_id=${libA.id}`)).data.total, 0);
  assert.equal((await api('GET', `/api/search?library_id=${libB.id}`)).data.total, 1);
  assert.equal((await api('GET', '/api/trash')).data.total, 0);

  // 8. Move legacy base item (legSample2) from lib_legacy_samples -> LibA (vanishes from legacy, appears in LibA, source preview untouched!)
  const mvLeg = await api('POST', '/api/items/transfer', {
    json: {
      action: 'move',
      items: [{ library_id: 'lib_legacy_samples', item_id: legSample2 }],
      target_library_ids: [libA.id],
    },
  });
  assert.equal(mvLeg.status, 200);
  assert.equal(mvLeg.data.transferred, 1);
  assert.equal((await api('GET', `/api/search?library_id=${libA.id}`)).data.total, 1);
  assert.equal((await api('GET', '/api/search?library_id=lib_legacy_samples')).data.total, 2);
  assert.equal(fs.existsSync(path.join(samplesRoot, 'previews', `${legSample2}.jpg`)), true);

  // 9. Read-only collaborator can COPY out of shared lib into own lib, but CANNOT MOVE out of read-only shared lib!
  const inv = await api('POST', '/api/admin/invites', { json: { note: 'ro-user', max_uses: 1 } });
  const regRo = await api('POST', '/api/auth/register', {
    headers: {},
    json: { email: 'ro-transfer@example.com', password: 'password123', invite_code: inv.data.invite.code },
  });
  const roHeaders = { 'X-API-Token': regRo.data.token };
  const roOwnLib = (await api('GET', '/api/libraries', { headers: roHeaders })).data.libraries[0];

  await api('POST', `/api/libraries/${libB.id}/shares`, { json: { email: 'ro-transfer@example.com', permission: 'read' } });

  const roMoveFail = await api('POST', '/api/items/transfer', {
    headers: roHeaders,
    json: { action: 'move', items: [{ library_id: libB.id, item_id: legSample1 }], target_library_ids: [roOwnLib.id] },
  });
  assert.equal(roMoveFail.data.ok, false);
  assert.equal(roMoveFail.data.failed, 1);

  const roCopyOk = await api('POST', '/api/items/transfer', {
    headers: roHeaders,
    json: { action: 'copy', items: [{ library_id: libB.id, item_id: legSample1 }], target_library_ids: [roOwnLib.id] },
  });
  assert.equal(roCopyOk.status, 200);
  assert.equal(roCopyOk.data.transferred, 1);
  assert.equal((await api('GET', `/api/search?library_id=${roOwnLib.id}`, { headers: roHeaders })).data.total, 1);

  console.log('ALL_V2_TRANSFER_AND_EQUAL_RIGHTS_TESTS_PASSED=9/9');
} finally {
  server.close();
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}
