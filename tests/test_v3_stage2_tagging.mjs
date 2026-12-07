/**
 * V3 Stage 2 Regression Tests:
 * - Luxury Car Modification Lexicon & Fuzzy Search (15+ real high-frequency queries, conflict splits, filler stripping, soft fallback)
 * - T1: Per-library tag_profile ('car_mod'|'meme'|'universal'|'manual_only'), manual_only skips queue, claim returns tag_profile
 * - T2: Manual user_tags & blocked_tags (single + batch, custom + legacy), user_tags highest ranking, blocked_tags hard exclusion, AI re-tag preservation
 * - T5: Per-library auto_suggest_enabled (mode=sentence respects it; manual search unaffected)
 * - T6: Quick tags CRUD & automatic usage frequency bump + sorting
 */
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  buildItemSearchIndex,
  buildSuggestedQuery,
  parseQuery,
  scoreItemAgainstQuery,
  searchWithSoftFallback,
} from '../src/search/fuzzy_search.mjs';

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS [${passed}] ${name}`);
}

// ==================== Part A: Luxury Car Mod Lexicon & Fuzzy Search Unit Tests ====================

const mockCarItems = [
  { id: 'c_g_front', brand: '奔驰', model: 'G级', year: 'W465', kit: 'AMG套件', part_or_view: ['前杠'], summary_zh: '25款G63前包围实拍' },
  { id: 'c_benz_e', brand: '奔驰', model: 'E级', year: 'W214', kit: '原厂', part_or_view: ['中网'], summary_zh: '奔驰E300普通版直瀑中网' },
  { id: 'c_cullinan_msy', brand: '劳斯莱斯', model: '库里南', kit: 'Mansory', part_or_view: ['前杠', '碳纤维'], summary_zh: '库里南Mansory碳纤维前杠套件' },
  { id: 'c_cullinan_hood', brand: '劳斯莱斯', model: '库里南', kit: '原厂', part_or_view: ['引擎盖'], summary_zh: '库里南碳纤引擎盖' },
  { id: 'c_cullinan_rear', brand: '劳斯莱斯', model: '库里南', kit: '原厂', part_or_view: ['后杠'], summary_zh: '库里南后包围扩散器' },
  { id: 'c_bmw7_o2n', brand: '宝马', model: '7系', year: 'G70', kit: '老改新', part_or_view: ['前脸'], summary_zh: '宝马7系F02老改新G70前脸' },
  { id: 'c_caliper', brand: '保时捷', model: '911', kit: 'Brembo', part_or_view: ['刹车卡钳'], summary_zh: '保时捷911升级布雷博大六活塞刹车卡钳' },
  { id: 'c_wheel_only', brand: '保时捷', model: '911', kit: 'BBS', part_or_view: ['锻造轮毂'], summary_zh: '保时捷911改装BBS锻造轮毂' },
  { id: 'c_headlight', brand: '奔驰', model: 'S级', year: 'W223', kit: '', part_or_view: ['几何多光束大灯'], summary_zh: 'W223 S480升级几何多光束前大灯' },
  { id: 'c_taillight', brand: '奔驰', model: 'S级', year: 'W223', kit: '', part_or_view: ['贯穿尾灯'], summary_zh: 'W223 S580后尾灯总成' },
  { id: 'c_rr_sport', brand: '路虎', model: '揽胜运动版', year: 'L494', kit: 'Lumma', part_or_view: ['宽体轮眉'], summary_zh: '揽运L494改装虏曼宽体' },
  { id: 'c_sienna_lm', brand: '丰田', model: '赛那', kit: 'LM套件', part_or_view: ['中网', '前杠'], summary_zh: '丰田赛那升级雷尔法LM350前脸套件' },
  { id: 'c_corvette', brand: '雪佛兰', model: '克尔维特', year: 'ZR1', kit: '碳纤维', part_or_view: ['尾翼'], summary_zh: '克尔维特ZR1干碳大尾翼' },
  { id: 'c_patrol', brand: '日产', model: '途乐', year: 'Y62', kit: 'Nismo', part_or_view: ['前杠'], summary_zh: '日产途乐Y62包围升级' },
  { id: 'c_art_kit', brand: '奔驰', model: 'G级', kit: 'ART套件', part_or_view: ['机盖'], summary_zh: '大G改装ART碳纤维机盖' },
  { id: 'c_part_word', brand: '宝马', model: 'X5', kit: '原厂', part_or_view: ['侧裙'], summary_zh: 'BMW X5 genuine part side skirt' },
  { id: 'c_panamera', brand: '保时捷', model: '帕拉梅拉', year: '971', kit: 'GTS套件', part_or_view: ['后视镜'], summary_zh: '971帕美改装GTS牛角后视镜' },
  { id: 'c_huracan', brand: '兰博基尼', model: 'Huracan', kit: 'Novitec', part_or_view: ['天蝎排气'], summary_zh: '小牛Huracan升级Novitec与天蝎排气' },
].map((it) => ({ ...it, _idx: buildItemSearchIndex(it) }));

function strictIds(query) {
  const parsed = parseQuery(query);
  return mockCarItems
    .filter((it) => scoreItemAgainstQuery(it._idx, parsed) !== null)
    .map((it) => it.id);
}

await test('Lexicon 1: 口语虚词剥离 (大G前杠实拍 / 新款库里南改装案例 / 宝马7系老改新效果图)', async () => {
  const p1 = parseQuery('大G前杠实拍');
  assert.deepEqual(p1.residuals, []);
  assert.ok(strictIds('大G前杠实拍').includes('c_g_front'));

  const p2 = parseQuery('新款库里南改装案例');
  assert.deepEqual(p2.residuals, []);
  const ids2 = strictIds('新款库里南改装案例');
  assert.ok(ids2.includes('c_cullinan_msy') && ids2.includes('c_cullinan_hood'));

  const p3 = parseQuery('宝马7系老改新效果图');
  assert.deepEqual(p3.residuals, []);
  assert.deepEqual(strictIds('宝马7系老改新效果图'), ['c_bmw7_o2n']);
});

await test('Lexicon 2: AMG 与普通奔驰拆分，不乱撞普通奔驰', async () => {
  const amgIds = strictIds('AMG');
  assert.ok(amgIds.includes('c_g_front'));
  assert.ok(!amgIds.includes('c_benz_e'), 'AMG must not match plain Mercedes E-class');
  // Parent brand propagation: searching 奔驰 still matches all Mercedes models
  const benzIds = strictIds('奔驰');
  assert.ok(benzIds.includes('c_g_front') && benzIds.includes('c_benz_e') && benzIds.includes('c_headlight'));
});

await test('Lexicon 3: 卡钳与轮毂拆分，大灯与尾灯拆分，车灯广义命中', async () => {
  const calIds = strictIds('卡钳');
  assert.ok(calIds.includes('c_caliper'));
  assert.ok(!calIds.includes('c_wheel_only'), '卡钳 must not match pure wheel');

  const wheelIds = strictIds('轮毂');
  assert.ok(wheelIds.includes('c_wheel_only'));
  assert.ok(!wheelIds.includes('c_caliper'), '轮毂 must not match pure caliper');

  const headIds = strictIds('大灯');
  assert.ok(headIds.includes('c_headlight'));
  assert.ok(!headIds.includes('c_taillight'), '大灯 must not match taillight');

  const tailIds = strictIds('尾灯');
  assert.ok(tailIds.includes('c_taillight'));
  assert.ok(!tailIds.includes('c_headlight'), '尾灯 must not match headlight');

  const lightIds = strictIds('车灯');
  assert.ok(lightIds.includes('c_headlight') && lightIds.includes('c_taillight'), '车灯 should match both headlight and taillight');
});

await test('Lexicon 4: 揽运 / 塞纳改LM / 机盖命中引擎盖 / 迈莎锐&满索里 / 克尔维特ZR1 / 途乐 / ART短词边界 / 帕美 / 小牛', async () => {
  assert.deepEqual(strictIds('揽运'), ['c_rr_sport']);
  assert.ok(strictIds('路虎').includes('c_rr_sport'));
  assert.deepEqual(strictIds('塞纳改LM'), ['c_sienna_lm']);
  assert.ok(strictIds('库里南机盖').includes('c_cullinan_hood'));
  assert.deepEqual(strictIds('迈莎锐'), ['c_cullinan_msy']);
  assert.deepEqual(strictIds('满索里'), ['c_cullinan_msy']);
  assert.deepEqual(strictIds('克尔维特ZR1'), ['c_corvette']);
  assert.ok(strictIds('雪佛兰').includes('c_corvette'));
  assert.deepEqual(strictIds('途乐'), ['c_patrol']);
  assert.deepEqual(strictIds('ART'), ['c_art_kit']);
  assert.ok(!strictIds('ART').includes('c_part_word'), 'ART must not false-match English word part');
  assert.deepEqual(strictIds('帕美后视镜'), ['c_panamera']);
  assert.deepEqual(strictIds('小牛天蝎'), ['c_huracan']);
});

await test('Lexicon 5: 多词软召回兜底（全命中排前 + 品牌车型守卫 + 命中率>=0.5）', async () => {
  const { results } = searchWithSoftFallback(mockCarItems, '库里南 前杠 碳纤维', { minFullMatches: 5 });
  assert.ok(results.length >= 2, 'Should return full match + partial fallback');
  assert.equal(results[0].item.id, 'c_cullinan_msy');
  assert.equal(results[0].isFullMatch, true);
  // c_cullinan_hood matches cullinan + carbon (2/3 >= 0.5), should appear as partial match strictly after full match
  const hoodEntry = results.find((r) => r.item.id === 'c_cullinan_hood');
  assert.ok(hoodEntry, 'c_cullinan_hood should be supplemented via soft fallback');
  assert.equal(hoodEntry.isFullMatch, false);
  assert.ok(results[0].score > hoodEntry.score, 'Full match must rank strictly above partial match');
  // c_g_front (Mercedes G-class front bumper) does NOT match Cullinan/Rolls-Royce -> must be excluded by brand/model guard
  assert.ok(!results.some((r) => r.item.id === 'c_g_front'), 'Wrong brand must be excluded from soft fallback');
});

await test('Lexicon 6: 部位聚焦打分（奔驰大G前杠：纯前杠置顶，压制车顶箱/中网饰件/全套大包围）', async () => {
  const focusPool = [
    {
      id: 'noise_roof_newer',
      brand: '奔驰', model: 'G级', cap: '2026-12-01',
      part_or_view: ['车顶行李箱', '车顶平台', '前杠护杠', '涉水喉'],
      summary_zh: '黑色越野改装风格奔驰G级实拍，车顶装有平台及侧边帐，红圈标出车顶装备箱。',
    },
    {
      id: 'noise_grille_newer',
      brand: '奔驰', model: 'G级', cap: '2026-11-30',
      part_or_view: ['碳纤维中网', '前杠饰件', '网格框'],
      summary_zh: '黑色背景上平铺展示的奔驰G级碳纤维中网框架及配套格栅装饰盖板配件。',
    },
    {
      id: 'full_kit_newer',
      brand: '奔驰', model: 'G级', year: 'W465', cap: '2026-11-29',
      part_or_view: ['前杠', '后杠', '中网', '轮眉', '大包围套件'],
      summary_zh: '地板上整齐平铺的2025款奔驰G级W465升级巴博斯全套外观大包围零部件实拍。',
    },
    {
      id: 'sub_acc_grille',
      brand: '奔驰', model: 'G级', cap: '2026-11-28',
      part_or_view: ['前杠格栅', '下中网', '散热网'],
      summary_zh: '奔驰G63 AMG未装车黑色前杠蜂窝下格栅及两侧进气风口饰件。',
    },
    {
      id: 'pure_front_older',
      brand: '奔驰', model: 'G级', kit: 'AMG G63前杠', cap: '2024-06-11',
      part_or_view: ['前杠包围', '直瀑中网', '前脸'],
      summary_zh: '深蓝色奔驰G级改装AMG直瀑式中网及运动前保险杠的整车正面实拍图。',
    },
  ].map((it) => ({ ...it, _idx: buildItemSearchIndex(it) }));

  const { results } = searchWithSoftFallback(focusPool, '奔驰大G前杠');
  const order = results.map((r) => r.item.id);
  assert.equal(order[0], 'pure_front_older', `Focused front bumper must rank #1, got ${JSON.stringify(order)}`);
  assert.ok(order.indexOf('pure_front_older') < order.indexOf('full_kit_newer'), 'Dedicated front bumper must beat full body kit');
  assert.ok(order.indexOf('full_kit_newer') < order.indexOf('noise_roof_newer'), 'Full kit must beat unrelated roof rack');
  assert.ok(order.indexOf('sub_acc_grille') < order.indexOf('noise_grille_newer'), 'Front bumper grille must beat unrelated grille trim');
});

