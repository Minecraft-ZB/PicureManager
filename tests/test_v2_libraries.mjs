import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v2libs-test-'));
const samplesDir = path.join(tmpDir, 'samples');
const privateDir = path.join(tmpDir, 'private');
const usersDir = path.join(tmpDir, 'users');
const apkDir = path.join(tmpDir, 'apk');
const catalogPath = path.join(tmpDir, 'catalog.json');

fs.mkdirSync(path.join(samplesDir, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesDir, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateDir, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateDir, 'previews'), { recursive: true });
fs.mkdirSync(usersDir, { recursive: true });
fs.mkdirSync(apkDir, { recursive: true });

const legSample1 = 'aaaaaaaaaaaaaaaa';
const legSample2 = 'bbbbbbbbbbbbbbbb';
const legPriv1 = 'cccccccccccccccc';
fs.writeFileSync(path.join(samplesDir, 'thumbs', `${legSample1}.jpg`), Buffer.from('LEG1'));
fs.writeFileSync(path.join(samplesDir, 'thumbs', `${legSample2}.jpg`), Buffer.from('LEG2'));
fs.writeFileSync(path.join(privateDir, 'thumbs', `${legPriv1}.jpg`), Buffer.from('LEGP'));

fs.writeFileSync(
  catalogPath,
  JSON.stringify({
    items: [
      { id: legSample1, scope: 'sample', folder: '科迈罗', summary: '雪佛兰科迈罗ZL1', w: 1000, h: 1000 },
      { id: legSample2, scope: 'sample', folder: '库里南', summary: '库里南Mansory', w: 1000, h: 1000 },
      { id: legPriv1, scope: 'private_family', folder: '私密', summary: '合影', w: 1000, h: 1000 },
    ],
  })
);

process.env.PM_API_TOKEN = 'test_admin_secret_1234';
process.env.PM_STAFF_TOKEN = 'test_staff_secret_5678';
process.env.SAMPLES_ROOT = samplesDir;
process.env.PRIVATE_ROOT = privateDir;
process.env.USERS_ROOT = usersDir;
process.env.APK_ROOT = apkDir;
process.env.CATALOG_PATH = catalogPath;

const { createAppServer } = await import('../services/picture-api/server.mjs');
const server = createAppServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const base = `http://127.0.0.1:${server.address().port}`;
const OWNER_TOK = 'test_admin_secret_1234';

