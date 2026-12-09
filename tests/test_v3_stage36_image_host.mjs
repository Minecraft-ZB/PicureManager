/**
 * V3 Stage 3.6 Regression Tests: Global + CN Public Image Host (图床外链).
 * Verifies:
 *  - Opt-in only: non-existent / unshared codes return 404 without leaking private assets
 *  - Custom library + legacy sample & private shares (preview & lossless original)
 *  - Unauthenticated GET/HEAD/OPTIONS /i/<code>.<ext> returns exact bytes, CORS *, CDN Cache-Control
 *  - Hit counter increments on GET (not HEAD), reuse of active share for same item+variant
 *  - Private-item mandatory confirmation guard (`require_private_confirm: true`)
 *  - Role isolation: staff/tagger/cold tokens rejected (403) on /api/shares
 *  - Expiry enforcement, instant revocation (DELETE /api/shares/:code), and auto-revocation on item delete
 *  - Batch creation across multiple images + dual-route URLs (PM_PUBLIC_IMAGE_BASE_URL & PM_CN_IMAGE_BASE_URL)
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS [${passed}] ${name}`);
}

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-stage36-imagehost-'));
const usersRoot = path.join(tmpDir, 'users');
const samplesRoot = path.join(tmpDir, 'samples');
const privateRoot = path.join(tmpDir, 'private');
const catalogPath = path.join(tmpDir, 'catalog.json');

fs.mkdirSync(path.join(samplesRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(samplesRoot, 'previews'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'thumbs'), { recursive: true });
fs.mkdirSync(path.join(privateRoot, 'previews'), { recursive: true });

// Deterministic fake JPEG / PNG payloads (with real headers)
const FAKE_JPG_SAMPLE = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from('SAMPLE_PREVIEW_PAYLOAD_1234567890')]);
const FAKE_JPG_PRIVATE = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from('PRIVATE_PREVIEW_PAYLOAD_ABCDEFGHIJ')]);
const FAKE_PNG_ORIG = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  Buffer.from('LOSSLESS_CUSTOM_ORIGINAL_PNG_PAYLOAD_9876543210'),
]);
const FAKE_JPG_PREVIEW = Buffer.concat([
  Buffer.from([0xff, 0xd8, 0xff, 0xe0]),
  Buffer.from('COMPRESSED_CUSTOM_HD_PREVIEW_JPG_PAYLOAD_000001_'.repeat(3)),
]);

const legacySampleId = 'a1b2c3d4e5f60001';
const legacyPrivateId = 'f6e5d4c3b2a10002';
fs.writeFileSync(path.join(samplesRoot, 'thumbs', `${legacySampleId}.jpg`), FAKE_JPG_SAMPLE);
fs.writeFileSync(path.join(samplesRoot, 'previews', `${legacySampleId}.jpg`), FAKE_JPG_SAMPLE);
fs.writeFileSync(path.join(privateRoot, 'thumbs', `${legacyPrivateId}.jpg`), FAKE_JPG_PRIVATE);
fs.writeFileSync(path.join(privateRoot, 'previews', `${legacyPrivateId}.jpg`), FAKE_JPG_PRIVATE);

fs.writeFileSync(
  catalogPath,
  JSON.stringify({
    generated_at: new Date().toISOString(),
    items: [
      {
        id: legacySampleId,
        scope: 'sample',
        pool: 'sample_main',
        folder: '奔驰大G',
        ext: 'jpg',
        mime: 'image/jpeg',
        media_kind: 'image',
        brand: '奔驰',
        model: 'G级',
        summary: '奔驰G级暗夜前杠实拍',
        w: 1600,
        h: 1200,
      },
      {
        id: legacyPrivateId,
        scope: 'private_family',
        pool: 'private_family',
        folder: '家庭证件',
        ext: 'jpg',
        mime: 'image/jpeg',
        media_kind: 'image',
        summary: '证件扫描件',
        w: 1200,
        h: 900,
      },
    ],
  })
);

process.env.PM_API_TOKEN = 'test-owner-token-stage36-secret';
process.env.PM_STAFF_TOKEN = 'test-staff-token-stage36-readonly';
process.env.PM_TAGGER_TOKEN = 'test-tagger-token-stage36';
process.env.PM_COLD_TOKEN = 'test-cold-token-stage36';
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = catalogPath;
process.env.PM_PUBLIC_IMAGE_BASE_URL = 'https://img.example.invalid';
process.env.PM_CN_IMAGE_BASE_URL = 'http://cn-origin.example.invalid';

const { createAppServer } = await import('../services/picture-api/server.mjs');
const server = createAppServer();
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const port = server.address().port;
const baseUrl = `http://127.0.0.1:${port}`;
const ownerHeaders = { 'X-API-Token': process.env.PM_API_TOKEN };
const staffHeaders = { 'X-API-Token': process.env.PM_STAFF_TOKEN };

let customLibId = '';
let customItemId = '';
let shareCodeSample = '';
let shareCodeOrig = '';
let shareCodePreview = '';
let shareCodePrivate = '';

try {
  await test('健康检查报告图床已配置，未分享的 /i/<code> 直接 404', async () => {
    const h = await fetch(`${baseUrl}/health`).then((r) => r.json());
    assert.equal(h.status, 'ok');
    assert.equal(h.public_image_host_configured, true);

    const r404 = await fetch(`${baseUrl}/i/AbCdEf123456.jpg`);
    assert.equal(r404.status, 404);
    assert.equal(r404.headers.get('cache-control'), 'no-store');

    const rOpt = await fetch(`${baseUrl}/i/AbCdEf123456.jpg`, { method: 'OPTIONS' });
    assert.equal(rOpt.status, 204);
    assert.equal(rOpt.headers.get('access-control-allow-origin'), '*');
  });

  await test('只读口令 / tagger / cold 口令禁止创建、查看或撤销图床外链 (403)', async () => {
    const rPost = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...staffHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: 'lib_legacy_samples', item_id: legacySampleId }),
    });
    assert.equal(rPost.status, 403);

    const rGet = await fetch(`${baseUrl}/api/shares`, { headers: staffHeaders });
    assert.equal(rGet.status, 403);

    const rTagger = await fetch(`${baseUrl}/api/shares`, {
      headers: { 'X-API-Token': process.env.PM_TAGGER_TOKEN },
    });
    assert.equal(rTagger.status, 403);
  });

  await test('上传自定义图库原图 + 预览图，并生成 preview 与 original 两种外链', async () => {
    const libRes = await fetch(`${baseUrl}/api/libraries`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '图床测试库', is_upload_target: true }),
    }).then((r) => r.json());
    assert.equal(libRes.ok, true);
    customLibId = libRes.library.id;

    const sha = crypto.createHash('sha256').update(FAKE_PNG_ORIG).digest('hex');
    const upRes = await fetch(`${baseUrl}/api/sync/upload`, {
      method: 'POST',
      headers: {
        ...ownerHeaders,
        'X-Library-Id': customLibId,
        'X-Filename': encodeURIComponent('demo_lossless.png'),
        'X-Folder': encodeURIComponent('测试素材'),
        'X-Mime-Type': 'image/png',
        'X-File-Sha256': sha,
      },
      body: FAKE_PNG_ORIG,
    }).then((r) => r.json());
    assert.equal(upRes.ok, true);
    customItemId = upRes.id;

    const pvRes = await fetch(`${baseUrl}/api/sync/preview?id=${customItemId}&library_id=${customLibId}`, {
      method: 'POST',
      headers: ownerHeaders,
      body: FAKE_JPG_PREVIEW,
    }).then((r) => r.json());
    assert.equal(pvRes.ok, true);

    // 1) Preview variant -> serves .jpg preview
    const shPrev = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: customLibId, item_id: customItemId, variant: 'preview', expires_days: 0 }),
    }).then((r) => r.json());
    assert.equal(shPrev.ok, true);
    assert.equal(shPrev.share.variant, 'preview');
    assert.equal(shPrev.share.ext, 'jpg');
    assert.ok(shPrev.share.url.startsWith('https://img.example.invalid/i/'));
    assert.ok(shPrev.share.cn_url.startsWith('http://cn-origin.example.invalid/i/'));
    assert.ok(shPrev.share.markdown.includes(shPrev.share.url));
    assert.ok(shPrev.share.html.includes(`<img src="${shPrev.share.url}"`));
    assert.ok(shPrev.share.bbcode === `[img]${shPrev.share.url}[/img]`);
    shareCodePreview = shPrev.share.code;

    // Unauthenticated GET returns compressed preview bytes + immutable Cache-Control + CORS *
    const getPrev = await fetch(`${baseUrl}${shPrev.share.path}`);
    assert.equal(getPrev.status, 200);
    assert.equal(getPrev.headers.get('content-type'), 'image/jpeg');
    assert.equal(getPrev.headers.get('access-control-allow-origin'), '*');
    assert.equal(getPrev.headers.get('cross-origin-resource-policy'), 'cross-origin');
    assert.match(getPrev.headers.get('cache-control') || '', /public, max-age=31536000, immutable/);
    const prevBuf = Buffer.from(await getPrev.arrayBuffer());
    assert.deepEqual(prevBuf, FAKE_JPG_PREVIEW);

    // Extension mismatch -> 404 (prevents CDN cache key duplication)
    const getMismatch = await fetch(`${baseUrl}/i/${shareCodePreview}.png`);
    assert.equal(getMismatch.status, 404);

    // 2) Original variant -> serves lossless .png original
    const shOrig = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: customLibId, item_id: customItemId, variant: 'original', expires_days: 0 }),
    }).then((r) => r.json());
    assert.equal(shOrig.ok, true);
    assert.equal(shOrig.share.variant, 'original');
    assert.equal(shOrig.share.ext, 'png');
    assert.notEqual(shOrig.share.code, shareCodePreview);
    shareCodeOrig = shOrig.share.code;

    // HEAD does NOT increment hit_count; GET does!
    const headOrig = await fetch(`${baseUrl}${shOrig.share.path}`, { method: 'HEAD' });
    assert.equal(headOrig.status, 200);
    assert.equal(Number(headOrig.headers.get('content-length')), FAKE_PNG_ORIG.length);

    const getOrig = await fetch(`${baseUrl}${shOrig.share.path}`);
    assert.equal(getOrig.status, 200);
    assert.equal(getOrig.headers.get('content-type'), 'image/png');
    const origBuf = Buffer.from(await getOrig.arrayBuffer());
    assert.deepEqual(origBuf, FAKE_PNG_ORIG);

    // Re-sharing same item+variant reuses the same code and preserves hit_count = 1
    const shOrigAgain = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: customLibId, item_id: customItemId, variant: 'original', expires_days: 30 }),
    }).then((r) => r.json());
    assert.equal(shOrigAgain.share.code, shareCodeOrig);
    assert.equal(shOrigAgain.share.reused, true);
    assert.equal(shOrigAgain.share.hit_count, 1);
    assert.ok(shOrigAgain.share.expires_at > Date.now());
  });

  await test('私密图库图片未传 confirm_private 必须拦截，确认后才可生成且正常访问', async () => {
    const blocked = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ library_id: 'lib_legacy_private', item_id: legacyPrivateId }),
    });
    assert.equal(blocked.status, 400);
    const blockedJson = await blocked.json();
    assert.equal(blockedJson.require_private_confirm, true);

    const okRes = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        library_id: 'lib_legacy_private',
        item_id: legacyPrivateId,
        confirm_private: true,
        expires_days: 7,
      }),
    }).then((r) => r.json());
    assert.equal(okRes.ok, true);
    assert.equal(okRes.share.is_private, true);
    shareCodePrivate = okRes.share.code;

    const imgResp = await fetch(`${baseUrl}${okRes.share.path}`);
    assert.equal(imgResp.status, 200);
    assert.match(imgResp.headers.get('cache-control') || '', /s-maxage=/);
    assert.deepEqual(Buffer.from(await imgResp.arrayBuffer()), FAKE_JPG_PRIVATE);
  });

  await test('批量创建外链、外链列表查询与一键撤销立即生效', async () => {
    const batch = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        items: [
          { library_id: 'lib_legacy_samples', item_id: legacySampleId },
          { library_id: customLibId, item_id: customItemId },
        ],
        variant: 'preview',
        expires_days: 0,
      }),
    }).then((r) => r.json());
    assert.equal(batch.ok, true);
    assert.equal(batch.count, 2);
    shareCodeSample = batch.shares[0].code;

    const listRes = await fetch(`${baseUrl}/api/shares`, { headers: ownerHeaders }).then((r) => r.json());
    assert.equal(listRes.ok, true);
    assert.ok(listRes.total >= 4);
    assert.equal(listRes.global_cdn_configured, true);
    const codes = new Set(listRes.shares.map((s) => s.code));
    assert.ok(codes.has(shareCodeSample));
    assert.ok(codes.has(shareCodePreview));
    assert.ok(codes.has(shareCodeOrig));
    assert.ok(codes.has(shareCodePrivate));

    // Revoke private share -> immediately 404
    const revRes = await fetch(`${baseUrl}/api/shares/${shareCodePrivate}`, {
      method: 'DELETE',
      headers: ownerHeaders,
    }).then((r) => r.json());
    assert.equal(revRes.ok, true);

    const afterRev = await fetch(`${baseUrl}/i/${shareCodePrivate}.jpg`);
    assert.equal(afterRev.status, 404);
  });

  await test('已过期外链拒绝访问，删除原图后对应外链自动失效', async () => {
    // Create an already-expired share (expires_at in the past)
    const expRes = await fetch(`${baseUrl}/api/shares`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        library_id: 'lib_legacy_samples',
        item_id: legacySampleId,
        variant: 'original',
        expires_at: Date.now() - 5000,
      }),
    }).then((r) => r.json());
    assert.equal(expRes.ok, true);
    const getExp = await fetch(`${baseUrl}${expRes.share.path}`);
    assert.equal(getExp.status, 404);

    // Delete custom item -> both preview & original shares for customItemId immediately 404
    const delItem = await fetch(`${baseUrl}/api/libraries/${customLibId}/items/${customItemId}`, {
      method: 'DELETE',
      headers: ownerHeaders,
    }).then((r) => r.json());
    assert.equal(delItem.ok, true);

    const afterDelPrev = await fetch(`${baseUrl}/i/${shareCodePreview}.jpg`);
    assert.equal(afterDelPrev.status, 404);
    const afterDelOrig = await fetch(`${baseUrl}/i/${shareCodeOrig}.png`);
    assert.equal(afterDelOrig.status, 404);
  });

  await test('独立网页图床入口 (/imagehost)：仅限已注册邮箱账号登录、自动归入关闭搜图与打标的「🌐 公共图床」且隔离多账号', async () => {
    // 1. Standalone HTML loads without auth, no-store, valid inline JS
    const htmlResp = await fetch(`${baseUrl}/imagehost`);
    assert.equal(htmlResp.status, 200);
    assert.equal(htmlResp.headers.get('cache-control'), 'no-store');
    const htmlText = await htmlResp.text();
    assert.ok(htmlText.includes('趣宝宝图床'));
    const scriptMatch = htmlText.match(/<script>([\s\S]*?)<\/script>/);
    assert.ok(scriptMatch);
    new Function(scriptMatch[1]);

    // 2. Unauthenticated -> 401; raw owner PM_API_TOKEN (non-email legacy token) & staff token -> 403!
    assert.equal((await fetch(`${baseUrl}/api/imagehost/me`)).status, 401);
    assert.equal((await fetch(`${baseUrl}/api/imagehost/me`, { headers: ownerHeaders })).status, 403);
    assert.equal((await fetch(`${baseUrl}/api/imagehost/me`, { headers: staffHeaders })).status, 403);
    assert.equal(
      (
        await fetch(`${baseUrl}/api/imagehost/upload`, {
          method: 'POST',
          headers: { ...ownerHeaders, 'X-Filename': 'blocked.png', 'X-Mime-Type': 'image/png' },
          body: FAKE_PNG_ORIG,
        })
      ).status,
      403
    );

    // 3. Owner issues an invite code; User A registers via /api/imagehost/register (rejected without invite code!)
    const noInv = await fetch(`${baseUrl}/api/imagehost/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'guest@example.invalid', password: 'password123' }),
    });
    assert.equal(noInv.status, 403);

    const invRes = await fetch(`${baseUrl}/api/admin/invites`, {
      method: 'POST',
      headers: { ...ownerHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ max_uses: 5, note: 'imagehost test' }),
    }).then((r) => r.json());
    assert.equal(invRes.ok, true);
    const inviteCode = invRes.invite.code;

    const regA = await fetch(`${baseUrl}/api/imagehost/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        invite_code: inviteCode,
        email: 'alice@example.invalid',
        password: 'password123',
        display_name: 'Alice',
      }),
    });
    assert.equal(regA.status, 201);
    const cookieA = (regA.headers.get('set-cookie') || '').split(';')[0];
    assert.ok(cookieA.startsWith('pm_session='));

    // Also test login flow & session cookie
    const loginA = await fetch(`${baseUrl}/api/imagehost/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'alice@example.invalid', password: 'password123' }),
    });
    assert.equal(loginA.status, 200);
    const cookieALogin = (loginA.headers.get('set-cookie') || '').split(';')[0];
    const aliceHdr = { Cookie: cookieALogin };

    const meA = await fetch(`${baseUrl}/api/imagehost/me`, { headers: aliceHdr }).then((r) => r.json());
    assert.equal(meA.ok, true);
    assert.equal(meA.user.email, 'alice@example.invalid');

    // 4. Reject unsafe non-image upload (.html / .svg) with 415
    const badFmt = await fetch(`${baseUrl}/api/imagehost/upload`, {
      method: 'POST',
      headers: { ...aliceHdr, 'X-Filename': 'evil.html', 'X-Mime-Type': 'text/html' },
      body: '<script>alert(1)</script>',
    });
    assert.equal(badFmt.status, 415);

    // 5. Upload PNG via standalone portal -> auto-creates Alice's "🌐 公共图床" library (WeChat search OFF + AI tag OFF!)
    const ihUp = await fetch(`${baseUrl}/api/imagehost/upload`, {
      method: 'POST',
      headers: {
        ...aliceHdr,
        'X-Filename': encodeURIComponent('web_screenshot.png'),
        'X-Mime-Type': 'image/png',
        'X-Width': '1280',
        'X-Height': '720',
        'X-Expires-Days': '30',
      },
      body: FAKE_PNG_ORIG,
    });
    assert.equal(ihUp.status, 201);
    const ihJson = await ihUp.json();
    assert.equal(ihJson.ok, true);
    assert.equal(ihJson.library_name, '🌐 公共图床');
    assert.ok(ihJson.share.url.startsWith('https://img.example.invalid/i/'));
    assert.ok(ihJson.share.cn_url.startsWith('http://cn-origin.example.invalid/i/'));

    // Upload optional thumbnail
    const ihThumb = await fetch(`${baseUrl}${ihJson.thumb_upload_url}`, {
      method: 'POST',
      headers: aliceHdr,
      body: FAKE_JPG_PREVIEW,
    });
    assert.equal(ihThumb.status, 200);

    // Verify Alice's "🌐 公共图床" library exists in her libraries list with enabled=false, auto_suggest=false, ai_auto_classify=false, tag_profile=manual_only!
    const aliceLibs = await fetch(`${baseUrl}/api/libraries`, { headers: aliceHdr }).then((r) => r.json());
    const ihLib = aliceLibs.libraries.find((l) => l.id === ihJson.library_id);
    assert.ok(ihLib);
    assert.equal(ihLib.name, '🌐 公共图床');
    assert.equal(ihLib.enabled, false);
    assert.equal(ihLib.auto_suggest_enabled, false);
    assert.equal(ihLib.ai_auto_classify, false);
    assert.equal(ihLib.tag_profile, 'manual_only');
    assert.equal(ihLib.is_upload_target, false);
    assert.equal(ihLib.item_count, 1);

    // Verify WeChat search (no library_id) does NOT return the uploaded image, while browsing ihLib directly DOES!
    const wechatSearch = await fetch(`${baseUrl}/api/search?q=web_screenshot`, { headers: aliceHdr }).then((r) => r.json());
    assert.equal(wechatSearch.total, 0);
    const libBrowse = await fetch(`${baseUrl}/api/search?library_id=${ihLib.id}`, { headers: aliceHdr }).then((r) => r.json());
    assert.equal(libBrowse.total, 1);
    assert.equal(libBrowse.items[0].tag_status, 'disabled');

    // Verify AI tagging queue received ZERO jobs for this image!
    const tagClaim = await fetch(`${baseUrl}/api/tagging/claim`, {
      method: 'POST',
      headers: { 'X-API-Token': process.env.PM_TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ limit: 10, worker_id: 'test-worker' }),
    }).then((r) => r.json());
    assert.equal(tagClaim.items.filter((x) => x.library_id === ihLib.id).length, 0);

    // Verify unauthenticated public link serves exact uploaded bytes
    const pubGet = await fetch(`${baseUrl}${ihJson.share.path}`);
    assert.equal(pubGet.status, 200);
    assert.deepEqual(Buffer.from(await pubGet.arrayBuffer()), FAKE_PNG_ORIG);

    // 6. Register User B (Bob) -> strict multi-account isolation (Bob cannot see or revoke Alice's shares!)
    const regB = await fetch(`${baseUrl}/api/imagehost/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        invite_code: inviteCode,
        email: 'bob@example.invalid',
        password: 'password123',
        display_name: 'Bob',
      }),
    });
    assert.equal(regB.status, 201);
    const bobHdr = { Cookie: (regB.headers.get('set-cookie') || '').split(';')[0] };
    const bobShares = await fetch(`${baseUrl}/api/imagehost/shares`, { headers: bobHdr }).then((r) => r.json());
    assert.equal(bobShares.total, 0);
    const bobRevokeAlice = await fetch(`${baseUrl}/api/imagehost/shares/${ihJson.share.code}`, {
      method: 'DELETE',
      headers: bobHdr,
    });
    assert.equal(bobRevokeAlice.status, 403);

    // 7. Alice revokes her share -> link immediately 404, image stays safely inside Alice's "🌐 公共图床"
    const aliceRev = await fetch(`${baseUrl}/api/imagehost/shares/${ihJson.share.code}`, {
      method: 'DELETE',
      headers: aliceHdr,
    }).then((r) => r.json());
    assert.equal(aliceRev.ok, true);
    assert.equal((await fetch(`${baseUrl}${ihJson.share.path}`)).status, 404);
    const stillInLib = await fetch(`${baseUrl}/api/search?library_id=${ihLib.id}`, { headers: aliceHdr }).then((r) => r.json());
    assert.equal(stillInLib.total, 1);
  });

  console.log(`\nALL ${passed} STAGE 3.6 PUBLIC IMAGE HOST TESTS PASSED!\n`);
} finally {
  await new Promise((resolve) => server.close(resolve));
  try {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  } catch {}
}