await test('Lexicon 7: 独立底盘号识别 + 斜杠双底盘组合 (w463/464, 464, w463a) + 金额防误触', async () => {
  const pSlash = parseQuery('w463/464');
  assert.equal(buildSuggestedQuery(pSlash), 'W463/W464');
  assert.deepEqual(pSlash.orGroups, [['chassis_w463', 'chassis_w464']]);

  const pCombo = parseQuery('奔驰大G w463/464 前杠');
  assert.equal(buildSuggestedQuery(pCombo), '奔驰G级 W463/W464 前杠');

  const pBare = parseQuery('464');
  assert.equal(buildSuggestedQuery(pBare), 'W464');

  const pPrice = parseQuery('今天一共464元');
  assert.equal(pPrice.concepts.length, 0, 'Price 464元 must not trigger W464 chassis concept');

  const chassisPool = [
    { id: 'only_w463', brand: '奔驰', model: 'G级', year: 'W463', cap: '2026-01-03', part_or_view: ['前杠'], summary_zh: 'W463老款大G前杠' },
    { id: 'only_w463a', brand: '奔驰', model: 'G级', year: 'W463A', cap: '2026-01-02', part_or_view: ['前杠'], summary_zh: 'W463A新款大G前杠' },
    { id: 'both_463_464', brand: '奔驰', model: 'G级', year: 'W463/W464', cap: '2025-01-01', part_or_view: ['前杠'], summary_zh: 'W463老改新升级W464大G前杠' },
    { id: 'only_w465', brand: '奔驰', model: 'G级', year: 'W465', cap: '2026-12-01', part_or_view: ['前杠'], summary_zh: '25款W465大G前杠' },
  ].map((it) => ({ ...it, _idx: buildItemSearchIndex(it) }));

  // Searching w463/464 ranks dual-match (W463/W464) #1, includes W463 & W463A(W464), excludes W465!
  const slashRes = searchWithSoftFallback(chassisPool, 'w463/464');
  assert.equal(slashRes.results[0].item.id, 'both_463_464');
  const slashIds = slashRes.results.map((r) => r.item.id);
  assert.ok(slashIds.includes('only_w463') && slashIds.includes('only_w463a'));
  assert.ok(!slashIds.includes('only_w465'), 'w463/464 must not match W465-only item');

  // Searching w463 strictly excludes W463A and W465
  const w463Ids = searchWithSoftFallback(chassisPool, 'w463').results.map((r) => r.item.id);
  assert.ok(w463Ids.includes('only_w463') && w463Ids.includes('both_463_464'));
  assert.ok(!w463Ids.includes('only_w463a') && !w463Ids.includes('only_w465'));

  // Searching w464 matches W463A and W463/W464
  const w464Ids = searchWithSoftFallback(chassisPool, 'w464').results.map((r) => r.item.id);
  assert.ok(w464Ids.includes('only_w463a') && w464Ids.includes('both_463_464'));
  assert.ok(!w464Ids.includes('only_w463') && !w464Ids.includes('only_w465'));
});

