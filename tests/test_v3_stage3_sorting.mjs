/**
 * V3 Stage 3 Regression Tests (S1-S6):
 * - S1: True cross-library chronological interleaving (EXIF taken_at_ms > uploaded_at_ms > cap)
 * - S2: Gallery sort & filter pills (sort=latest|frequent|size|starred|relevance, filter=all|starred|video|gif|untagged)
 * - S3: Composite ranking for query & WeChat sentence mode (matchScore + star +45 + 30-day half-life decayed send_count)
 * - S4: 1-tap Star/Unstar on both custom & legacy items + persistence + staff ACL check
 * - S5: Silent send_count recording (custom + legacy + blob LRU touch) + reset-stats (item/library/global + ACL)
 * - S6: dHash first-screen burst diversity (Hamming <= 6 near-duplicates shifted behind first screen, zero drops)
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS [${passed}] ${name}`);
}

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v3-stage3-'));
const usersRoot = path.join(tmpDir, 'users');
const samplesRoot = path.join(tmpDir, 'samples');
const privateRoot = path.join(tmpDir, 'private');
const catalogDir = path.join(tmpDir, 'catalog');
fs.mkdirSync(path.join(samplesRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'previews'), { recursive: true });
fs.mkdirSync(catalogDir, { recursive: true });

const LEGACY_ID_1 = '1111222233334444';
const LEGACY_ID_2 = '5555666677778888';

fs.writeFileSync(
  path.join(catalogDir, 'search_catalog.json'),
  JSON.stringify({
    generated_at: '2026-01-15T00:00:00Z',
    items: [
      {
        id: LEGACY_ID_1,
        scope: 'sample',
        pool: 'classified',
        folder: '库里南',
        brand: '劳斯莱斯',
        model: '库里南',
        kit: 'Mansory',
        parts: ['前杠'],
        aliases: ['前包围'],
        summary: '历史样品库库里南Mansory前杠',
        cap: '2026-02-15',
        dhash: '1122334455667788',
      },
      {
        id: LEGACY_ID_2,
        scope: 'sample',
        pool: 'classified',
        folder: '大G',
        brand: '奔驰',
        model: 'G级',
        kit: 'AMG套件',
        parts: ['尾翼'],
        aliases: [],
        summary: '历史样品库大G尾翼',
        cap: '2025-05-01',
        dhash: 'aabbccddeeff0011',
      },
    ],
  })
);

const OWNER_TOKEN = 'owner_v3s3_token_12345678';
const STAFF_TOKEN = 'staff_v3s3_token_12345678';
const TAGGER_TOKEN = 'tagger_v3s3_token_12345678';

process.env.PORT = '0';
process.env.PM_API_TOKEN = OWNER_TOKEN;
process.env.PM_STAFF_TOKEN = STAFF_TOKEN;
process.env.PM_TAGGER_TOKEN = TAGGER_TOKEN;
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = path.join(catalogDir, 'search_catalog.json');

const { createAppServer } = await import('../services/picture-api/server.mjs');
let server = createAppServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
let baseUrl = `http://127.0.0.1:${server.address().port}`;

async function api(p, opts = {}) {
  const res = await fetch(`${baseUrl}${p}`, opts);
  const text = await res.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch {}
  return { status: res.status, json, text };
}

function makeFakeBytes(header, size, seed) {
  const body = Buffer.alloc(Math.max(16, size - header.length), seed);
  // Embed unique seed bytes near front so sha256 is distinct
  body.writeUInt32BE(seed >>> 0, 0);
  body.writeUInt32BE((size ^ (seed * 2654435761)) >>> 0, 4);
  return Buffer.concat([header, body]);
}

async function uploadMedia({ libId, filename, mime, bytes, takenAtMs = 0, dhash = '', folder = '测试' }) {
  const sha = crypto.createHash('sha256').update(bytes).digest('hex');
  const headers = {
    'X-API-Token': OWNER_TOKEN,
    'X-Library-Ids': libId,
    'Content-Type': mime,
    'X-Mime-Type': mime,
    'X-File-Sha256': sha,
    'X-Folder': encodeURIComponent(folder),
    'X-Filename': encodeURIComponent(filename),
  };
  if (takenAtMs > 0) headers['X-Taken-At'] = String(takenAtMs);
  if (dhash) headers['X-File-Dhash'] = dhash;
  const r = await api('/api/sync/upload', { method: 'POST', headers, body: bytes });
  assert.ok(r.status === 200 || r.status === 201, `upload failed: ${r.status} ${r.text}`);
  return r.json;
}

try {
  // Enable legacy sample library
  const enLeg = await api('/api/libraries/lib_legacy_samples', {
    method: 'PATCH',
    headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
    body: JSON.stringify({ enabled: true }),
  });
  assert.equal(enLeg.status, 200);

  // Create two custom libraries: Lib A (car_mod) and Lib B (manual_only)
  const createLibA = await api('/api/libraries', {
    method: 'POST',
    headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: '改装库A', tag_profile: 'car_mod', enabled: true }),
  });
  assert.equal(createLibA.status, 201);
  const libA = createLibA.json.library.id;

  const createLibB = await api('/api/libraries', {
    method: 'POST',
    headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: '手工库B', tag_profile: 'manual_only', enabled: true }),
  });
  assert.equal(createLibB.status, 201);
  const libB = createLibB.json.library.id;

  const JPG_HDR = Buffer.from([0xff, 0xd8, 0xff, 0xe0]);
  const GIF_HDR = Buffer.from('GIF89a');
  const MP4_HDR = Buffer.from([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]);

  // Upload items with deliberately interleaved EXIF timestamps across Lib A, Lib B & legacy
  const ts1 = Date.parse('2026-06-01T10:00:00Z'); // newest (Lib B)
  const ts2 = Date.parse('2026-04-01T10:00:00Z'); // 2nd (Lib A)
  const ts3 = Date.parse('2026-03-01T10:00:00Z'); // 3rd (Lib B - GIF)
  // LEGACY_ID_1 cap = 2026-02-15 (4th)
  const ts4 = Date.parse('2026-01-01T10:00:00Z'); // 5th (Lib A - MP4 largest)
  // LEGACY_ID_2 cap = 2025-05-01 (6th)

  const itemBNewest = await uploadMedia({
    libId: libB,
    filename: 'manual_untagged.jpg',
    mime: 'image/jpeg',
    bytes: makeFakeBytes(JPG_HDR, 800, 101),
    takenAtMs: ts1,
    dhash: '0011223344556677',
  });
  const itemAMid = await uploadMedia({
    libId: libA,
    filename: 'cullinan_a.jpg',
    mime: 'image/jpeg',
    bytes: makeFakeBytes(JPG_HDR, 1500, 102),
    takenAtMs: ts2,
    dhash: '8899aabbccddeeff',
  });
  const itemBGif = await uploadMedia({
    libId: libB,
    filename: 'shiba_meme.gif',
    mime: 'image/gif',
    bytes: makeFakeBytes(GIF_HDR, 2400, 103),
    takenAtMs: ts3,
  });
  const itemAVideo = await uploadMedia({
    libId: libA,
    filename: 'exhaust_sound.mp4',
    mime: 'video/mp4',
    bytes: makeFakeBytes(MP4_HDR, 9500, 104),
    takenAtMs: ts4,
  });

  // Tag itemAMid via tagger API so it is NOT untagged
  const tagRes = await api('/api/tagging/apply', {
    method: 'POST',
    headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      results: [
        {
          library_id: libA,
          id: itemAMid.id,
          status: 'done',
          cat: 'car_mod_sample',
          brand: '劳斯莱斯',
          model: '库里南',
          parts: ['前杠'],
          summary: '库里南碳纤前杠实拍A',
        },
      ],
    }),
  });
  assert.equal(tagRes.status, 200);
  assert.equal(tagRes.json.applied, 1);

  await test('S1: 跨库浏览默认按 EXIF/入库时间真正交错倒序排齐', async () => {
    const res = await api('/api/search?scope=sample&limit=50', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.sort, 'latest');
    assert.equal(res.json.filter, 'all');
    const ids = res.json.items.map((it) => it.id);
    assert.deepEqual(ids, [
      itemBNewest.id,
      itemAMid.id,
      itemBGif.id,
      LEGACY_ID_1,
      itemAVideo.id,
      LEGACY_ID_2,
    ]);
  });

  await test('S2: 图库筛选胶囊 (video / gif / untagged / starred) 与排序 (size)', async () => {
    const videos = await api('/api/search?scope=sample&filter=video', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.deepEqual(videos.json.items.map((i) => i.id), [itemAVideo.id]);

    const gifs = await api('/api/search?scope=sample&filter=gif', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.deepEqual(gifs.json.items.map((i) => i.id), [itemBGif.id]);

    const untagged = await api('/api/search?scope=sample&filter=untagged', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    const untaggedIds = untagged.json.items.map((i) => i.id);
    assert.ok(untaggedIds.includes(itemBNewest.id), 'manual_only jpg should be untagged');
    assert.ok(untaggedIds.includes(itemBGif.id), 'manual_only gif should be untagged');
    assert.ok(untaggedIds.includes(itemAVideo.id), 'manual video should be untagged');
    assert.ok(!untaggedIds.includes(itemAMid.id), 'AI-tagged jpg must not be untagged');
    assert.ok(!untaggedIds.includes(LEGACY_ID_1), 'legacy tagged item must not be untagged');

    // Add manual user_tag to video -> disappears from untagged immediately!
    const tagVid = await api(`/api/libraries/${libA}/items/${itemAVideo.id}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_user_tags: ['声浪实拍'] }),
    });
    assert.equal(tagVid.status, 200);
    const untaggedAfter = await api('/api/search?scope=sample&filter=untagged', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.ok(!untaggedAfter.json.items.some((i) => i.id === itemAVideo.id));

    // sort=size puts 9500-byte MP4 first, then 2400-byte GIF, then 1500-byte JPG, then 800-byte JPG
    const bySize = await api('/api/search?scope=sample&sort=size', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(bySize.json.sort, 'size');
    assert.deepEqual(
      bySize.json.items.slice(0, 4).map((i) => i.id),
      [itemAVideo.id, itemBGif.id, itemAMid.id, itemBNewest.id]
    );
  });

  await test('S4: 单击收藏/取消收藏 (自定义库 + 历史库 + 只读口令拒绝 + 重启持久化)', async () => {
    // Staff rejected
    const staffDeny = await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': STAFF_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: libA, id: itemAMid.id, starred: true }),
    });
    assert.equal(staffDeny.status, 403);

    // Star custom item & legacy item
    const s1 = await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: libA, id: itemAMid.id, starred: true }),
    });
    assert.equal(s1.status, 200);
    assert.equal(s1.json.starred, true);
    assert.equal(s1.json.item.starred, true);

    const s2 = await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: 'lib_legacy_samples', id: LEGACY_ID_1, starred: true }),
    });
    assert.equal(s2.status, 200);
    assert.equal(s2.json.starred, true);
    assert.equal(s2.json.item.starred, true);

    const starredOnly = await api('/api/search?scope=sample&filter=starred', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.deepEqual(starredOnly.json.items.map((i) => i.id), [itemAMid.id, LEGACY_ID_1]);

    // Unstar legacy item
    const u2 = await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: 'lib_legacy_samples', id: LEGACY_ID_1, starred: false }),
    });
    assert.equal(u2.status, 200);
    assert.equal(u2.json.starred, false);

    // Verify SQLite persistence directly with a fresh StorageDb instance (simulating process restart)
    const { StorageDb } = await import('../services/picture-api/storage_db.mjs');
    const freshDb = new StorageDb(usersRoot);
    try {
      const persistedCustom = freshDb.getLibraryItem(libA, itemAMid.id);
      assert.equal(persistedCustom.starred, true, 'custom item star must persist in SQLite');
      const persistedLegacy = freshDb.getLegacyItemPrefs('lib_legacy_samples', LEGACY_ID_1);
      assert.equal(persistedLegacy.starred, false, 'legacy item unstar must persist in SQLite');
    } finally {
      freshDb.close();
    }
  });

  await test('S3 + S5: 发图静默计次、30天半衰期时间衰减、综合排位 (收藏 > 近期常发 > 180天陈旧高次 > 未发) 与重置', async () => {
    // Unstar itemAMid first so we build a clean 4-way Cullinan front bumper race!
    await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: libA, id: itemAMid.id, starred: false }),
    });

    // Upload 3 more identical-relevance Cullinan front bumper samples with distinct dHash
    const cStar = await uploadMedia({
      libId: libA,
      filename: 'cullinan_star.jpg',
      mime: 'image/jpeg',
      bytes: makeFakeBytes(JPG_HDR, 1100, 201),
      takenAtMs: Date.parse('2026-01-10T00:00:00Z'),
      dhash: '0000ffff0000ffff',
    });
    const cRecent = await uploadMedia({
      libId: libA,
      filename: 'cullinan_recent.jpg',
      mime: 'image/jpeg',
      bytes: makeFakeBytes(JPG_HDR, 1100, 202),
      takenAtMs: Date.parse('2026-01-11T00:00:00Z'),
      dhash: 'ffff0000ffff0000',
    });
    const cStale = await uploadMedia({
      libId: libA,
      filename: 'cullinan_stale.jpg',
      mime: 'image/jpeg',
      bytes: makeFakeBytes(JPG_HDR, 1100, 203),
      takenAtMs: Date.parse('2026-01-12T00:00:00Z'),
      dhash: '0f0f0f0f0f0f0f0f',
    });

    const tRes = await api('/api/tagging/apply', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        results: [cStar, cRecent, cStale].map((it) => ({
          library_id: libA,
          id: it.id,
          status: 'done',
          cat: 'car_mod_sample',
          brand: '劳斯莱斯',
          model: '库里南',
          parts: ['前杠'],
          summary: '库里南碳纤前杠',
        })),
      }),
    });
    assert.equal(tRes.json.applied, 3);

    // Star cStar (+45)
    await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: libA, id: cStar.id, starred: true }),
    });

    // Record 2 fresh sends on cRecent (+20) by owner, plus verify staff ACL:
    // staff can record send on lib_legacy_samples, but cannot touch unshared custom libA!
    for (let k = 0; k < 2; k++) {
      const rec = await api('/api/items/record-send', {
        method: 'POST',
        headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          items: [
            { library_id: libA, id: cRecent.id },
            { library_id: 'lib_legacy_samples', id: LEGACY_ID_2 },
          ],
        }),
      });
      assert.equal(rec.status, 200);
      assert.equal(rec.json.recorded, 2);
    }
    const staffRec = await api('/api/items/record-send', {
      method: 'POST',
      headers: { 'X-API-Token': STAFF_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        items: [
          { library_id: libA, id: cRecent.id },
          { library_id: 'lib_legacy_samples', id: LEGACY_ID_2 },
        ],
      }),
    });
    assert.equal(staffRec.status, 200);
    assert.equal(staffRec.json.recorded, 1, 'staff records legacy sample only, denied on unshared custom lib');
    assert.equal(staffRec.json.failed, 1);

    // Simulate 10 stale sends from 180 days ago on cStale directly in SQLite (6 half-lives -> 100/64 = ~1.6 pts)
    const staleMs = Date.now() - 180 * 24 * 60 * 60 * 1000;
    const db = new DatabaseSync(path.join(usersRoot, 'metadata.sqlite'));
    db.prepare('UPDATE library_items SET send_count = 10, last_sent_at_ms = ? WHERE library_id = ? AND id = ?')
      .run(staleMs, libA, cStale.id);
    db.close();
    // Invalidate libA in-memory catalog cache cleanly via star=false no-op
    await api('/api/items/star', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: libA, id: cStale.id, starred: false }),
    });

    // Verify query search ranking inside libA: cStar > cRecent > cStale > itemAMid
    const qRes = await api(`/api/search?library_id=${libA}&q=${encodeURIComponent('库里南前杠')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(qRes.status, 200);
    assert.deepEqual(
      qRes.json.items.map((i) => i.id),
      [cStar.id, cRecent.id, cStale.id, itemAMid.id]
    );
    assert.ok(qRes.json.items[0].match_reasons.includes('⭐收藏置顶'));
    assert.equal(qRes.json.items[1].send_count, 2);
    assert.ok(qRes.json.items[1].last_sent_at_ms > 0);

    // Verify WeChat sentence mode also honors star + decayed frequency!
    const sRes = await api(`/api/search?library_id=${libA}&mode=sentence&q=${encodeURIComponent('老板发一下库里南前杠实拍')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sRes.status, 200);
    assert.equal(sRes.json.triggered, true);
    assert.deepEqual(
      sRes.json.items.map((i) => i.id),
      [cStar.id, cRecent.id, cStale.id, itemAMid.id]
    );

    // Verify sort=frequent ranks recent 2 sends ABOVE 180-day stale 10 sends!
    const freqRes = await api(`/api/search?library_id=${libA}&sort=frequent`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(freqRes.json.items[0].id, cRecent.id, 'recent sends must beat 180-day decayed sends in sort=frequent');
    assert.equal(freqRes.json.items[1].id, cStale.id);

    // Verify staff cannot reset stats (403)
    const denyReset = await api('/api/items/reset-stats', {
      method: 'POST',
      headers: { 'X-API-Token': STAFF_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({}),
    });
    assert.equal(denyReset.status, 403);

    // Reset single item stats (cRecent)
    const resetOne = await api('/api/items/reset-stats', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: libA, id: cRecent.id }),
    });
    assert.equal(resetOne.status, 200);
    assert.equal(resetOne.json.reset_count, 1);

    // Reset all remaining stats globally (including cStale & LEGACY_ID_2)
    const resetAll = await api('/api/items/reset-stats', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({}),
    });
    assert.equal(resetAll.status, 200);
    assert.ok(resetAll.json.reset_count >= 2, `expected >=2 resets, got ${resetAll.json.reset_count}`);

    // Verify send_count is now 0 across all items (both custom and legacy)
    const checkZero = await api('/api/search?scope=sample&limit=50', {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    for (const it of checkZero.json.items) {
      assert.equal(it.send_count, 0, `item ${it.id} should have send_count=0 after global reset`);
      assert.equal(it.last_sent_at_ms, 0);
    }
  });

  await test('S6: dHash 连拍相似图第一屏自动打散且零丢图', async () => {
    const createBurstLib = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '连拍测试库', tag_profile: 'car_mod', enabled: true }),
    });
    const burstLib = createBurstLib.json.library.id;

    // 5 near-duplicate burst shots (Hamming distance 1-4 bits from 'ffffffff00000000'), newest timestamps so they'd normally take slots 0..4
    const burstHashes = [
      'ffffffff00000000',
      'ffffffff00000001',
      'ffffffff00000003',
      'ffffffff00000007',
      'ffffffff0000000f',
    ];
    // 11 completely distinct angles (large Hamming distances >= 16 bits apart)
    const distinctHashes = [
      '00000000ffffffff',
      '0f0f0f0f0f0f0f0f',
      'f0f0f0f0f0f0f0f0',
      '00ff00ff00ff00ff',
      'ff00ff00ff00ff00',
      '3333333333333333',
      'cccccccccccccccc',
      '5555555555555555',
      'aaaaaaaaaaaaaaaa',
      '123456789abcdef0',
      'fedcba9876543210',
    ];

    const burstIds = [];
    const distinctIds = [];
    const tagBatch = [];

    for (let i = 0; i < burstHashes.length; i++) {
      const up = await uploadMedia({
        libId: burstLib,
        filename: `burst_${i}.jpg`,
        mime: 'image/jpeg',
        bytes: makeFakeBytes(JPG_HDR, 1200, 300 + i),
        takenAtMs: Date.parse('2026-07-01T12:00:00Z') - i * 1000,
        dhash: burstHashes[i],
      });
      burstIds.push(up.id);
      tagBatch.push({
        library_id: burstLib,
        id: up.id,
        status: 'done',
        cat: 'car_mod_sample',
        brand: '保时捷',
        model: '911',
        parts: ['尾翼'],
        summary: `保时捷911连拍角度${i}`,
      });
    }

    for (let i = 0; i < distinctHashes.length; i++) {
      const up = await uploadMedia({
        libId: burstLib,
        filename: `angle_${i}.jpg`,
        mime: 'image/jpeg',
        bytes: makeFakeBytes(JPG_HDR, 1200, 400 + i),
        takenAtMs: Date.parse('2026-06-15T12:00:00Z') - i * 1000,
        dhash: distinctHashes[i],
      });
      distinctIds.push(up.id);
      tagBatch.push({
        library_id: burstLib,
        id: up.id,
        status: 'done',
        cat: 'car_mod_sample',
        brand: '保时捷',
        model: '911',
        parts: ['尾翼'],
        summary: `保时捷911不同角度${i}`,
      });
    }

    const tr = await api('/api/tagging/apply', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ results: tagBatch }),
    });
    assert.equal(tr.json.applied, 16);

    const searchBurst = await api(`/api/search?library_id=${burstLib}&q=${encodeURIComponent('保时捷911尾翼')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(searchBurst.status, 200);
    assert.equal(searchBurst.json.total, 16, 'zero burst photos dropped');
    const returnedIds = searchBurst.json.items.map((i) => i.id);
    const first12 = returnedIds.slice(0, 12);
    const after12 = returnedIds.slice(12);

    // Slot 0 keeps the best burst shot
    assert.equal(first12[0], burstIds[0], 'top burst shot stays #1');
    // The other 4 near-duplicate burst shots are shifted OUT of the first 12!
    for (let i = 1; i < burstIds.length; i++) {
      assert.ok(!first12.includes(burstIds[i]), `near-duplicate burst_${i} should be pushed behind first 12`);
      assert.ok(after12.includes(burstIds[i]), `near-duplicate burst_${i} must still exist in tail`);
    }
    // All 11 distinct angles occupy the remaining 11 slots of the first screen!
    for (const did of distinctIds) {
      assert.ok(first12.includes(did), `distinct angle ${did} should appear on first screen`);
    }
  });

  console.log(`\nALL V3 STAGE 3 SORTING/STAR/STATS/DHASH TESTS PASSED (${passed}/${passed})!`);
} finally {
  await new Promise((resolve) => server.close(resolve));
  try {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  } catch {}
}
