/**
 * Integration tests for V3 Stage 1 Storage Engine:
 * 1. Zero-loss migration from legacy V2 `catalog.json` + per-lib `originals/` into SQLite WAL + CAS `blobs/`
 * 2. Global CAS deduplication across libraries (0 duplicate bytes + deduplicated `used_bytes`)
 * 3. Three-tier media serving: thumb (~25KB), compressed 2048px HD preview (`POST /api/sync/preview`),
 *    and 100% lossless original (always served for send/download)
 * 4. 12 GB Chunked Resumable Upload protocol (`init` -> out-of-order chunk PUT -> disconnect resume ->
 *    corrupted chunk rejection -> `complete` SHA-256 verification -> instant CAS dedup on re-init)
 * 5. Videos strictly manual-only tagging (V3 T3: `tag_status === 'manual'`)
 * 6. Cold-storage Google Drive bridge lifecycle:
 *    - Least-privilege `PM_COLD_TOKEN` ACL (only `/api/cold/*`)
 *    - Claim -> download -> SHA-256 mismatch rejected -> verified archive ACK
 *    - LRU hot-cache pruning (evicts ONLY archived blobs; protects unarchived blobs; preserves hot thumbs & previews)
 *    - Transparent on-demand cold hydration (<= HYDRATE_MAX_BYTES restores hot SSD & serves exact original)
 *    - Transparent giant cold video Range 206 streaming proxy (> HYDRATE_MAX_BYTES streams directly without touching SSD)
 *    - Permanent delete schedules Google Drive orphan blob deletion (`/api/cold/deletions` + `/ack`)
 *    - Owner SQLite JSON snapshot backup (`GET /api/admin/export-snapshot`)
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v3-storage-'));
const usersRoot = path.join(tmpDir, 'users');
const samplesRoot = path.join(tmpDir, 'samples');
const privateRoot = path.join(tmpDir, 'private');
const catalogDir = path.join(tmpDir, 'catalog');
fs.mkdirSync(usersRoot, { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'previews'), { recursive: true });
fs.mkdirSync(catalogDir, { recursive: true });
fs.writeFileSync(path.join(catalogDir, 'search_catalog.json'), JSON.stringify({ items: [] }));

// Pre-seed a V2 library with catalog.json + originals/ to test zero-loss V2 -> V3 SQLite+CAS migration!
const preLibId = 'lib_aabbccdd1122';
const preLibDir = path.join(usersRoot, 'libs', preLibId);
fs.mkdirSync(path.join(preLibDir, 'originals'), { recursive: true });
fs.mkdirSync(path.join(preLibDir, 'thumbs'), { recursive: true });
const preImgBytes = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(1024, 0x77), Buffer.from([0xff, 0xd9])]);
const preImgSha = crypto.createHash('sha256').update(preImgBytes).digest('hex');
const preImgId = preImgSha.slice(0, 16);
fs.writeFileSync(path.join(preLibDir, 'originals', `${preImgId}.jpg`), preImgBytes);
fs.writeFileSync(path.join(preLibDir, 'thumbs', `${preImgId}.jpg`), Buffer.from('PRE_THUMB_DATA_' + 'X'.repeat(80)));
fs.writeFileSync(
  path.join(usersRoot, 'libraries.json'),
  JSON.stringify({
    libraries: {
      [preLibId]: {
        id: preLibId,
        name: 'V2老图库',
        kind: 'custom',
        owner_id: 'owner',
        shareable: true,
        ai_auto_classify: true,
        deletable: true,
        shares: {},
        created_at: '2026-12-01T00:00:00.000Z',
      },
    },
  })
);
fs.writeFileSync(
  path.join(preLibDir, 'catalog.json'),
  JSON.stringify({
    version: 3,
    library_id: preLibId,
    items: [
      {
        id: preImgId,
        sha256: preImgSha,
        scope: 'sample',
        folder: '老相册',
        orig_name: 'legacy_v2.jpg',
        ext: 'jpg',
        mime: 'image/jpeg',
        media_kind: 'image',
        size_bytes: preImgBytes.length,
        summary: 'V2升级迁移验证图',
        has_thumb: true,
        tag_status: 'done',
        uploaded_at: new Date(Date.now() - 2 * 24 * 3600 * 1000).toISOString(),
      },
    ],
  })
);

// Start a local mock Singapore -> Google Drive cold bridge server!
const mockGdriveBlobs = new Map(); // sha256 -> Buffer
const COLD_TOKEN = 'cold_bridge_secret_v3_99999';
const mockBridge = http.createServer((req, res) => {
  const tok = req.headers['x-api-token'] || '';
  if (tok !== COLD_TOKEN) {
    res.writeHead(403);
    return res.end('forbidden');
  }
  const u = new URL(req.url, 'http://127.0.0.1');
  const m = u.pathname.match(/^\/blob\/([0-9a-f]{64})$/i);
  if (!m) {
    res.writeHead(404);
    return res.end('not found');
  }
  const buf = mockGdriveBlobs.get(m[1].toLowerCase());
  if (!buf) {
    res.writeHead(404);
    return res.end('missing in gdrive');
  }
  const rangeHdr = req.headers.range;
  if (rangeHdr && /^bytes=(\d+)-(\d*)$/.test(rangeHdr)) {
    const [, sStr, eStr] = rangeHdr.match(/^bytes=(\d+)-(\d*)$/);
    const start = Number(sStr);
    const end = eStr ? Math.min(Number(eStr), buf.length - 1) : buf.length - 1;
    const slice = buf.subarray(start, end + 1);
    res.writeHead(206, {
      'Content-Range': `bytes ${start}-${end}/${buf.length}`,
      'Content-Length': slice.length,
      'Accept-Ranges': 'bytes',
    });
    return req.method === 'HEAD' ? res.end() : res.end(slice);
  }
  res.writeHead(200, { 'Content-Length': buf.length, 'Accept-Ranges': 'bytes' });
  return req.method === 'HEAD' ? res.end() : res.end(buf);
});
await new Promise((r) => mockBridge.listen(0, '127.0.0.1', r));
const bridgeUrl = `http://127.0.0.1:${mockBridge.address().port}`;

const OWNER_TOKEN = 'owner_v3_storage_token_123456';
process.env.PORT = '0';
process.env.PM_API_TOKEN = OWNER_TOKEN;
process.env.PM_COLD_TOKEN = COLD_TOKEN;
process.env.PM_COLD_BRIDGE_URL = bridgeUrl;
process.env.PM_COLD_BRIDGE_TOKEN = COLD_TOKEN;
// Lower hydrate threshold to 150 KiB in test so we can verify BOTH hydrate (<=150KiB) AND streaming proxy (>150KiB)!
process.env.PM_HYDRATE_MAX_BYTES = String(150 * 1024);
process.env.PM_HOT_CACHE_MAX_BYTES = String(50 * 1024);
process.env.PM_HOT_CACHE_LOW_BYTES = String(10 * 1024);
process.env.PM_DISK_RESERVE_BYTES = '0';
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = path.join(catalogDir, 'search_catalog.json');

const { createAppServer } = await import('../services/picture-api/server.mjs');
const server = createAppServer();
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const baseUrl = `http://127.0.0.1:${server.address().port}`;

async function api(p, opts = {}) {
  const res = await fetch(`${baseUrl}${p}`, opts);
  const text = await res.text();
  let json = null;
  try { json = JSON.parse(text); } catch {}
  return { status: res.status, headers: res.headers, text, json };
}

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS [${passed}] ${name}`);
}

try {
  // 1. Verify automatic zero-loss migration of V2 catalog.json -> SQLite + CAS blobs/
  await test('V2 catalog.json auto-migrated to SQLite + CAS blobs/ with .v2bak preserved', async () => {
    assert.equal(fs.existsSync(path.join(usersRoot, 'metadata.sqlite')), true);
    assert.equal(fs.existsSync(path.join(preLibDir, 'catalog.json.v2bak')), true);
    assert.equal(fs.existsSync(path.join(usersRoot, 'blobs', preImgSha.slice(0, 2), `${preImgSha}.jpg`)), true);

    const h = await api('/health');
    assert.equal(h.status, 200);
    assert.equal(h.json.version, 'v3-stage1-storage');
    assert.equal(h.json.max_upload_bytes, 12 * 1024 * 1024 * 1024); // 12 GiB!

    const s = await api(`/api/search?library_id=${preLibId}`, { headers: { 'X-API-Token': OWNER_TOKEN } });
    assert.equal(s.status, 200);
    assert.equal(s.json.total, 1);
    assert.equal(s.json.items[0].id, preImgId);
    assert.equal(s.json.items[0].summary, 'V2升级迁移验证图');
  });

  // 2. Three-tier media: upload lossless JPG + compressed 2048px preview + thumb -> distinct URLs & bytes!
  let imgId;
  let imgSha;
  const origJpg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), crypto.randomBytes(12 * 1024), Buffer.from([0xff, 0xd9])]);
  const hdPreviewJpg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from('HD_2048PX_PREVIEW_'), Buffer.alloc(400, 0x22), Buffer.from([0xff, 0xd9])]);
  const thumbJpg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from('TINY_THUMB_'), Buffer.alloc(120, 0x11), Buffer.from([0xff, 0xd9])]);

  await test('Three-tier upload: thumb + compressed 2048px preview + 100% lossless original', async () => {
    imgSha = crypto.createHash('sha256').update(origJpg).digest('hex');
    const up = await api('/api/sync/upload', {
      method: 'POST',
      headers: {
        'X-API-Token': OWNER_TOKEN,
        'X-Library-Ids': preLibId,
        'Content-Type': 'image/jpeg',
        'X-Mime-Type': 'image/jpeg',
        'X-File-Sha256': imgSha,
        'X-Folder': encodeURIComponent('高清测试'),
        'X-Filename': encodeURIComponent('cullinan_raw.jpg'),
      },
      body: origJpg,
    });
    assert.equal(up.status, 201);
    imgId = up.json.id;
    assert.ok(up.json.preview_upload_url.includes(`/api/sync/preview?id=${imgId}`));

    const upTh = await api(up.json.thumb_upload_url, {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'image/jpeg' },
      body: thumbJpg,
    });
    assert.equal(upTh.status, 200);

    const upPv = await api(up.json.preview_upload_url, {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'image/jpeg' },
      body: hdPreviewJpg,
    });
    assert.equal(upPv.status, 200);

    // Search response now points preview_url -> /previews/ (fast compressed HD), original_url -> /originals/ (100% lossless!)
    const sr = await api(`/api/search?library_id=${preLibId}&q=${encodeURIComponent('高清测试')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    const it = sr.json.items.find((x) => x.id === imgId);
    assert.ok(it);
    assert.equal(it.has_preview, true);
    assert.equal(it.preview_url, `/media/lib/${preLibId}/previews/${imgId}.jpg`);
    assert.equal(it.original_url, `/media/lib/${preLibId}/originals/${imgId}.jpg`);

    const gotPv = Buffer.from(await (await fetch(`${baseUrl}${it.preview_url}`, { headers: { 'X-API-Token': OWNER_TOKEN } })).arrayBuffer());
    const gotOrig = Buffer.from(await (await fetch(`${baseUrl}${it.original_url}`, { headers: { 'X-API-Token': OWNER_TOKEN } })).arrayBuffer());
    assert.deepEqual(gotPv, hdPreviewJpg);
    assert.deepEqual(gotOrig, origJpg);
  });

  // 3. Chunked resumable upload (simulates giant video > HYDRATE_MAX_BYTES = 150 KiB -> 220 KiB in 64 KiB chunks!)
  let videoId;
  let videoSha;
  const bigVideo = Buffer.concat([Buffer.from('00000018667479706d70343200000000', 'hex'), crypto.randomBytes(220 * 1024)]);
  videoSha = crypto.createHash('sha256').update(bigVideo).digest('hex');

  await test('Resumable chunked upload: out-of-order chunks, bad SHA rejection, disconnect resume, T3 manual-only video', async () => {
    const chunkSize = 64 * 1024;
    const init1 = await api('/api/sync/chunk/init', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        library_ids: [preLibId],
        filename: 'rolls_4k_raw.mp4',
        folder: '改装视频',
        mime_type: 'video/mp4',
        total_bytes: bigVideo.length,
        chunk_size: chunkSize,
        expected_sha256: videoSha,
        duration_ms: 45000,
      }),
    });
    assert.equal(init1.status, 201);
    assert.equal(init1.json.resumed, false);
    assert.equal(init1.json.total_chunks, 4);
    const sid = init1.json.session_id;

    // Upload chunk 0 and chunk 2 (out of order!)
    for (const idx of [0, 2]) {
      const slice = bigVideo.subarray(idx * chunkSize, Math.min((idx + 1) * chunkSize, bigVideo.length));
      const csha = crypto.createHash('sha256').update(slice).digest('hex');
      const r = await api(`/api/sync/chunk/${sid}/${idx}`, {
        method: 'PUT',
        headers: { 'X-API-Token': OWNER_TOKEN, 'X-Chunk-Sha256': csha },
        body: slice,
      });
      assert.equal(r.status, 200);
    }

    // Corrupted chunk 1 SHA must be rejected with 400
    const badSlice = bigVideo.subarray(chunkSize, chunkSize * 2);
    const rBad = await api(`/api/sync/chunk/${sid}/1`, {
      method: 'PUT',
      headers: { 'X-API-Token': OWNER_TOKEN, 'X-Chunk-Sha256': '0'.repeat(64) },
      body: badSlice,
    });
    assert.equal(rBad.status, 400);

    // Simulate client restart -> calling /init again with same SHA+size auto-resumes with received_chunks=[0,2]!
    const initResume = await api('/api/sync/chunk/init', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        library_ids: [preLibId],
        filename: 'rolls_4k_raw.mp4',
        folder: '改装视频',
        mime_type: 'video/mp4',
        total_bytes: bigVideo.length,
        chunk_size: chunkSize,
        expected_sha256: videoSha,
      }),
    });
    assert.equal(initResume.status, 200);
    assert.equal(initResume.json.resumed, true);
    assert.equal(initResume.json.session_id, sid);
    assert.deepEqual(initResume.json.received_chunks, [0, 2]);

    // Upload remaining chunks 1 & 3
    for (const idx of [1, 3]) {
      const slice = bigVideo.subarray(idx * chunkSize, Math.min((idx + 1) * chunkSize, bigVideo.length));
      const r = await api(`/api/sync/chunk/${sid}/${idx}`, {
        method: 'PUT',
        headers: { 'X-API-Token': OWNER_TOKEN },
        body: slice,
      });
      assert.equal(r.status, 200);
    }

    // Complete -> verifies full SHA-256, moves to CAS, marks video manual-only (T3!)
    const done = await api(`/api/sync/chunk/${sid}/complete`, {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(done.status, 201);
    assert.equal(done.json.sha256, videoSha);
    assert.equal(done.json.item.tag_status, 'manual');
    videoId = done.json.id;

    // Upload video cover thumb
    const rVth = await api(done.json.thumb_upload_url, {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'image/jpeg' },
      body: thumbJpg,
    });
    assert.equal(rVth.status, 200);
  });

  // 4. Instant CAS deduplication into a second library (0 bytes re-uploaded, 0 extra quota charged!)
  let lib2Id;
  await test('Global CAS instant dedup across libraries (0 bytes uploaded, 0 double quota)', async () => {
    const mk = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '第二图库', enabled: true, is_upload_target: false }),
    });
    assert.equal(mk.status, 201);
    lib2Id = mk.json.libraries.find((l) => l.name === '第二图库').id;

    const meBefore = await api('/api/auth/me', { headers: { 'X-API-Token': OWNER_TOKEN } });
    const usedBefore = meBefore.json.used_bytes;

    // Init upload of the EXACT same video SHA-256 into lib2 -> instant_dedup: true (0 chunks needed!)
    const inst = await api('/api/sync/chunk/init', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        library_ids: [lib2Id],
        filename: 'same_video_copy.mp4',
        folder: '备份',
        mime_type: 'video/mp4',
        total_bytes: bigVideo.length,
        expected_sha256: videoSha,
      }),
    });
    assert.equal(inst.status, 200);
    assert.equal(inst.json.instant_dedup, true);
    assert.equal(inst.json.id, videoId);

    const meAfter = await api('/api/auth/me', { headers: { 'X-API-Token': OWNER_TOKEN } });
    assert.equal(meAfter.json.used_bytes, usedBefore); // 0 extra quota charged!
  });

  // 5. Cold-storage Google Drive bridge: ACL, claim, SHA-256 guard, archive, LRU eviction, hydrate & Range streaming proxy!
  await test('Cold-storage Google Drive bridge: ACL + SHA-verified archive + LRU eviction + hydrate + giant-video 206 stream', async () => {
    // Least-privilege check: PM_COLD_TOKEN blocked 403 on /api/libraries
    const coldForbidden = await api('/api/libraries', { headers: { 'X-API-Token': COLD_TOKEN } });
    assert.equal(coldForbidden.status, 403);

    // Claim blobs pending archive
    const cl = await api('/api/cold/claim', {
      method: 'POST',
      headers: { 'X-API-Token': COLD_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ limit: 10, worker_id: 'sg-bridge-test' }),
    });
    assert.equal(cl.status, 200);
    assert.equal(cl.json.claimed, 3); // preImg + origJpg + bigVideo

    // Bad SHA-256 ack must be rejected (400) so unverified blobs can NEVER be evicted!
    const badAck = await api('/api/cold/ack', {
      method: 'POST',
      headers: { 'X-API-Token': COLD_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ sha256: imgSha, status: 'archived', verified_sha256: 'f'.repeat(64) }),
    });
    assert.equal(badAck.status, 400);

    // Download each blob from Guangzhou -> store in mock Google Drive -> ACK with verified SHA-256!
    const ackResults = [];
    for (const item of cl.json.items) {
      const dl = await fetch(`${baseUrl}${item.download_url}`, { headers: { 'X-API-Token': COLD_TOKEN } });
      assert.equal(dl.status, 200);
      const buf = Buffer.from(await dl.arrayBuffer());
      const sha = crypto.createHash('sha256').update(buf).digest('hex');
      assert.equal(sha, item.sha256);
      mockGdriveBlobs.set(sha, buf);
      ackResults.push({ sha256: sha, status: 'archived', cold_key: item.cold_key, verified_sha256: sha });
    }
    const okAck = await api('/api/cold/ack', {
      method: 'POST',
      headers: { 'X-API-Token': COLD_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ results: ackResults }),
    });
    assert.equal(okAck.status, 200);
    assert.equal(okAck.json.archived, 3);

    // Force emergency LRU eviction down to 0 hot bytes so BOTH origJpg and bigVideo become cold-only!
    const pr = await api('/api/cold/prune', {
      method: 'POST',
      headers: { 'X-API-Token': COLD_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ max_bytes: 0, target_bytes: 0, emergency: true }),
    });
    assert.equal(pr.status, 200);
    assert.equal(pr.json.evicted, 3);
    assert.equal(pr.json.hot_bytes_after, 0);

    // Physical CAS files are GONE from Guangzhou SSD, YET hot thumb & 2048px compressed preview STILL serve 200 OK!
    assert.equal(fs.existsSync(path.join(usersRoot, 'blobs', imgSha.slice(0, 2), `${imgSha}.jpg`)), false);
    assert.equal(fs.existsSync(path.join(usersRoot, 'blobs', videoSha.slice(0, 2), `${videoSha}.mp4`)), false);
    const stillPv = await fetch(`${baseUrl}/media/lib/${preLibId}/previews/${imgId}.jpg`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(stillPv.status, 200);
    assert.deepEqual(Buffer.from(await stillPv.arrayBuffer()), hdPreviewJpg);

    // On-demand cold HYDRATION (origJpg = 12KB <= 150KB HYDRATE_MAX_BYTES): transparently pulls from Google Drive & caches hot!
    const hydResp = await fetch(`${baseUrl}/media/lib/${preLibId}/originals/${imgId}.jpg`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(hydResp.status, 200);
    assert.deepEqual(Buffer.from(await hydResp.arrayBuffer()), origJpg);
    assert.equal(fs.existsSync(path.join(usersRoot, 'blobs', imgSha.slice(0, 2), `${imgSha}.jpg`)), true);

    // Giant cold video STREAMING PROXY (bigVideo = 220KB > 150KB HYDRATE_MAX_BYTES): HTTP 206 Range pass-through WITHOUT writing SSD!
    const rangeResp = await fetch(`${baseUrl}/media/lib/${preLibId}/originals/${videoId}.mp4`, {
      headers: { 'X-API-Token': OWNER_TOKEN, Range: 'bytes=100-199' },
    });
    assert.equal(rangeResp.status, 206);
    assert.equal(rangeResp.headers.get('x-storage-tier'), 'cold-stream');
    assert.deepEqual(Buffer.from(await rangeResp.arrayBuffer()), bigVideo.subarray(100, 200));
    // Verify Guangzhou SSD stayed clean (giant cold video was NOT written locally!)
    assert.equal(fs.existsSync(path.join(usersRoot, 'blobs', videoSha.slice(0, 2), `${videoSha}.mp4`)), false);
  });

  // 6. Orphan cold blob garbage collection + Owner SQLite JSON backup export
  await test('Permanent delete schedules Google Drive blob GC & export-snapshot returns SQLite backup', async () => {
    // Delete imgId from preLibId -> move to trash -> permanently delete -> queued for Google Drive deletion!
    const d1 = await api(`/api/libraries/${preLibId}/items/${imgId}`, {
      method: 'DELETE',
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(d1.status, 200);
    const tid = d1.json.trash_id;

    // Still referenced by trash -> NOT in cold deletions yet!
    const delCheck1 = await api('/api/cold/deletions', { headers: { 'X-API-Token': COLD_TOKEN } });
    assert.equal(delCheck1.json.items.some((x) => x.sha256 === imgSha), false);

    // Permanently delete from trash -> ref_count drops to 0 -> appears in /api/cold/deletions!
    const pd = await api(`/api/trash/${tid}`, { method: 'DELETE', headers: { 'X-API-Token': OWNER_TOKEN } });
    assert.equal(pd.status, 200);

    const delCheck2 = await api('/api/cold/deletions', { headers: { 'X-API-Token': COLD_TOKEN } });
    assert.equal(delCheck2.json.items.some((x) => x.sha256 === imgSha), true);

    const ackDel = await api('/api/cold/deletions/ack', {
      method: 'POST',
      headers: { 'X-API-Token': COLD_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ sha256: imgSha }),
    });
    assert.equal(ackDel.status, 200);
    assert.equal(ackDel.json.acked, 1);

    // Owner JSON backup snapshot
    const snap = await api('/api/admin/export-snapshot', { headers: { 'X-API-Token': OWNER_TOKEN } });
    assert.equal(snap.status, 200);
    assert.equal(snap.json.snapshot.schema_version, 3);
    assert.ok(snap.json.snapshot.blobs.length >= 2);
  });

  console.log(`\nALL ${passed}/${passed} V3 STAGE-1 STORAGE TESTS PASSED!`);
} finally {
  server.close();
  mockBridge.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