// ==================== Part B: Backend Integration Tests (T1 / T2 / T5 / T6) ====================

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v3-stage2-'));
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

const LEGACY_ID_1 = '1111222233334444';
const LEGACY_ID_2 = '5555666677778888';
fs.writeFileSync(path.join(samplesRoot, 'thumbs', `${LEGACY_ID_1}.jpg`), Buffer.from('LEG1'));
fs.writeFileSync(path.join(samplesRoot, 'thumbs', `${LEGACY_ID_2}.jpg`), Buffer.from('LEG2'));
fs.writeFileSync(
  path.join(catalogDir, 'search_catalog.json'),
  JSON.stringify({
    items: [
      {
        id: LEGACY_ID_1,
        scope: 'sample',
        pool: 'classified',
        folder: '奔驰大G',
        brand: '奔驰',
        model: 'G级',
        year: 'W463/W464',
        kit: '巴博斯',
        parts: ['前杠', '尾灯'],
        aliases: ['误标尾灯', '前包围'],
        summary: '历史样品库W463改W464大G前杠与误标尾灯',
        cap: '2026-01-10',
      },
      {
        id: LEGACY_ID_2,
        scope: 'sample',
        pool: 'classified',
        folder: '库里南',
        brand: '劳斯莱斯',
        model: '库里南',
        kit: 'Mansory',
        parts: ['机盖'],
        aliases: ['引擎盖'],
        summary: '历史样品库库里南碳纤机盖',
        cap: '2026-01-11',
      },
    ],
  })
);