function sha256Hex(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

async function reqJson(p, { method = 'GET', token = '', body = null } = {}) {
  const headers = {};
  if (token) headers['X-API-Token'] = token;
  if (body) headers['Content-Type'] = 'application/json';
  const r = await fetch(`${base}${p}`, { method, headers, body: body ? JSON.stringify(body) : undefined });
  return { status: r.status, json: await r.json() };
}

try {
  // 1. Owner starts clean (legacy libraries default OFF so new account isn't forced onto old catalog!)
  const initSearch = await reqJson('/api/search?scope=all', { token: OWNER_TOK });
  assert.equal(initSearch.status, 200);
  assert.equal(initSearch.json.total, 0);

  const libs0 = await reqJson('/api/libraries', { token: OWNER_TOK });
  assert.equal(libs0.status, 200);
  assert.equal(libs0.json.libraries.length, 3);
  const legSampleLib = libs0.json.libraries.find((l) => l.id === 'lib_legacy_samples');
  assert.equal(legSampleLib.enabled, false);
  assert.equal(legSampleLib.item_count, 2);

  // 2. Owner toggles legacy samples ON -> sees 2 items -> OFF -> sees 0
  const enLeg = await reqJson('/api/libraries/lib_legacy_samples', {
    method: 'PATCH',
    token: OWNER_TOK,
    body: { enabled: true },
  });
  assert.equal(enLeg.status, 200);
  assert.equal((await reqJson('/api/search?scope=sample', { token: OWNER_TOK })).json.total, 2);

  await reqJson('/api/libraries/lib_legacy_samples', {
    method: 'PATCH',
    token: OWNER_TOK,
    body: { enabled: false },
  });
  assert.equal((await reqJson('/api/search?scope=sample', { token: OWNER_TOK })).json.total, 0);

  // 3. Create brand-new custom library & upload lossless PNG + MP4 into it
  const createLib = await reqJson('/api/libraries', {
    method: 'POST',
    token: OWNER_TOK,
    body: { name: '2026新品库', set_upload_target: true },
  });
  assert.equal(createLib.status, 201);
  const newLibId = createLib.json.library.id;
  assert.equal(createLib.json.library.is_upload_target, true);

  const pngBuf = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47]), crypto.randomBytes(2048)]);
  const pngSha = sha256Hex(pngBuf);
  const upPng = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': OWNER_TOK,
      'X-Library-Id': newLibId,
      'X-File-Sha256': pngSha,
      'X-Folder': encodeURIComponent('碳纤维'),
      'X-Filename': encodeURIComponent('front_lip.png'),
      'X-Mime-Type': 'image/png',
    },
    body: pngBuf,
  });
  assert.equal(upPng.status, 201);
  const pngJson = await upPng.json();
  assert.equal(pngJson.library_id, newLibId);
  assert.equal(pngJson.item.can_delete, true);
  assert.equal(pngJson.item.library_name, '2026新品库');

  // Upload thumb too
  const thBuf = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), crypto.randomBytes(128)]);
  const upTh = await fetch(`${base}${pngJson.thumb_upload_url}`, {
    method: 'POST',
    headers: { 'X-API-Token': OWNER_TOK, 'Content-Type': 'image/jpeg' },
    body: thBuf,
  });
  assert.equal(upTh.status, 200);

  // 4. Register Alice (starts with 0 legacy libraries, isolated!)
  const inv = await reqJson('/api/admin/invites', { method: 'POST', token: OWNER_TOK, body: { note: 'Alice' } });
  const regAlice = await reqJson('/api/auth/register', {
    method: 'POST',
    body: { email: 'alice@test.local', password: 'password123', invite_code: inv.json.invite.code },
  });
  assert.equal(regAlice.status, 201);
  const aliceTok = regAlice.json.token;
  const aliceUid = regAlice.json.user.user_id;

  const aliceLibs0 = await reqJson('/api/libraries', { token: aliceTok });
  assert.equal(aliceLibs0.json.libraries.length, 1);
  assert.equal(aliceLibs0.json.libraries[0].name, '我的图库');

  // Alice cannot access Owner's new library before sharing
  const stealRes = await fetch(`${base}${pngJson.item.original_url}`, { headers: { 'X-API-Token': aliceTok } });
  assert.equal(stealRes.status, 403);

  // 5. Owner shares '2026新品库' to Alice (read-only)
  const shareRes = await reqJson(`/api/libraries/${newLibId}/shares`, {
    method: 'POST',
    token: OWNER_TOK,
    body: { email: 'alice@test.local', permission: 'read' },
  });
  assert.equal(shareRes.status, 200);

  const aliceSearch = await reqJson('/api/search', { token: aliceTok });
  assert.equal(aliceSearch.json.total, 1);
  assert.equal(aliceSearch.json.items[0].id, pngJson.id);
  assert.equal(aliceSearch.json.items[0].can_delete, false);

  // Alice downloads shared lossless PNG bit-exact!
  const aliceDl = await fetch(`${base}${pngJson.item.original_url}`, { headers: { 'X-API-Token': aliceTok } });
  assert.equal(aliceDl.status, 200);
  assert.equal(sha256Hex(Buffer.from(await aliceDl.arrayBuffer())), pngSha);

  // Alice (read-only) cannot delete Owner's image
  const aliceDelTry = await reqJson(`/api/libraries/${newLibId}/items/${pngJson.id}`, {
    method: 'DELETE',
    token: aliceTok,
  });
  assert.equal(aliceDelTry.status, 403);

  // 6. Alice disables the shared library for herself -> Owner still sees it!
  await reqJson(`/api/libraries/${newLibId}`, { method: 'PATCH', token: aliceTok, body: { enabled: false } });
  assert.equal((await reqJson('/api/search', { token: aliceTok })).json.total, 0);
  assert.equal((await reqJson('/api/search', { token: OWNER_TOK })).json.total, 1);

  // 7. Sharing legacy private library MUST be blocked with 403!
  const privShare = await reqJson('/api/libraries/lib_legacy_private/shares', {
    method: 'POST',
    token: OWNER_TOK,
    body: { email: 'alice@test.local', permission: 'read' },
  });
  assert.equal(privShare.status, 403);

  // 8. Sharing legacy samples works & revoking immediately cuts access!
  const legShare = await reqJson('/api/libraries/lib_legacy_samples/shares', {
    method: 'POST',
    token: OWNER_TOK,
    body: { email: 'alice@test.local', permission: 'read' },
  });
  assert.equal(legShare.status, 200);
  const aliceLegMedia = await fetch(`${base}/media/samples/thumbs/${legSample1}.jpg`, {
    headers: { 'X-API-Token': aliceTok },
  });
  assert.equal(aliceLegMedia.status, 200);

  await reqJson(`/api/libraries/lib_legacy_samples/shares/${aliceUid}`, { method: 'DELETE', token: OWNER_TOK });
  const aliceLegAfterRevoke = await fetch(`${base}/media/samples/thumbs/${legSample1}.jpg`, {
    headers: { 'X-API-Token': aliceTok },
  });
  assert.equal(aliceLegAfterRevoke.status, 403);

  // 9. Owner deletes single uploaded PNG -> physical files deleted from disk!
  const origFileOnDisk = path.join(usersDir, 'libs', newLibId, 'originals', `${pngJson.id}.png`);
  const thumbFileOnDisk = path.join(usersDir, 'libs', newLibId, 'thumbs', `${pngJson.id}.jpg`);
  assert.equal(fs.existsSync(origFileOnDisk), true);
  assert.equal(fs.existsSync(thumbFileOnDisk), true);

  const delPng = await reqJson(`/api/libraries/${newLibId}/items/${pngJson.id}`, {
    method: 'DELETE',
    token: OWNER_TOK,
  });
  assert.equal(delPng.status, 200);
  assert.equal(fs.existsSync(origFileOnDisk), false);
  assert.equal(fs.existsSync(thumbFileOnDisk), false);
  assert.equal((await reqJson('/api/search', { token: OWNER_TOK })).json.total, 0);

  // 10. Owner deletes a legacy catalog item -> hidden via persistent tombstone, source file untouched!
  await reqJson('/api/libraries/lib_legacy_samples', { method: 'PATCH', token: OWNER_TOK, body: { enabled: true } });
  const delLeg = await reqJson(`/api/libraries/lib_legacy_samples/items/${legSample1}`, {
    method: 'DELETE',
    token: OWNER_TOK,
  });
  assert.equal(delLeg.status, 200);
  assert.equal((await reqJson('/api/search?scope=sample', { token: OWNER_TOK })).json.total, 1);
  assert.equal(fs.existsSync(path.join(samplesDir, 'thumbs', `${legSample1}.jpg`)), true);

  // 11. Owner deletes custom library '2026新品库' -> disk directory completely gone!
  const delLib = await reqJson(`/api/libraries/${newLibId}`, { method: 'DELETE', token: OWNER_TOK });
  assert.equal(delLib.status, 200);
  assert.equal(fs.existsSync(path.join(usersDir, 'libs', newLibId)), false);

  console.log('ALL_V2_MULTI_LIBRARY_TESTS_PASSED=11/11');
} finally {
  server.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
