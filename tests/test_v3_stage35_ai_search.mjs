/**
 * V3 Stage 3.5 Regression Tests: Dual-Channel AI Deep Search (Scheme 1: OpenAI API + Scheme 2: Free Singapore Gemini Web Bridge).
 * Tests URL normalization, SSRF guards, connection testing, two-stage expansion + rerank,
 * strict private isolation, graceful Stage-2 fallback, and never leaking API keys in errors.
 */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import {
  extractFirstJsonObject,
  inferDefaultModel,
  normalizeOpenAiEndpoint,
} from '../services/picture-api/ai_search.mjs';

let passed = 0;
async function test(name, fn) {
  await fn();
  passed++;
  console.log(`  PASS [${passed}] ${name}`);
}

// 1. Unit tests for URL normalization, SSRF block, model inference, and JSON extraction
await test('URL 规范化 + 模型自动推断 + SSRF 内网/元数据地址拦截 + JSON 提取', async () => {
  delete process.env.PM_ALLOW_LOCAL_AI_TEST;
  assert.equal(normalizeOpenAiEndpoint('https://api.deepseek.com'), 'https://api.deepseek.com/v1/chat/completions');
  assert.equal(normalizeOpenAiEndpoint('https://api.deepseek.com/v1/'), 'https://api.deepseek.com/v1/chat/completions');
  assert.equal(
    normalizeOpenAiEndpoint('https://dashscope.aliyuncs.com/compatible-mode/v1'),
    'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions'
  );
  assert.equal(
    normalizeOpenAiEndpoint('https://api.example.com/v1/chat/completions'),
    'https://api.example.com/v1/chat/completions'
  );
  assert.throws(() => normalizeOpenAiEndpoint('http://127.0.0.1:18099/v1'), /安全限制/);
  assert.throws(() => normalizeOpenAiEndpoint('http://169.254.169.254/latest/meta-data'), /安全限制/);
  assert.throws(() => normalizeOpenAiEndpoint('http://172.17.0.1:18099'), /安全限制/);
  assert.equal(inferDefaultModel('https://api.deepseek.com/v1', ''), 'deepseek-chat');
  assert.equal(inferDefaultModel('https://dashscope.aliyuncs.com/compatible-mode/v1', ''), 'qwen-plus');
  assert.equal(inferDefaultModel('https://api.deepseek.com/v1', 'deepseek-reasoner'), 'deepseek-reasoner');

  const extracted = extractFirstJsonObject('<think>分析中...</think>\n```json\n{"explanation":"ok","picks":[{"idx":1,"reason":"符合"}]}\n```');
  assert.equal(extracted.explanation, 'ok');
  assert.equal(extracted.picks[0].idx, 1);
});

// 2. Start mock OpenAI-compatible API server + mock Singapore Gemini Web bridge server
let openAiCalls = [];
let openAiMode = 'normal';
const mockOpenAiServer = http.createServer((req, res) => {
  let body = '';
  req.on('data', (c) => (body += c));
  req.on('end', () => {
    const auth = req.headers.authorization || '';
    if (auth !== 'Bearer sk-test-valid-secret-key') {
      res.writeHead(401, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: { message: 'Invalid API key' } }));
      return;
    }
    const parsed = JSON.parse(body || '{}');
    const userMsg = parsed.messages?.[parsed.messages.length - 1]?.content || '';
    openAiCalls.push({ model: parsed.model, userMsg });

    if (userMsg.includes('连通测试')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ model: parsed.model, choices: [{ message: { content: 'OK' } }] }));
      return;
    }
    if (userMsg.includes('请拆解用户真实意图')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(
        JSON.stringify({
          model: parsed.model,
          choices: [
            {
              message: {
                content: JSON.stringify({
                  intent_summary: '未装车黑色大G前防撞护杠',
                  positive_queries: ['奔驰G级 前护杠', '大G 牛栏杠 散件'],
                  scene_keywords: ['防撞', '牛栏杠', '未装车', '黑色', '支架'],
                  exclude_keywords: ['车顶行李箱'],
                  standalone: true,
                }),
              },
            },
          ],
        })
      );
      return;
    }
    if (openAiMode === 'stage2_fail') {
      res.writeHead(500, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: { message: 'upstream busy' } }));
      return;
    }
    // Stage 2 rerank: pick the bullbar item (find line containing 牛栏杠)
    const lines = userMsg.split('\n');
    let bullbarIdx = 0;
    for (const ln of lines) {
      const m = ln.match(/^\[(\d+)\].*牛栏杠/);
      if (m) {
        bullbarIdx = Number(m[1]);
        break;
      }
    }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(
      JSON.stringify({
        model: parsed.model,
        choices: [
          {
            message: {
              content: JSON.stringify({
                explanation: '已按你的描述筛出 1 张未装车黑色大G前防撞牛栏杠实拍，排除了车顶装备图。',
                picks: [{ idx: bullbarIdx, reason: '未装车黑色W463前防撞牛栏杠及支架' }],
              }),
            },
          },
        ],
      })
    );
  });
});