const OWNER_TOKEN = 'owner_v3s2_token_12345678';
const STAFF_TOKEN = 'staff_v3s2_token_12345678';
const TAGGER_TOKEN = 'tagger_v3s2_token_12345678';

process.env.PORT = '0';
process.env.PM_API_TOKEN = OWNER_TOKEN;
process.env.PM_STAFF_TOKEN = STAFF_TOKEN;
process.env.PM_TAGGER_TOKEN = TAGGER_TOKEN;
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
  return { status: res.status, json, text };
}

function makeFakeJpg(seed) {
  return Buffer.concat([
    Buffer.from([0xff, 0xd8, 0xff, 0xe0]),
    Buffer.alloc(180, seed),
    Buffer.from([0xff, 0xd9]),
  ]);
}

async function uploadJpg(libId, filename, seed, folder = '测试') {
  const buf = makeFakeJpg(seed);
  const sha = crypto.createHash('sha256').update(buf).digest('hex');
  const r = await api('/api/sync/upload', {
    method: 'POST',
    headers: {
      'X-API-Token': OWNER_TOKEN,
      'X-Library-Ids': libId,
      'Content-Type': 'image/jpeg',
      'X-Mime-Type': 'image/jpeg',
      'X-File-Sha256': sha,
      'X-Folder': encodeURIComponent(folder),
      'X-Filename': encodeURIComponent(filename),
    },
    body: buf,
  });
  assert.equal(r.status, 201);
  return r.json;
}

