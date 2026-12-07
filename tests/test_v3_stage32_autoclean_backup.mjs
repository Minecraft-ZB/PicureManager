#!/usr/bin/env node
/**
 * V3 Stage 3.2 Integration Tests:
 * 1. Online SQLite + JSON .tar.gz backup endpoints (/api/admin/backup & /api/cold/backup + strict ACL)
 * 2. Legacy Private Family Library lossless original hydration (/media/private/originals/:id.:ext + ACL + SHA-256 verify)
 * 3. Auto-clean / hide local photo eligibility API (/api/sync/cleanup-eligible: pending -> done -> archived + manual toggle + user isolation)
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';
import { DatabaseSync } from 'node:sqlite';

const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-stage32-test-'));
const samplesRoot = path.join(tmpRoot, 'samples');
const privateRoot = path.join(tmpRoot, 'private');
const usersRoot = path.join(tmpRoot, 'users');
const catalogPath = path.join(tmpRoot, 'search_catalog.json');

fs.mkdirSync(path.join(samplesRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'previews'), { recursive: true });
fs.mkdirSync(usersRoot, { recursive: true });

const privOrigBuf = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(4096), Buffer.from([0xff, 0xd9])]);
const privSha = crypto.createHash('sha256').update(privOrigBuf).digest('hex');
const privId = privSha.slice(0, 16);
const privPreviewBuf = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0xff, 0xd9]);
fs.writeFileSync(path.join(privateRoot, 'thumbs', `${privId}.jpg`), privPreviewBuf);
fs.writeFileSync(path.join(privateRoot, 'previews', `${privId}.jpg`), privPreviewBuf);

fs.writeFileSync(
  catalogPath,
  JSON.stringify({
    items: [
      {
        id: privId,
        sha256: privSha,
        ext: 'jpg',
        size_bytes: privOrigBuf.length,
        scope: 'private_family',
        pool: 'private',
        folder: '家人',
        summary: '家庭测试合影',
        parts: ['合影'],
      },
    ],
  }),
  'utf8'
);

// Start a mock Google Drive cold bridge HTTP server
const BRIDGE_TOKEN = 'test-cold-bridge-secret-32';
const mockBridge = http.createServer((req, res) => {
  if (req.headers['x-api-token'] !== BRIDGE_TOKEN) {
    res.writeHead(403);
    return res.end('forbidden');
  }
  const u = new URL(req.url, 'http://127.0.0.1');
  if (u.pathname === `/blob/${privSha}` && u.searchParams.get('bucket') === 'private') {
    res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': privOrigBuf.length });
    return res.end(privOrigBuf);
  }
  res.writeHead(404);
  res.end('not found');
});

await new Promise((r) => mockBridge.listen(0, '127.0.0.1', r));
const bridgePort = mockBridge.address().port;

process.env.PM_API_TOKEN = 'test-owner-token-stage32';
process.env.PM_STAFF_TOKEN = 'test-staff-token-stage32';
process.env.PM_TAGGER_TOKEN = 'test-tagger-token-stage32';
process.env.PM_COLD_TOKEN = 'test-cold-token-stage32';
process.env.PM_COLD_BRIDGE_URL = `http://127.0.0.1:${bridgePort}`;
process.env.PM_COLD_BRIDGE_TOKEN = BRIDGE_TOKEN;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.USERS_ROOT = usersRoot;
process.env.CATALOG_PATH = catalogPath;
process.env.PORT = '0';

const { createAppServer } = await import('../services/picture-api/server.mjs');
const srv = createAppServer();
await new Promise((r) => srv.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${srv.address().port}`;

async function reqJson(p, { method = 'GET', token = process.env.PM_API_TOKEN, body = null, headers = {} } = {}) {
  const hdrs = { ...headers };
  if (token) hdrs['X-API-Token'] = token;
  if (body && !(body instanceof Buffer)) {
    hdrs['Content-Type'] = 'application/json';
  }
  const res = await fetch(`${base}${p}`, {
    method,
    headers: hdrs,
    body: body ? (body instanceof Buffer ? body : JSON.stringify(body)) : undefined,
  });
  const txt = await res.text();
  let json = null;
  try { json = JSON.parse(txt); } catch {}
  return { status: res.status, headers: res.headers, json, text: txt };
}

function parseUstarEntries(tarBuf) {
  const out = new Map();
  let off = 0;
  while (off + 512 <= tarBuf.length) {
    const hdr = tarBuf.subarray(off, off + 512);
    if (hdr.every((b) => b === 0)) break;
    const name = hdr.subarray(0, 100).toString('utf8').replace(/\0.*$/, '');
    const sizeOct = hdr.subarray(124, 136).toString('ascii').replace(/\0.*$/, '').trim();
    const size = parseInt(sizeOct, 8) || 0;
    const dataStart = off + 512;
    out.set(name, Buffer.from(tarBuf.subarray(dataStart, dataStart + size)));
    off = dataStart + Math.ceil(size / 512) * 512;
  }
  return out;
}

try {
  // 1. Legacy private original hydration + strict staff 403
  const privSearch = await reqJson('/api/search?library_id=lib_legacy_private&scope=all&q=');
  assert.equal(privSearch.status, 200);
  assert.equal(privSearch.json.items.length, 1);
  assert.equal(privSearch.json.items[0].original_url, `/media/private/originals/${privId}.jpg`);

  const staffPriv = await fetch(`${base}/media/private/originals/${privId}.jpg`, {
    headers: { 'X-API-Token': process.env.PM_STAFF_TOKEN },
  });
  assert.equal(staffPriv.status, 403, 'staff must be blocked from private originals');

  const ownerPriv = await fetch(`${base}/media/private/originals/${privId}.jpg`, {
    headers: { 'X-API-Token': process.env.PM_API_TOKEN },
  });
  assert.equal(ownerPriv.status, 200);
  const gotPrivBuf = Buffer.from(await ownerPriv.arrayBuffer());
  assert.equal(gotPrivBuf.length, privOrigBuf.length);
  assert.equal(crypto.createHash('sha256').update(gotPrivBuf).digest('hex'), privSha);
  console.log('PASS 1/5: Legacy private original hydration & ACL verified');

  // 2. Upload photo + video to owner custom library
  const libCreate = await reqJson('/api/libraries', {
    method: 'POST',
    body: { name: '测试清理库', ai_auto_classify: true, is_upload_target: true, enabled: true },
  });
  assert.equal(libCreate.status, 201);
  const libId = libCreate.json.library.id;

  const imgBuf = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(2048), Buffer.from([0xff, 0xd9])]);
  const imgSha = crypto.createHash('sha256').update(imgBuf).digest('hex');
  const upImg = await reqJson('/api/sync/upload', {
    method: 'POST',
    body: imgBuf,
    headers: {
      'Content-Type': 'image/jpeg',
      'X-Filename': 'clean_test.jpg',
      'X-Folder': 'Camera',
      'X-Library-Id': libId,
    },
  });
  assert.equal(upImg.status, 201);
  const imgId = upImg.json.id;

  const vidBuf = Buffer.concat([Buffer.from([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]), crypto.randomBytes(1024)]);
  const vidSha = crypto.createHash('sha256').update(vidBuf).digest('hex');
  const upVid = await reqJson('/api/sync/upload', {
    method: 'POST',
    body: vidBuf,
    headers: {
      'Content-Type': 'video/mp4',
      'X-Filename': 'clip.mp4',
      'X-Folder': 'Camera',
      'X-Library-Id': libId,
    },
  });
  assert.equal(upVid.status, 201);

  // 3. Cleanup-eligible gating progression: tagging_pending -> awaiting_cloud_archive -> eligible!
  const c1 = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    body: { sha256s: [imgSha, vidSha, 'a'.repeat(64)], require_cold_archived: true, include_manual: false },
  });
  assert.equal(c1.status, 200);
  assert.equal(c1.json.eligible.length, 0);
  const pMap1 = Object.fromEntries(c1.json.pending.map((x) => [x.sha256, x.reason]));
  assert.equal(pMap1[imgSha], 'tagging_pending');
  assert.equal(pMap1[vidSha], 'manual_tag_excluded');
  assert.equal(pMap1['a'.repeat(64)], 'not_uploaded');

  // Complete AI tagging via tagger token
  const claimed = await reqJson('/api/tagging/claim', {
    method: 'POST',
    token: process.env.PM_TAGGER_TOKEN,
    body: { limit: 5, skip_thumb_grace: true },
  });
  assert.equal(claimed.status, 200);
  const applied = await reqJson('/api/tagging/apply', {
    method: 'POST',
    token: process.env.PM_TAGGER_TOKEN,
    body: {
      model: 'test-v32',
      results: [{ library_id: libId, id: imgId, status: 'done', brand: '奔驰', model: 'G级', summary: '大G测试图' }],
    },
  });
  assert.equal(applied.status, 200);

  // Now tagged=done, still not cold-archived -> eligible ONLY when require_cold_archived=false
  const c2Strict = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    body: { sha256s: [imgSha], require_cold_archived: true, include_manual: false },
  });
  assert.equal(c2Strict.json.eligible.length, 0);
  assert.equal(c2Strict.json.pending[0].reason, 'awaiting_cloud_archive');

  const c2Fast = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    body: { sha256s: [imgSha, vidSha], require_cold_archived: false, include_manual: false },
  });
  assert.equal(c2Fast.json.eligible.length, 1);
  assert.equal(c2Fast.json.eligible[0].sha256, imgSha);
  console.log('PASS 2/5: Cleanup-eligible tagging & hot-mode gating verified');

  // Acknowledge cold archive to Google Drive
  const coldClaim = await reqJson('/api/cold/claim', { method: 'POST', token: process.env.PM_COLD_TOKEN, body: { limit: 10 } });
  assert.equal(coldClaim.status, 200);
  for (const b of coldClaim.json.items) {
    const ack = await reqJson('/api/cold/ack', {
      method: 'POST',
      token: process.env.PM_COLD_TOKEN,
      body: { sha256: b.sha256, status: 'archived', cold_key: b.cold_key, verified_sha256: b.sha256 },
    });
    assert.equal(ack.status, 200);
  }

  // Now both strict (img only) and include_manual (img + video) pass!
  const c3 = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    body: { sha256s: [imgSha, vidSha], require_cold_archived: true, include_manual: false },
  });
  assert.equal(c3.json.eligible.length, 1);
  assert.equal(c3.json.eligible[0].sha256, imgSha);
  assert.equal(c3.json.eligible[0].cold_status, 'archived');

  const c4 = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    body: { sha256s: [imgSha, vidSha], require_cold_archived: true, include_manual: true },
  });
  assert.equal(c4.json.eligible.length, 2);
  console.log('PASS 3/5: Cleanup-eligible cold-archive & include_manual gating verified');

  // 4. Isolation & ACL: staff forbidden; other registered user cannot see owner's sha as eligible
  const staffClean = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    token: process.env.PM_STAFF_TOKEN,
    body: { sha256s: [imgSha] },
  });
  assert.equal(staffClean.status, 403);

  const inv = await reqJson('/api/admin/invites', { method: 'POST', body: { note: 'u2' } });
  const reg = await reqJson('/api/auth/register', {
    method: 'POST',
    token: '',
    body: { email: 'u2@example.com', password: 'Password123!', invite_code: inv.json.invite.code },
  });
  assert.equal(reg.status, 201);
  const u2Clean = await reqJson('/api/sync/cleanup-eligible', {
    method: 'POST',
    token: reg.json.token,
    body: { sha256s: [imgSha], require_cold_archived: false, include_manual: true },
  });
  assert.equal(u2Clean.status, 200);
  assert.equal(u2Clean.json.eligible.length, 0, 'other user must not match owner blob');
  console.log('PASS 4/5: Cleanup-eligible strict user isolation & staff 403 verified');

  // 5. Online SQLite + JSON backup endpoints (/api/admin/backup & /api/cold/backup + ACL + SQLite integrity!)
  const u2Bak = await fetch(`${base}/api/admin/backup`, { headers: { 'X-API-Token': reg.json.token } });
  assert.equal(u2Bak.status, 403);
  const staffBak = await fetch(`${base}/api/cold/backup`, { headers: { 'X-API-Token': process.env.PM_STAFF_TOKEN } });
  assert.equal(staffBak.status, 403);

  const coldBak = await fetch(`${base}/api/cold/backup`, { headers: { 'X-API-Token': process.env.PM_COLD_TOKEN } });
  assert.equal(coldBak.status, 200);
  const gzBuf = Buffer.from(await coldBak.arrayBuffer());
  assert.equal(crypto.createHash('sha256').update(gzBuf).digest('hex'), coldBak.headers.get('x-backup-sha256'));
  const entries = parseUstarEntries(zlib.gunzipSync(gzBuf));
  assert.ok(entries.has('metadata.sqlite'), 'backup tar must include metadata.sqlite');
  assert.ok(entries.has('users.json'), 'backup tar must include users.json');
  assert.ok(entries.has('libraries.json'), 'backup tar must include libraries.json');
  assert.ok(entries.has('backup_meta.json'), 'backup tar must include backup_meta.json');

  const restoredSqlite = path.join(tmpRoot, 'restored.sqlite');
  fs.writeFileSync(restoredSqlite, entries.get('metadata.sqlite'));
  const checkDb = new DatabaseSync(restoredSqlite);
  try {
    const ic = checkDb.prepare('PRAGMA integrity_check;').get();
    assert.equal(ic.integrity_check, 'ok');
    const row = checkDb.prepare('SELECT id, tag_status FROM library_items WHERE library_id = ? AND id = ?').get(libId, imgId);
    assert.equal(row.tag_status, 'done');
  } finally {
    checkDb.close();
  }
  console.log('PASS 5/6: Online SQLite+JSON .tar.gz backup integrity & ACL verified');

  // 6. Smart near-duplicate dedup/upgrade + 6-mode sorting (oldest / uploaded / size_asc)
  const takenTs = String(Date.now() - 100_000);
  const smallThumbBuf = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(512), Buffer.from([0xff, 0xd9])]);
  const fullOrigBuf = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(4096), Buffer.from([0xff, 0xd9])]);
  const exifDriftBuf = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(4096), Buffer.from([0xff, 0xd9])]);

  const upSmall = await reqJson('/api/sync/upload', {
    method: 'POST',
    body: smallThumbBuf,
    headers: {
      'Content-Type': 'image/jpeg',
      'X-Filename': 'IMG_ID_DUP.jpg',
      'X-Folder': encodeURIComponent('测试'),
      'X-Library-Id': libId,
      'X-Taken-At': takenTs,
      'X-File-Dhash': 'f0aa8bab85858381',
    },
  });
  assert.equal(upSmall.status, 201);
  const keptId = upSmall.json.id;

  // Uploading full 4KB original upgrades the 512B cloud thumb IN-PLACE (no duplicate!)
  const upFull = await reqJson('/api/sync/upload', {
    method: 'POST',
    body: fullOrigBuf,
    headers: {
      'Content-Type': 'image/jpeg',
      'X-Filename': 'IMG_ID_DUP.jpg',
      'X-Folder': encodeURIComponent('测试'),
      'X-Library-Id': libId,
      'X-Taken-At': takenTs,
      'X-File-Dhash': 'f02b8bab85a58381', // Hamming dist = 2
    },
  });
  assert.equal(upFull.status, 200);
  assert.equal(upFull.json.deduplicated, true);
  assert.equal(upFull.json.item.id, keptId);
  assert.equal(upFull.json.item.size_bytes, fullOrigBuf.length);

  // Uploading same-size EXIF-GPS-drift re-hash is deduplicated cleanly!
  const upDrift = await reqJson('/api/sync/upload', {
    method: 'POST',
    body: exifDriftBuf,
    headers: {
      'Content-Type': 'image/jpeg',
      'X-Filename': 'IMG_ID_DUP.jpg',
      'X-Folder': encodeURIComponent('测试'),
      'X-Library-Id': libId,
      'X-Taken-At': takenTs,
      'X-File-Dhash': 'f02b8bab85a58381',
    },
  });
  assert.equal(upDrift.status, 200);
  assert.equal(upDrift.json.deduplicated, true);

  // Verify lib has ONLY 3 items (img + video + single upgraded IMG_ID_DUP), and size_asc / oldest / uploaded sorts work!
  const sSizeAsc = await reqJson(`/api/search?library_id=${libId}&sort=size_asc&q=`);
  assert.equal(sSizeAsc.status, 200);
  assert.equal(sSizeAsc.json.total, 3);
  assert.ok(sSizeAsc.json.items[0].size_bytes <= sSizeAsc.json.items[1].size_bytes);
  assert.ok(sSizeAsc.json.items[1].size_bytes <= sSizeAsc.json.items[2].size_bytes);

  const sOldest = await reqJson(`/api/search?library_id=${libId}&sort=oldest&q=`);
  assert.equal(sOldest.status, 200);
  assert.equal(sOldest.json.items[0].id, keptId, 'oldest taken_at_ms item must be first');

  const sUploaded = await reqJson(`/api/search?library_id=${libId}&sort=uploaded&q=`);
  assert.equal(sUploaded.status, 200);
  assert.equal(sUploaded.json.items[0].id, keptId, 'most recently uploaded item must be first');
  console.log('PASS 6/6: Smart near-duplicate dedup/upgrade & oldest/uploaded/size_asc sorts verified');
  console.log('ALL 6/6 V3 STAGE 3.2+ BACKEND TESTS PASSED!');
} finally {
  srv.close();
  mockBridge.close();
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}