let bridgeCalls = [];
const BRIDGE_TOKEN = 'test-bridge-secret-35';
const mockBridgeServer = http.createServer((req, res) => {
  if (req.headers['x-api-token'] !== BRIDGE_TOKEN) {
    res.writeHead(403, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: false, error: 'forbidden' }));
    return;
  }
  let body = '';
  req.on('data', (c) => (body += c));
  req.on('end', () => {
    const parsed = JSON.parse(body || '{}');
    bridgeCalls.push(parsed);
    if (parsed.probe_only) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, logged_in: true, model: 'Gemini 2.5 Flash (Web)', latency_ms: 120 }));
      return;
    }
    const prompt = String(parsed.prompt || '');
    if (prompt.includes('请拆解用户真实意图')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(
        JSON.stringify({
          ok: true,
          model: 'Gemini 2.5 Flash (Web)',
          latency_ms: 420,
          text: '```json\n{"intent_summary":"车顶越野装备箱","positive_queries":["大G 车顶行李箱","车顶平台"],"scene_keywords":["车顶","行李箱","侧边帐","红圈"],"exclude_keywords":[],"standalone":false}\n```',
        })
      );
      return;
    }
    let roofIdx = 0;
    for (const ln of prompt.split('\n')) {
      const m = ln.match(/^\[(\d+)\].*车顶行李箱/);
      if (m) {
        roofIdx = Number(m[1]);
        break;
      }
    }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(
      JSON.stringify({
        ok: true,
        model: 'Gemini 2.5 Flash (Web)',
        latency_ms: 510,
        text: JSON.stringify({
          explanation: '已通过新加坡免费 Gemini Web 精准筛出车顶带方盒子装备箱的大G整车实拍。',
          picks: [{ idx: roofIdx, reason: '车顶平台+装备箱整车实拍' }],
        }),
      })
    );
  });
});

await new Promise((r) => mockOpenAiServer.listen(0, '127.0.0.1', r));
await new Promise((r) => mockBridgeServer.listen(0, '127.0.0.1', r));
const openAiPort = mockOpenAiServer.address().port;
const bridgePort = mockBridgeServer.address().port;

// 3. Spin up real picture-api server with test catalog (2 sample items + 1 private item)
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pm-v3-aisearch-'));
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

const ID_BULLBAR = 'aaaabbbb11112222';
const ID_ROOFBOX = 'ccccdddd33334444';
const ID_PRIVATE = 'eeeeffff55556666';
fs.writeFileSync(
  path.join(catalogDir, 'search_catalog.json'),
  JSON.stringify({
    items: [
      {
        id: ID_BULLBAR,
        scope: 'sample',
        pool: 'classified',
        folder: '奔驰大G',
        brand: '奔驰',
        model: 'G级',
        year: 'W463/W464',
        color: '黑色',
        standalone: true,
        parts: ['前防撞牛栏杠', '安装支架', '螺丝配件'],
        summary: '未装车的奔驰G级老款W463改新款W464黑色前防撞牛栏杠及全套安装支架配件。',
        cap: '2026-01-01',
      },
      {
        id: ID_ROOFBOX,
        scope: 'sample',
        pool: 'classified',
        folder: '奔驰大G',
        brand: '奔驰',
        model: 'G级',
        color: '黑色',
        standalone: false,
        parts: ['车顶行李箱', '车顶平台', '侧边帐'],
        summary: '黑色越野改装风格奔驰G级实拍，车顶装有平台及侧边帐，红圈标出车顶装备箱。',
        cap: '2026-01-02',
      },
      {
        id: ID_PRIVATE,
        scope: 'private_family',
        pool: 'private',
        folder: '家人',
        brand: '',
        model: '',
        parts: ['生活照'],
        summary: '私密家庭照片：家里客厅黑色的铁架子牛栏杠收纳箱。',
        cap: '2026-01-03',
      },
    ],
  })
);

const OWNER_TOKEN = 'owner-ai-search-test-token';
process.env.PORT = '0';
process.env.PM_API_TOKEN = OWNER_TOKEN;
process.env.USERS_ROOT = usersRoot;
process.env.SAMPLES_ROOT = samplesRoot;
process.env.PRIVATE_ROOT = privateRoot;
process.env.CATALOG_PATH = path.join(catalogDir, 'search_catalog.json');
process.env.PM_COLD_BRIDGE_URL = `http://127.0.0.1:${bridgePort}`;
process.env.PM_COLD_BRIDGE_TOKEN = BRIDGE_TOKEN;
process.env.PM_ALLOW_LOCAL_AI_TEST = '1';

