import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v2s1-test-'));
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

// Dummy JPEGs for owner
const sampleId1 = 'aaaaaaaaaaaaaaaa';
const sampleId2 = 'bbbbbbbbbbbbbbbb';
const privId1 = 'cccccccccccccccc';
fs.writeFileSync(path.join(samplesDir, 'thumbs', `${sampleId1}.jpg`), Buffer.from('JPG1'));
fs.writeFileSync(path.join(samplesDir, 'thumbs', `${sampleId2}.jpg`), Buffer.from('JPG2'));
fs.writeFileSync(path.join(privateDir, 'thumbs', `${privId1}.jpg`), Buffer.from('JPGP'));

fs.writeFileSync(
  catalogPath,
  JSON.stringify({
    items: [
      {
        id: sampleId1,
        scope: 'sample',
        pool: 'classified',
        folder: '2025新G',
        brand: '奔驰',
        model: 'G级',
        year: '2025',
        kit: '巴博斯',
        parts: ['前脸'],
        color: '黑',
        standalone: false,
        summary: '奔驰大G巴博斯黑武士',
        w: 1080,
        h: 1440,
        cap: '2026-01-01',
      },
      {
        id: sampleId2,
        scope: 'sample',
        pool: 'classified',
        folder: '库里南',
        brand: '劳斯莱斯',
        model: '库里南',
        year: '2024',
        kit: 'Mansory',
        parts: ['轮毂'],
        color: '白',
        standalone: false,
        summary: '劳斯莱斯库里南Mansory前杠',
        w: 1080,
        h: 1440,
        cap: '2026-01-02',
      },
      {
        id: privId1,
        scope: 'private_family',
        pool: 'private',
        folder: '私人相册',
        brand: '',
        model: '',
        year: '',
        kit: '',
        parts: [],
        color: '',
        standalone: false,
        summary: '周末公园合影',
        w: 1080,
        h: 1440,
        cap: '2026-01-03',
      },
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
const port = server.address().port;
const base = `http://127.0.0.1:${port}`;

async function reqJson(urlPath, { method = 'GET', token = '', body = null } = {}) {
  const headers = {};
  if (token) headers['X-API-Token'] = token;
  if (body) headers['Content-Type'] = 'application/json';
  const r = await fetch(`${base}${urlPath}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch {
    json = { raw: text };
  }
  return { status: r.status, json };
}

try {
  // 1. Health
  const h = await reqJson('/health');
  assert.equal(h.status, 200);
  assert.ok(h.json.version.startsWith('v2-stage'));
  assert.equal(h.json.sample_active, 2);
  assert.equal(h.json.private_active, 1);

  // 2. Enable legacy sample + private libraries for owner, then test folders + folder-scoped search
  await reqJson('/api/libraries/lib_legacy_samples', {
    method: 'PATCH',
    token: 'test_admin_secret_1234',
    body: { enabled: true },
  });
  await reqJson('/api/libraries/lib_legacy_private', {
    method: 'PATCH',
    token: 'test_admin_secret_1234',
    body: { enabled: true },
  });
  const f1 = await reqJson('/api/folders?scope=sample', { token: 'test_admin_secret_1234' });
  assert.equal(f1.status, 200);
  assert.equal(f1.json.total_items, 2);
  assert.equal(f1.json.folders.length, 2);

  const sFolder = await reqJson(`/api/search?scope=sample&folders=${encodeURIComponent('2025新G')}`, {
    token: 'test_admin_secret_1234',
  });
  assert.equal(sFolder.status, 200);
  assert.equal(sFolder.json.total, 1);
  assert.equal(sFolder.json.items[0].id, sampleId1);
  assert.deepEqual(sFolder.json.active_folders, ['2025新G']);

  // 3. Staff isolation
  const staffBind = await reqJson('/api/auth/bind-email', {
    method: 'POST',
    token: 'test_staff_secret_5678',
    body: { email: 'staff@example.com', password: 'password123' },
  });
  assert.equal(staffBind.status, 403);
  const staffInv = await reqJson('/api/admin/invites', { token: 'test_staff_secret_5678' });
  assert.equal(staffInv.status, 403);

  // 4. Owner binds email & logs in via email+password
  const bindRes = await reqJson('/api/auth/bind-email', {
    method: 'POST',
    token: 'test_admin_secret_1234',
    body: { email: 'Owner@Example.com', password: 'owner_pass_123', display_name: '老板' },
  });
  assert.equal(bindRes.status, 200);
  assert.equal(bindRes.json.user.email, 'owner@example.com');
  assert.equal(bindRes.json.user.is_owner, true);

  const loginOwner = await reqJson('/api/auth/login', {
    method: 'POST',
    body: { email: 'owner@example.com', password: 'owner_pass_123' },
  });
  assert.equal(loginOwner.status, 200);
  const ownerSessTok = loginOwner.json.token;
  assert.ok(ownerSessTok.startsWith('pmu_'));

  const ownerMe = await reqJson('/api/auth/me', { token: ownerSessTok });
  assert.equal(ownerMe.status, 200);
  assert.equal(ownerMe.json.total_items, 3);
  assert.equal(ownerMe.json.email, 'owner@example.com');

  // 5. Registration without invite code blocked
  const noInv = await reqJson('/api/auth/register', {
    method: 'POST',
    body: { email: 'alice@example.com', password: 'alice_pass_123' },
  });
  assert.equal(noInv.status, 403);

  // 6. Owner creates single-use invite, Alice registers
  const invCreate = await reqJson('/api/admin/invites', {
    method: 'POST',
    token: ownerSessTok,
    body: { note: 'Alice', max_uses: 1 },
  });
  assert.equal(invCreate.status, 201);
  const inviteCode = invCreate.json.invite.code;
  assert.match(inviteCode, /^QBB-[A-Z0-9]{4}-[A-Z0-9]{4}$/);

  const regAlice = await reqJson('/api/auth/register', {
    method: 'POST',
    body: { email: 'alice@example.com', password: 'alice_pass_123', invite_code: inviteCode },
  });
  assert.equal(regAlice.status, 201);
  const aliceTok = regAlice.json.token;
  const aliceUid = regAlice.json.user.user_id;
  assert.match(aliceUid, /^u_[0-9a-f]{12}$/);

  // 7. Single-use invite cannot be reused
  const regBob = await reqJson('/api/auth/register', {
    method: 'POST',
    body: { email: 'bob@example.com', password: 'bob_pass_123', invite_code: inviteCode },
  });
  assert.equal(regBob.status, 403);

  // 8. Strict cross-account isolation
  const aliceSearch0 = await reqJson('/api/search?scope=all', { token: aliceTok });
  assert.equal(aliceSearch0.status, 200);
  assert.equal(aliceSearch0.json.total, 0);

  const aliceStealOwner = await fetch(`${base}/media/samples/thumbs/${sampleId1}.jpg`, {
    headers: { 'X-API-Token': aliceTok },
  });
  assert.equal(aliceStealOwner.status, 403);

  const aliceStealPriv = await fetch(`${base}/media/private/thumbs/${privId1}.jpg`, {
    headers: { 'X-API-Token': aliceTok },
  });
  assert.equal(aliceStealPriv.status, 403);

  // 9. Alice's own isolated catalog + folder filter + cross-account media block
  const aliceLibs = await reqJson('/api/libraries', { token: aliceTok });
  const aliceLibId = aliceLibs.json.libraries[0].id;
  const aliceImg1 = '1111111111111111';
  const aliceImg2 = '2222222222222222';
  fs.writeFileSync(path.join(usersDir, 'libs', aliceLibId, 'thumbs', `${aliceImg1}.jpg`), Buffer.from('ALICE1'));
  fs.writeFileSync(path.join(usersDir, 'libs', aliceLibId, 'thumbs', `${aliceImg2}.jpg`), Buffer.from('ALICE2'));
  fs.writeFileSync(
    path.join(usersDir, 'libs', aliceLibId, 'catalog.json'),
    JSON.stringify({
      version: 3,
      library_id: aliceLibId,
      items: [
        { id: aliceImg1, scope: 'sample', folder: '客厅装修', summary: '白色沙发', w: 800, h: 600 },
        { id: aliceImg2, scope: 'sample', folder: '工作图', summary: '合同报价单', w: 800, h: 600 },
      ],
    })
  );
  const aliceFolders = await reqJson('/api/folders?scope=sample', { token: aliceTok });
  assert.equal(aliceFolders.status, 200);
  assert.equal(aliceFolders.json.total_items, 2);
  assert.equal(aliceFolders.json.folders.length, 2);

  const aliceScoped = await reqJson(`/api/search?scope=sample&folders=${encodeURIComponent('工作图')}`, {
    token: aliceTok,
  });
  assert.equal(aliceScoped.status, 200);
  assert.equal(aliceScoped.json.total, 1);
  assert.equal(aliceScoped.json.items[0].id, aliceImg2);

  // Owner still never sees Alice's items
  const ownerFolders = await reqJson('/api/folders?scope=all', { token: ownerSessTok });
  assert.equal(ownerFolders.json.folders.some((f) => f.name === '工作图'), false);

  const aliceOwnMedia = await fetch(`${base}/media/lib/${aliceLibId}/thumbs/${aliceImg1}.jpg`, {
    headers: { 'X-API-Token': aliceTok },
  });
  assert.equal(aliceOwnMedia.status, 200);
  assert.equal(await aliceOwnMedia.text(), 'ALICE1');

  const ownerStealAlice = await fetch(`${base}/media/lib/${aliceLibId}/thumbs/${aliceImg1}.jpg`, {
    headers: { 'X-API-Token': ownerSessTok },
  });
  assert.equal(ownerStealAlice.status, 403);

  // 10. Logout invalidates session immediately
  const lo = await reqJson('/api/auth/logout', { method: 'POST', token: aliceTok });
  assert.equal(lo.status, 200);
  const afterLo = await reqJson('/api/auth/me', { token: aliceTok });
  assert.equal(afterLo.status, 401);

  console.log('ALL_V2_STAGE1_API_TESTS_PASSED=10/10');
} finally {
  server.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