try {
  // Enable legacy sample library for owner
  const enLeg = await api('/api/libraries/lib_legacy_samples', {
    method: 'PATCH',
    headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
    body: JSON.stringify({ enabled: true }),
  });
  assert.equal(enLeg.status, 200);
  assert.equal(enLeg.json.library.tag_profile, 'car_mod');
  assert.equal(enLeg.json.library.auto_suggest_enabled, true);

  // Verify legacy_private defaults
  const listLibs0 = await api('/api/libraries', { headers: { 'X-API-Token': OWNER_TOKEN } });
  const legPriv = listLibs0.json.libraries.find((l) => l.id === 'lib_legacy_private');
  assert.equal(legPriv.tag_profile, 'universal');
  assert.equal(legPriv.auto_suggest_enabled, false);

  let carLib;
  let memeLib;
  let manualLib;

  await test('T1: 分库 tag_profile 创建、切换同步 ai_auto_classify、manual_only 跳过打标队列、claim 返回 tag_profile', async () => {
    const rCar = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '豪车新库', tag_profile: 'car_mod', enabled: true }),
    });
    assert.equal(rCar.status, 201);
    carLib = rCar.json.library;
    assert.equal(carLib.tag_profile, 'car_mod');
    assert.equal(carLib.ai_auto_classify, true);
    assert.equal(carLib.auto_suggest_enabled, true);

    const rMeme = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '表情包库', tag_profile: 'meme', enabled: true }),
    });
    assert.equal(rMeme.status, 201);
    memeLib = rMeme.json.library;
    assert.equal(memeLib.tag_profile, 'meme');

    const rManual = await api('/api/libraries', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ name: '纯手动库', tag_profile: 'manual_only', enabled: true }),
    });
    assert.equal(rManual.status, 201);
    manualLib = rManual.json.library;
    assert.equal(manualLib.tag_profile, 'manual_only');
    assert.equal(manualLib.ai_auto_classify, false);

    // Upload 1 image to each library
    const uCar = await uploadJpg(carLib.id, 'g63.jpg', 0x11, '大G');
    const uMeme = await uploadJpg(memeLib.id, 'meme.jpg', 0x12, '斗图');
    const uManual = await uploadJpg(manualLib.id, 'manual.jpg', 0x13, '手工');

    assert.equal(uCar.item.tag_status, 'pending');
    assert.equal(uMeme.item.tag_status, 'pending');
    assert.equal(uManual.item.tag_status, 'disabled');

    // Claim should return car_mod and meme with tag_profile, and NEVER claim manual_only
    const claim = await api('/api/tagging/claim', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ limit: 10, worker_id: 'test-w' }),
    });
    assert.equal(claim.status, 200);
    assert.equal(claim.json.claimed, 2);
    const claimedCar = claim.json.items.find((x) => x.id === uCar.id);
    const claimedMeme = claim.json.items.find((x) => x.id === uMeme.id);
    assert.equal(claimedCar.tag_profile, 'car_mod');
    assert.equal(claimedMeme.tag_profile, 'meme');
    assert.ok(!claim.json.items.some((x) => x.id === uManual.id));

    // Toggle manualLib back to universal -> ai_auto_classify becomes true
    const patchBack = await api(`/api/libraries/${manualLib.id}`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ tag_profile: 'universal' }),
    });
    assert.equal(patchBack.status, 200);
    assert.equal(patchBack.json.library.ai_auto_classify, true);
    assert.equal(patchBack.json.library.tag_profile, 'universal');
  });

  await test('T2: 自建库与历史库人工改标签、批量打标、user_tags 权重最高、blocked_tags 彻底屏蔽、AI重跑不覆盖', async () => {
    const upA = await uploadJpg(carLib.id, 'car_ai_only.jpg', 0x21, '样品');
    const upB = await uploadJpg(carLib.id, 'car_user_tag.jpg', 0x22, '样品');

    // Apply AI tags to both upA and upB
    const apply1 = await api('/api/tagging/apply', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'test-v3',
        results: [
          {
            library_id: carLib.id,
            id: upA.id,
            category: 'car_mod_sample',
            brand: '保时捷',
            model: '卡宴',
            parts: ['前杠', '错标尾翼'],
            aliases: ['暴走神器', '错标尾翼'],
            summary: '保时捷卡宴前杠与错标尾翼',
          },
          {
            library_id: carLib.id,
            id: upB.id,
            category: 'car_mod_sample',
            brand: '保时捷',
            model: '卡宴',
            parts: ['后杠'],
            aliases: ['暴走神器'],
            summary: '保时捷卡宴后杠',
          },
        ],
      }),
    });
    assert.equal(apply1.status, 200);
    assert.equal(apply1.json.applied, 2);

    // Staff cannot edit tags (403)
    const staffEdit = await api(`/api/libraries/${carLib.id}/items/${upB.id}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': STAFF_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_user_tags: ['非法'] }),
    });
    assert.equal(staffEdit.status, 403);

    // Owner adds user_tag '暴走神器' to upB and blocks '错标尾翼' on upA
    const editB = await api(`/api/libraries/${carLib.id}/items/${upB.id}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_user_tags: ['暴走神器', 'VIP主推'] }),
    });
    assert.equal(editB.status, 200);
    assert.deepEqual(editB.json.item.user_tags, ['暴走神器', 'VIP主推']);

    const editA = await api(`/api/libraries/${carLib.id}/items/${upA.id}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_blocked_tags: ['错标尾翼'] }),
    });
    assert.equal(editA.status, 200);
    assert.ok(!editA.json.item.parts.includes('错标尾翼'), 'blocked tag must be filtered from parts');
    assert.ok(!editA.json.item.aliases.includes('错标尾翼'), 'blocked tag must be filtered from aliases');
    assert.deepEqual(editA.json.item.blocked_tags, ['错标尾翼']);

    // Search '暴走神器': upB (has user_tag) MUST rank strictly above upA (AI alias only)
    const sRank = await api(`/api/search?q=${encodeURIComponent('暴走神器')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sRank.status, 200);
    assert.ok(sRank.json.items.length >= 2);
    assert.equal(sRank.json.items[0].id, upB.id, 'user_tags match must rank strictly #1');
    assert.ok(sRank.json.items[0].score > sRank.json.items[1].score);

    // Search '错标尾翼': upA must NOT appear!
    const sBlocked = await api(`/api/search?q=${encodeURIComponent('错标尾翼')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sBlocked.status, 200);
    assert.ok(!sBlocked.json.items.some((x) => x.id === upA.id), 'blocked_tags must completely exclude item from search');

    // Re-running AI tagging on upB & upA MUST preserve user_tags and blocked_tags
    const reapply = await api('/api/tagging/apply', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'test-v3-rerun',
        results: [
          {
            library_id: carLib.id,
            id: upB.id,
            category: 'car_mod_sample',
            brand: '保时捷',
            model: '卡宴',
            parts: ['后杠', '排气'],
            aliases: ['重跑词'],
            summary: '重跑后的摘要',
          },
          {
            library_id: carLib.id,
            id: upA.id,
            category: 'car_mod_sample',
            brand: '保时捷',
            model: '卡宴',
            parts: ['前杠', '错标尾翼'],
            aliases: ['错标尾翼'],
            summary: '重跑仍含错标尾翼',
          },
        ],
      }),
    });
    assert.equal(reapply.status, 200);
    const sCheckPreserved = await api(`/api/search?q=${encodeURIComponent('VIP主推')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sCheckPreserved.json.total, 1);
    assert.equal(sCheckPreserved.json.items[0].id, upB.id);
    assert.deepEqual(sCheckPreserved.json.items[0].user_tags, ['暴走神器', 'VIP主推']);

    const sStillBlocked = await api(`/api/search?q=${encodeURIComponent('错标尾翼')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.ok(!sStillBlocked.json.items.some((x) => x.id === upA.id), 'blocked_tags must survive AI re-tagging');

    // Legacy library single edit + batch edit across custom + legacy
    const editLeg = await api(`/api/libraries/lib_legacy_samples/items/${LEGACY_ID_1}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_user_tags: ['历史爆款'], add_blocked_tags: ['误标尾灯', '尾灯'] }),
    });
    assert.equal(editLeg.status, 200);
    assert.deepEqual(editLeg.json.item.user_tags, ['历史爆款']);
    assert.ok(!editLeg.json.item.parts.includes('尾灯'));

    const sLegBlocked = await api(`/api/search?q=${encodeURIComponent('误标尾灯')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.ok(!sLegBlocked.json.items.some((x) => x.id === LEGACY_ID_1));

    const batchRes = await api('/api/items/batch-tags', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        items: [
          { library_id: carLib.id, id: upA.id },
          { library_id: 'lib_legacy_samples', id: LEGACY_ID_2 },
        ],
        add_user_tags: ['批量现货'],
      }),
    });
    assert.equal(batchRes.status, 200);
    assert.equal(batchRes.json.updated, 2);

    const sBatch = await api(`/api/search?q=${encodeURIComponent('批量现货')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sBatch.json.total, 2);
  });

  await test('T5: 关闭 auto_suggest_enabled 后 mode=sentence 不触发，但手动搜索照常命中', async () => {
    const upMeme2 = await uploadJpg(memeLib.id, 'duck.jpg', 0x31, '斗图');
    await api('/api/tagging/apply', {
      method: 'POST',
      headers: { 'X-API-Token': TAGGER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        results: [
          {
            library_id: memeLib.id,
            id: upMeme2.id,
            category: 'meme_or_sticker',
            parts: ['可达鸭'],
            aliases: ['可达鸭表情'],
            ocr_text: '打工好累',
            summary: '可达鸭打工好累表情包',
          },
        ],
      }),
    });

    // When auto_suggest_enabled = true, mode=sentence triggers!
    const sentOn = await api(`/api/search?mode=sentence&q=${encodeURIComponent('今天打工好累啊')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sentOn.status, 200);
    assert.equal(sentOn.json.triggered, true);
    assert.ok(sentOn.json.items.some((x) => x.id === upMeme2.id));

    // Turn OFF auto_suggest_enabled on memeLib
    const toggleOff = await api(`/api/libraries/${memeLib.id}`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ auto_suggest_enabled: false }),
    });
    assert.equal(toggleOff.status, 200);
    assert.equal(toggleOff.json.library.auto_suggest_enabled, false);

    // mode=sentence must NOT trigger from memeLib now
    const sentOff = await api(`/api/search?mode=sentence&q=${encodeURIComponent('今天打工好累啊')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(sentOff.status, 200);
    assert.ok(!sentOff.json.items.some((x) => x.id === upMeme2.id), 'sentence mode must skip auto_suggest_enabled=false library');

    // Manual search (mode=query) STILL finds it!
    const manualSearch = await api(`/api/search?q=${encodeURIComponent('打工好累')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(manualSearch.status, 200);
    assert.ok(manualSearch.json.items.some((x) => x.id === upMeme2.id), 'manual search must not be restricted by auto_suggest_enabled');
  });

  await test('T6: quick_tags 增删查与打标自动递增频次置前', async () => {
    const q1 = await api('/api/quick-tags', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ tag: '热销现车', group_name: '运营' }),
    });
    assert.equal(q1.status, 201);
    const q2 = await api('/api/quick-tags', {
      method: 'POST',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ tag: '精品案例', group_name: '运营' }),
    });
    assert.equal(q2.status, 201);

    // Apply '热销现车' twice via item tag edit -> use_count becomes 3, rises strictly to #1
    await api(`/api/libraries/lib_legacy_samples/items/${LEGACY_ID_1}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_user_tags: ['热销现车'] }),
    });
    await api(`/api/libraries/lib_legacy_samples/items/${LEGACY_ID_2}/tags`, {
      method: 'PATCH',
      headers: { 'X-API-Token': OWNER_TOKEN, 'Content-Type': 'application/json' },
      body: JSON.stringify({ add_user_tags: ['热销现车'] }),
    });

    const listRes = await api('/api/quick-tags', { headers: { 'X-API-Token': OWNER_TOKEN } });
    assert.equal(listRes.status, 200);
    assert.equal(listRes.json.tags[0].tag, '热销现车');
    assert.equal(listRes.json.tags[0].use_count, 3);
    assert.equal(listRes.json.tags[0].group_name, '运营');

    // Delete '精品案例'
    const delRes = await api(`/api/quick-tags/${encodeURIComponent('精品案例')}`, {
      method: 'DELETE',
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(delRes.status, 200);
    assert.ok(!delRes.json.tags.some((t) => t.tag === '精品案例'));
  });

  await test('T7: 微信句式模式识别 w463/464 与 464 保留底盘号入框，同时拦截长句金额误触', async () => {
    const r1 = await api(`/api/search?mode=sentence&q=${encodeURIComponent('w463/464')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(r1.status, 200);
    assert.equal(r1.json.triggered, true);
    assert.equal(r1.json.suggested_query, 'W463/W464');
    assert.ok(r1.json.items.some((x) => x.id === LEGACY_ID_1));

    const r2 = await api(`/api/search?mode=sentence&q=${encodeURIComponent('464')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(r2.status, 200);
    assert.equal(r2.json.triggered, true);
    assert.equal(r2.json.suggested_query, 'W464');

    const rNoise = await api(`/api/search?mode=sentence&q=${encodeURIComponent('今天一共464元等会儿转你')}`, {
      headers: { 'X-API-Token': OWNER_TOKEN },
    });
    assert.equal(rNoise.status, 200);
    assert.equal(rNoise.json.triggered, false);
    assert.equal(rNoise.json.suggested_query, '');
  });

  console.log(`\nALL ${passed} V3 STAGE 2 TESTS PASSED!`);
} finally {
  server.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
