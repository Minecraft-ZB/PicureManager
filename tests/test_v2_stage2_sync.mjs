import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v2s2-test-'));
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
fs.writeFileSync(catalogPath, JSON.stringify({ items: [] }));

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

function sha256Hex(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

async function jsonReq(p, { method = 'GET', token = '', body = null } = {}) {
  const headers = {};
  if (token) headers['X-API-Token'] = token;
  if (body) headers['Content-Type'] = 'application/json';
  const r = await fetch(`${base}${p}`, {
    method,
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: r.status, json: await r.json() };
}

try {
  // Create invite & register Alice
  const inv = await jsonReq('/api/admin/invites', {
    method: 'POST',
    token: 'test_admin_secret_1234',
    body: { note: 'Alice', max_uses: 1 },
  });
  assert.equal(inv.status, 201);
  const reg = await jsonReq('/api/auth/register', {
    method: 'POST',
    body: { email: 'alice@test.local', password: 'password123', invite_code: inv.json.invite.code },
  });
  assert.equal(reg.status, 201);
  const aliceTok = reg.json.token;

  // 1. Lossless PNG upload + bit-exact download check
  const pngBytes = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), crypto.randomBytes(4096)]);
  const pngSha = sha256Hex(pngBytes);
  const upPng = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': aliceTok,
      'X-File-Sha256': pngSha,
      'X-Folder': encodeURIComponent('设计原图'),
      'X-Filename': encodeURIComponent('碳纤维细节.png'),
      'X-Mime-Type': 'image/png',
      'X-Width': '2400',
      'X-Height': '1800',
    },
    body: pngBytes,
  });
  assert.equal(upPng.status, 201);
  const upPngJson = await upPng.json();
  assert.equal(upPngJson.ok, true);
  assert.equal(upPngJson.deduplicated, false);
  assert.equal(upPngJson.item.ext, 'png');
  assert.equal(upPngJson.item.mime, 'image/png');
  assert.equal(upPngJson.item.media_kind, 'image');
  assert.equal(upPngJson.item.size_bytes, pngBytes.length);

  // Upload tiny JPEG thumbnail separately
  const thumbBytes = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(256)]);
  const upThumb = await fetch(`${base}${upPngJson.thumb_upload_url}`, {
    method: 'POST',
    headers: { 'X-API-Token': aliceTok, 'Content-Type': 'image/jpeg' },
    body: thumbBytes,
  });
  assert.equal(upThumb.status, 200);

  // Download lossless PNG and verify 100% bit-exact SHA-256!
  const dlPng = await fetch(`${base}${upPngJson.item.original_url}`, {
    headers: { 'X-API-Token': aliceTok },
  });
  assert.equal(dlPng.status, 200);
  assert.equal(dlPng.headers.get('content-type'), 'image/png');
  const dlPngBuf = Buffer.from(await dlPng.arrayBuffer());
  assert.equal(sha256Hex(dlPngBuf), pngSha);

  // 2. Lossless GIF upload
  const gifBytes = Buffer.concat([Buffer.from('GIF89a'), crypto.randomBytes(2048)]);
  const gifSha = sha256Hex(gifBytes);
  const upGif = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': aliceTok,
      'X-File-Sha256': gifSha,
      'X-Folder': encodeURIComponent('动态展示'),
      'X-Filename': encodeURIComponent('声浪动图.gif'),
      'X-Mime-Type': 'image/gif',
    },
    body: gifBytes,
  });
  assert.equal(upGif.status, 201);
  const upGifJson = await upGif.json();
  assert.equal(upGifJson.item.media_kind, 'gif');
  assert.equal(upGifJson.item.mime, 'image/gif');

  // 3. Lossless MP4 video upload + HTTP 206 Range streaming
  const mp4Bytes = Buffer.concat([Buffer.from('00000018ftypmp42'), crypto.randomBytes(8192)]);
  const mp4Sha = sha256Hex(mp4Bytes);
  const upMp4 = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': aliceTok,
      'X-File-Sha256': mp4Sha,
      'X-Folder': encodeURIComponent('改装视频'),
      'X-Filename': encodeURIComponent('g63_exhaust.mp4'),
      'X-Mime-Type': 'video/mp4',
      'X-Duration-Ms': '15400',
    },
    body: mp4Bytes,
  });
  assert.equal(upMp4.status, 201);
  const upMp4Json = await upMp4.json();
  assert.equal(upMp4Json.item.media_kind, 'video');
  assert.equal(upMp4Json.item.duration_ms, 15400);

  const rangeRes = await fetch(`${base}${upMp4Json.item.original_url}`, {
    headers: { 'X-API-Token': aliceTok, Range: 'bytes=0-15' },
  });
  assert.equal(rangeRes.status, 206);
  assert.equal(rangeRes.headers.get('content-type'), 'video/mp4');
  assert.equal(rangeRes.headers.get('content-range'), `bytes 0-15/${mp4Bytes.length}`);
  const rangeBuf = Buffer.from(await rangeRes.arrayBuffer());
  assert.equal(rangeBuf.toString('utf8'), '00000018ftypmp42');

  // 4. Hash dedup check + duplicate upload returns deduplicated=true
  const chk = await jsonReq('/api/sync/check-hashes', {
    method: 'POST',
    token: aliceTok,
    body: { hashes: [pngSha, mp4Sha, 'f'.repeat(64)] },
  });
  assert.equal(chk.status, 200);
  assert.deepEqual(chk.json.existing.sort(), [pngSha, mp4Sha].sort());

  const dupUp = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': aliceTok,
      'X-File-Sha256': pngSha,
      'X-Folder': encodeURIComponent('设计原图'),
      'X-Filename': encodeURIComponent('碳纤维细节.png'),
    },
    body: pngBytes,
  });
  assert.equal(dupUp.status, 200);
  assert.equal((await dupUp.json()).deduplicated, true);

  // 5. SHA mismatch rejected & dangerous extension rejected
  const badSha = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': aliceTok,
      'X-File-Sha256': '0'.repeat(64),
      'X-Filename': 'test.jpg',
    },
    body: Buffer.from('corrupt'),
  });
  assert.equal(badSha.status, 400);

  const badExt = await fetch(`${base}/api/sync/upload`, {
    method: 'POST',
    headers: {
      'X-API-Token': aliceTok,
      'X-Filename': 'evil.html',
      'X-Mime-Type': 'text/html',
    },
    body: Buffer.from('<script>alert(1)</script>'),
  });
  assert.equal(badExt.status, 415);

  // 6. Instant search by media kind (动图 / 视频) + folder scope + strict cross-account block
  const sGif = await jsonReq(`/api/search?q=${encodeURIComponent('动图')}`, { token: aliceTok });
  assert.equal(sGif.status, 200);
  assert.equal(sGif.json.total, 1);
  assert.equal(sGif.json.items[0].media_kind, 'gif');

  const sVid = await jsonReq(`/api/search?q=${encodeURIComponent('视频')}&folders=${encodeURIComponent('改装视频')}`, {
    token: aliceTok,
  });
  assert.equal(sVid.status, 200);
  assert.equal(sVid.json.total, 1);
  assert.equal(sVid.json.items[0].id, upMp4Json.id);

  // Owner cannot read Alice's original MP4
  const crossAccess = await fetch(`${base}${upMp4Json.item.original_url}`, {
    headers: { 'X-API-Token': 'test_admin_secret_1234' },
  });
  assert.equal(crossAccess.status, 403);

  // Verify tagging_queue.jsonl recorded 2 jobs (PNG + GIF; MP4 video is manual-only per V3 T3!)
  const queueLines = fs
    .readFileSync(path.join(usersDir, 'tagging_queue.jsonl'), 'utf8')
    .trim()
    .split('\n');
  assert.equal(queueLines.length, 2);
  assert.equal(upMp4Json.item.tag_status, 'manual');

  console.log('ALL_V2_STAGE2_SYNC_TESTS_PASSED=9/9');
} finally {
  server.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