const { createAppServer } = await import('../services/picture-api/server.mjs');
const server = createAppServer();
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const baseUrl = `http://127.0.0.1:${server.address().port}`;

async function api(pathname, bodyObj, method = 'POST') {
  const r = await fetch(`${baseUrl}${pathname}`, {
    method,
    headers: { 'Content-Type': 'application/json', 'X-API-Token': OWNER_TOKEN },
    body: JSON.stringify(bodyObj),
  });
  return { status: r.status, json: await r.json() };
}

// Enable both legacy libraries (so scope=sample isolation of private items is genuinely exercised!)
await api('/api/libraries/lib_legacy_samples', { enabled: true }, 'PATCH');
await api('/api/libraries/lib_legacy_private', { enabled: true }, 'PATCH');

try {
  await test('方案一（自定义 API）：连通测试成功 + 密钥错误不回显原文', async () => {
    const ok = await api('/api/search/ai/test', {
      provider: 'openai_api',
      api_url: `http://127.0.0.1:${openAiPort}/v1`,
      api_key: 'sk-test-valid-secret-key',
      model: 'deepseek-chat',
    });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.ok, true);
    assert.equal(ok.json.model, 'deepseek-chat');

    const badKey = 'sk-wrong-secret-do-not-echo';
    const fail = await api('/api/search/ai/test', {
      provider: 'openai_api',
      api_url: `http://127.0.0.1:${openAiPort}/v1`,
      api_key: badKey,
    });
    assert.equal(fail.status, 400);
    assert.equal(fail.json.ok, false);
    assert.ok(!JSON.stringify(fail.json).includes(badKey), 'API key must NEVER be echoed in error output!');
  });

  await test('方案一（自定义 API）：抽象描述两阶段扩词+精排精准命中且隔离私密照', async () => {
    openAiCalls = [];
    const res = await api('/api/search/ai', {
      query: '大G车头下面那种黑乎乎防撞的铁架子，要放地上的不要车顶箱',
      provider: 'openai_api',
      profile_name: 'DeepSeek-V3',
      api_url: `http://127.0.0.1:${openAiPort}/v1`,
      api_key: 'sk-test-valid-secret-key',
      model: 'deepseek-chat',
      scope: 'sample',
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.ok, true);
    assert.equal(res.json.profile_name, 'DeepSeek-V3');
    assert.equal(res.json.items.length, 1);
    assert.equal(res.json.items[0].id, ID_BULLBAR);
    assert.ok(!res.json.items.some((x) => x.id === ID_PRIVATE), 'Private photo must stay strictly isolated under scope=sample');
    assert.ok(res.json.explanation.includes('牛栏杠'));
    assert.equal(openAiCalls.length, 2, 'Should run Stage 1 expansion + Stage 2 rerank');
  });

  await test('方案一：Stage-2 精排故障时优雅回退 Stage-1 扩词结果不报错', async () => {
    openAiMode = 'stage2_fail';
    const res = await api('/api/search/ai', {
      query: '黑色大G前防撞铁架子',
      provider: 'openai_api',
      api_url: `http://127.0.0.1:${openAiPort}/v1`,
      api_key: 'sk-test-valid-secret-key',
      scope: 'sample',
    });
    openAiMode = 'normal';
    assert.equal(res.status, 200);
    assert.equal(res.json.ok, true);
    assert.equal(res.json.fallback_used, true);
    assert.ok(res.json.items.some((x) => x.id === ID_BULLBAR));
  });

  await test('方案二（新加坡免费 Gemini Web）：连通测试 + 抽象描述深度搜图命中车顶方盒子', async () => {
    bridgeCalls = [];
    const tRes = await api('/api/search/ai/test', { provider: 'gemini_web' });
    assert.equal(tRes.status, 200);
    assert.equal(tRes.json.ok, true);
    assert.equal(bridgeCalls[0].probe_only, true);

    const sRes = await api('/api/search/ai', {
      query: '那种装在大G车顶上像方盒子一样的黑色越野装备',
      provider: 'gemini_web',
      profile_name: '新加坡免费 Gemini Web',
      scope: 'sample',
    });
    assert.equal(sRes.status, 200);
    assert.equal(sRes.json.ok, true);
    assert.equal(sRes.json.provider, 'gemini_web');
    assert.equal(sRes.json.items.length, 1);
    assert.equal(sRes.json.items[0].id, ID_ROOFBOX);
    assert.ok(sRes.json.explanation.includes('车顶'));
  });

  console.log(`\nALL ${passed}/${passed} AI DEEP SEARCH TESTS PASSED!`);
} finally {
  server.close();
  mockOpenAiServer.close();
  mockBridgeServer.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
