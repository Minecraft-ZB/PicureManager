/**
 * Integration tests for V2 Stage 3 Pluggable Async AI Tagging Pipeline:
 * 1. Pending items created on ai_auto_classify=true libraries (and skipped on ai_auto_classify=false)
 * 2. Least-privilege PM_TAGGER_TOKEN access control (allowed on /api/tagging/*, blocked 403 elsewhere; staff/user blocked 403 on /api/tagging/*)
 * 3. Claim -> media fetch (auto crisp original for small JPG, thumb for video) -> lease expiration auto-retry
 * 4. Apply rich universal + OCR + car-mod tags -> immediate searchability (exact, OCR text, aliases, homophone, folder!)
 * 5. Queue compaction (tagging_queue.jsonl pruned cleanly) & failure retry backoff (3 attempts -> failed)
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v2-tagging-'));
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

const OWNER_TOKEN = 'owner_tag_test_token_123456';
const STAFF_TOKEN = 'staff_tag_test_token_123456';
const TAGGER_TOKEN = 'tagger_worker_secret_987654';

process.env.PORT = '0';
process.env.PM_API_TOKEN = OWNER_TOKEN;
process.env.PM_STAFF_TOKEN = STAFF_TOKEN;
process.env.PM_TAGGER_TOKEN = TAGGER_TOKEN;
process.env.PM_TAG_LEASE_MS = '300';
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = path.join(catalogDir, 'search_catalog.json');

const { createAppServer } = await import('../services/picture-api/server.mjs');
const server = createAppServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const baseUrl = `http://127.0.0.1:${server.address().port}`;

async function api(p, opts = {}) {
  const res = await fetch(`${baseUrl}${p}`, opts);
  const text = await res.text();
  let json = null;
  try {
    json = JSON.parse(text);
  } catch {}
  return { status: res.status, headers: res.headers, text, json };
}

// Tiny valid JPEG, GIF & MP4 payloads
const fakeJpg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(200, 0x41), Buffer.from([0xff, 0xd9])]);
const fakeGif = Buffer.concat([Buffer.from('GIF89a'), Buffer.alloc(150, 0x33)]);
const fakeThumb = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(120, 0x42), Buffer.from([0xff, 0xd9])]);
const fakeMp4 = Buffer.concat([Buffer.from('00000018667479706d70343200000000', 'hex'), Buffer.alloc(240, 0x55)]);

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS [${passed}] ${name}`);
}

try {
  // 1. Create two custom libraries: AI=true and AI=false
  let libAiOn;
  let libAiOff;
  await test('Create AI-on and AI-off libraries', async () => {
    const r1 = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '测试AI开库', enabled: true, is_upload_target: true, ai_auto_classify: true }),
    });
    assert.equal(r1.status, 201);
    libAiOn = r1.json.libraries.find((l) => l.name === '测试AI开库');
    assert.ok(libAiOn);

    const r2 = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '测试AI关库', enabled: true, is_upload_target: false, ai_auto_classify: false }),
    });
    assert.equal(r2.status, 201);
    libAiOff = r2.json.libraries.find((l) => l.name === '测试AI关库');
    assert.ok(libAiOff);
  });

  // 2. Upload meme JPG + car-part GIF (+ thumb) + manual-only MP4 into AI-on, and 1 JPG into AI-off
  let jpgId;
  let gifId;
  let mp4Id;
  await test('Upload image + GIF + manual-only video into AI-on library and image into AI-off library', async () => {
    const shaJpg = crypto.createHash('sha256').update(fakeJpg).digest('hex');
    const rJpg = await api('/api/sync/upload', {
      method: 'POST',
      headers: {
        'X-API-Token': OWNER_TOKEN,
        'X-Library-Ids': libAiOn.id,
        'Content-Type': 'image/jpeg',
        'X-Mime-Type': 'image/jpeg',
        'X-File-Sha256': shaJpg,
        'X-Folder': encodeURIComponent('测试相册'),
        'X-Filename': encodeURIComponent('meme_cat.jpg'),
      },
      body: fakeJpg,
    });
    assert.equal(rJpg.status, 201);
    assert.equal(rJpg.json.item.tag_status, 'pending');
    jpgId = rJpg.json.id;

    const shaGif = crypto.createHash('sha256').update(fakeGif).digest('hex');
    const rGif = await api('/api/sync/upload', {
      method: 'POST',
      headers: {
        'X-API-Token': OWNER_TOKEN,
        'X-Library-Ids': libAiOn.id,
        'Content-Type': 'image/gif',
        'X-Mime-Type': 'image/gif',
        'X-File-Sha256': shaGif,
        'X-Folder': encodeURIComponent('测试相册'),
        'X-Filename': encodeURIComponent('headlight.gif'),
      },
      body: fakeGif,
    });
    assert.equal(rGif.status, 201);
    assert.equal(rGif.json.item.tag_status, 'pending');
    gifId = rGif.json.id;

    const rTh = await api(`/api/sync/thumb?id=${gifId}&library_ids=${libAiOn.id}`, {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'image/jpeg' },
      body: fakeThumb,
    });
    assert.equal(rTh.status, 200);

    // Upload MP4 -> V3 T3: video is strictly manual-only (tag_status='manual', never auto-claimed!)
    const shaMp4 = crypto.createHash('sha256').update(fakeMp4).digest('hex');
    const rMp4 = await api('/api/sync/upload', {
      method: 'POST',
      headers: {
        'X-API-Token': OWNER_TOKEN,
        'X-Library-Ids': libAiOn.id,
        'Content-Type': 'video/mp4',
        'X-Mime-Type': 'video/mp4',
        'X-File-Sha256': shaMp4,
        'X-Folder': encodeURIComponent('视频目录'),
        'X-Filename': encodeURIComponent('headlight.mp4'),
        'X-Duration-Ms': '9000',
      },
      body: fakeMp4,
    });
    assert.equal(rMp4.status, 201);
    assert.equal(rMp4.json.item.tag_status, 'manual');
    mp4Id = rMp4.json.id;

    // Upload to AI-off library -> must stay tag_status='disabled' and NOT be claimable
    const fakeJpg2 = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(180, 0x43), Buffer.from([0xff, 0xd9])]);
    const sha2 = crypto.createHash('sha256').update(fakeJpg2).digest('hex');
    const rOff = await api('/api/sync/upload', {
      method: 'POST',
      headers: {
        'X-API-Token': OWNER_TOKEN,
        'X-Library-Ids': libAiOff.id,
        'Content-Type': 'image/jpeg',
        'X-Mime-Type': 'image/jpeg',
        'X-File-Sha256': sha2,
        'X-Folder': encodeURIComponent('不打标'),
        'X-Filename': encodeURIComponent('no_ai.jpg'),
      },
      body: fakeJpg2,
    });
    assert.equal(rOff.status, 201);
    assert.equal(rOff.json.item.tag_status, 'disabled');
  });

  // 3. Access control: staff blocked 403 on /api/tagging/*; tagger token allowed on /api/tagging/* but blocked 403 on /api/libraries
  await test('Strict least-privilege ACL on /api/tagging/* and PM_TAGGER_TOKEN', async () => {
    const staffTry = await api('/api/tagging/status', { headers: { 'X-API-Token': STAFF_TOKEN } });
    assert.equal(staffTry.status, 403);

    const taggerOnLibs = await api('/api/libraries', { headers: { 'X-API-Token': TAGGER_TOKEN } });
    assert.equal(taggerOnLibs.status, 403);

    const taggerStatus = await api('/api/tagging/status', { headers: { 'X-API-Token': TAGGER_TOKEN } });
    assert.equal(taggerStatus.status, 200);
    assert.equal(taggerStatus.json.pending, 2);
    assert.equal(taggerStatus.json.manual, 1);
    assert.equal(taggerStatus.json.disabled, 1);
  });

  // 4. Claim pending items, download media (original for small JPG, JPEG thumb for GIF), verify video is skipped
  await test('Claim batch + auto media variant download + lease exclusivity', async () => {
    const c1 = await api('/api/tagging/claim', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ limit: 10, worker_id: 'sg-test-1' }),
    });
    assert.equal(c1.status, 200);
    assert.equal(c1.json.claimed, 2);
    assert.equal(c1.json.items.some((x) => x.id === mp4Id), false);

    // Second immediate claim should return 0 (items are leased)
    const c2 = await api('/api/tagging/claim', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ limit: 10, worker_id: 'sg-test-2' }),
    });
    assert.equal(c2.status, 200);
    assert.equal(c2.json.claimed, 0);

    // Fetch auto media for JPG (returns full crisp 206B original) and GIF (returns 126B JPEG thumb!)
    const mJpg = await fetch(`${baseUrl}/api/tagging/media/${libAiOn.id}/${jpgId}?variant=auto`, {
      headers: { 'X-API-Token': TAGGER_TOKEN },
    });
    assert.equal(mJpg.status, 200);
    assert.equal((await mJpg.arrayBuffer()).byteLength, fakeJpg.length);

    const mGif = await fetch(`${baseUrl}/api/tagging/media/${libAiOn.id}/${gifId}?variant=auto`, {
      headers: { 'X-API-Token': TAGGER_TOKEN },
    });
    assert.equal(mGif.status, 200);
    assert.equal(mGif.headers.get('content-type'), 'image/jpeg');
    assert.equal((await mGif.arrayBuffer()).byteLength, fakeThumb.length);
  });

  // 5. Lease expiration auto-reclaims stale 'processing' items (simulates worker crash!)
  await test('Expired processing lease auto-reclaims cleanly', async () => {
    await new Promise((r) => setTimeout(r, 380));
    const c3 = await api('/api/tagging/claim', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ limit: 10, worker_id: 'sg-test-recovery' }),
    });
    assert.equal(c3.status, 200);
    assert.equal(c3.json.claimed, 2);
  });

  // 6. Apply rich AI tags (meme OCR + car-part video) -> immediate searchability & queue compaction!
  await test('Apply tags -> immediate exact, OCR, homophone, and folder search + queue compacted', async () => {
    const applyRes = await api('/api/tagging/apply', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'gemini-4-carbon-low',
        results: [
          {
            library_id: libAiOn.id,
            id: jpgId,
            category: 'meme_or_sticker',
            parts: ['表情包', '猫耳', '看书'],
            color: '紫色',
            ocr_text: '如何装糖哄用户开心',
            aliases: ['紫发猫耳', '哄用户开心', '二次元表情包', '捧书', '粉色小猪', '敲键盘', '2026'],
            summary: '紫发猫耳二次元角色捧着书本，封面写着「如何装糖哄用户开心」',
            confidence: 'high',
          },
          {
            library_id: libAiOn.id,
            id: gifId,
            category: 'car_mod_sample',
            brand: '奔驰',
            model: 'G级',
            parts: ['大灯', '散件未装车'],
            color: '黑色',
            standalone: true,
            aliases: ['大G大灯', '车灯总成', '改装大灯'],
            summary: '奔驰大G黑色圆形改装大灯总成未装车实物动图',
            confidence: 'high',
          },
        ],
      }),
    });
    assert.equal(applyRes.status, 200);
    assert.equal(applyRes.json.applied, 2);

    // Search by OCR phrase on meme!
    const sOcr = await api(`/api/search?q=${encodeURIComponent('哄用户开心')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sOcr.status, 200);
    assert.equal(sOcr.json.total, 1);
    assert.equal(sOcr.json.items[0].id, jpgId);
    assert.equal(sOcr.json.items[0].tag_status, 'done');
    assert.equal(sOcr.json.items[0].ocr_text, '如何装糖哄用户开心');

    // Search by homophone car term on GIF! ("大鸡大灯" -> 大G + 大灯!)
    const sCar = await api(`/api/search?q=${encodeURIComponent('大鸡大灯')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sCar.status, 200);
    assert.equal(sCar.json.total, 1);
    assert.equal(sCar.json.items[0].id, gifId);
    assert.equal(sCar.json.items[0].brand, '奔驰');

    // Search by original user album folder still works after AI overwrote summary!
    const sFolder = await api(`/api/search?q=${encodeURIComponent('测试相册')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sFolder.status, 200);
    assert.equal(sFolder.json.total, 2);

    // Queue file compacted cleanly to 0 pending lines & status pending === 0
    const st = await api('/api/tagging/status', { headers: { 'X-API-Token': TAGGER_TOKEN } });
    assert.equal(st.json.pending, 0);
    assert.equal(st.json.done, 2);
    const qPath = path.join(usersRoot, 'tagging_queue.jsonl');
    const qLines = fs.existsSync(qPath) ? fs.readFileSync(qPath, 'utf8').trim().split('\n').filter(Boolean) : [];
    assert.equal(qLines.length, 0);
  });

  // 7. WeChat live typing (mode=sentence): triggers on AI tags/OCR/short keywords, ignores normal chat noise!
  await test('WeChat mode=sentence triggers on AI custom tags/OCR/short phrases without casual-chat false positives', async () => {
    const positiveCases = [
      ['哄用户开心', jpgId],
      ['给我发个敲键盘的图', jpgId],
      ['小猪', jpgId],
      ['发个小猪', jpgId],
      ['紫发猫耳', jpgId],
      ['猫耳', jpgId],
      ['如何装糖哄用户开心', jpgId],
      ['发一下大G大灯', gifId],
    ];
    for (const [sentence, expectedId] of positiveCases) {
      const r = await api(`/api/search?mode=sentence&q=${encodeURIComponent(sentence)}`, {
        headers: { 'X-API-Token': OWNER_TOKEN },
      });
      assert.equal(r.status, 200, `sentence=${sentence}`);
      assert.equal(r.json.triggered, true, `expected triggered=true for "${sentence}"`);
      assert.ok(r.json.suggested_query.length >= 2, `expected suggested_query for "${sentence}"`);
      assert.ok(
        r.json.items.some((it) => it.id === expectedId),
        `expected ${expectedId} in items for "${sentence}", got ${JSON.stringify(r.json.items.map((x) => x.id))}`
      );
      // Verify tapping "展开全部" (mode=query with suggested_query) also hits!
      const expand = await api(`/api/search?mode=query&q=${encodeURIComponent(r.json.suggested_query)}`, {
        headers: { 'X-API-Token': OWNER_TOKEN },
      });
      assert.equal(expand.status, 200);
      assert.ok(
        expand.json.items.some((it) => it.id === expectedId),
        `expand "${r.json.suggested_query}" (from "${sentence}") must match ${expectedId}`
      );
    }

    const negativeCases = [
      '今天晚上吃什么',
      '好的收到',
      '2026年计划安排',
      '给我发个视频看看',
      '测试相册',
      '最近变化挺大的',
      '变化',
      '开心',
    ];
    for (const sentence of negativeCases) {
      const r = await api(`/api/search?mode=sentence&q=${encodeURIComponent(sentence)}`, {
        headers: { 'X-API-Token': OWNER_TOKEN },
      });
      assert.equal(r.status, 200);
      assert.equal(r.json.triggered, false, `expected triggered=false for casual chat "${sentence}", got ${JSON.stringify(r.json)}`);
    }
  });

  // 8. Failure backoff -> retries up to 3 attempts then marks 'failed'
  await test('Failure backoff marks permanently failed after 3 attempts', async () => {
    const fakeJpg3 = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(160, 0x44), Buffer.from([0xff, 0xd9])]);
    const sha3 = crypto.createHash('sha256').update(fakeJpg3).digest('hex');
    const r3 = await api('/api/sync/upload', {
      method: 'POST',
      headers: {
        'X-API-Token': OWNER_TOKEN,
        'X-Library-Ids': libAiOn.id,
        'Content-Type': 'image/jpeg',
        'X-Mime-Type': 'image/jpeg',
        'X-File-Sha256': sha3,
        'X-Folder': encodeURIComponent('异常测试'),
        'X-Filename': encodeURIComponent('bad.jpg'),
      },
      body: fakeJpg3,
    });
    const badId = r3.json.id;
    for (let attempt = 1; attempt <= 3; attempt++) {
      const cl = await api('/api/tagging/claim', {
        method: 'POST',
        headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
        body: JSON.stringify({ limit: 5, worker_id: 'sg-fail-test' }),
      });
      assert.equal(cl.json.claimed, 1);
      await api('/api/tagging/apply', {
        method: 'POST',
        headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
        body: JSON.stringify({ results: [{ library_id: libAiOn.id, id: badId, status: 'failed', error: 'simulated decode error' }] }),
      });
    }
    const st = await api('/api/tagging/status', { headers: { 'X-API-Token': TAGGER_TOKEN } });
    assert.equal(st.json.pending, 0);
    assert.equal(st.json.failed, 1);
  });

  console.log(`\nALL ${passed}/${passed} V2 STAGE-3 TAGGING TESTS PASSED!`);
} finally {
  server.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
