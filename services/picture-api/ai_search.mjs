/**
 * Dual-Channel AI Deep Search Engine (Scheme 1: OpenAI-compatible API + Scheme 2: Free Singapore Gemini Web Bridge).
 * Zero external npm dependencies (uses Node 22 native fetch).
 *
 * Two-stage architecture:
 *   Stage 1 (AI Intent Expansion): translates abstract Chinese description into positive queries,
 *            scene/material/color keywords, negative exclusions, and standalone preference.
 *   Local Wide Recall (~15ms): combines multi-branch fuzzy_search + summary/parts/OCR/tag overlap
 *            over strictly ACL-scoped items -> Top 60~72 diverse candidates.
 *   Stage 2 (AI Deep Semantic Rerank): model reads compact candidate summaries and returns the
 *            most accurate matches ordered best-first with concise Chinese reasons.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const fuzzyMod = await import(
  fs.existsSync(path.join(__dirname, 'fuzzy_search.mjs'))
    ? './fuzzy_search.mjs'
    : '../../src/search/fuzzy_search.mjs'
);
const { normalizeText, parseQuery, searchWithSoftFallback } = fuzzyMod;

const BLOCKED_HOST_PATTERNS = [
  /^localhost$/i,
  /^127\./,
  /^0\.0\.0\.0$/,
  /^::1$/,
  /^\[::1\]$/,
  /^169\.254\./,
  /^172\.17\./,
  /^metadata\.google\.internal$/i,
];

export function normalizeOpenAiEndpoint(rawUrl) {
  const s = String(rawUrl || '').trim();
  if (!s) throw new Error('请填写 API 地址');
  let u;
  try {
    u = new URL(s);
  } catch {
    throw new Error('API 地址格式不正确，请以 https:// 或 http:// 开头');
  }
  if (u.protocol !== 'https:' && u.protocol !== 'http:') {
    throw new Error('API 地址只支持 https:// 或 http://');
  }
  const allowLocal = process.env.PM_ALLOW_LOCAL_AI_TEST === '1';
  if (!allowLocal && BLOCKED_HOST_PATTERNS.some((re) => re.test(u.hostname))) {
    throw new Error('出于安全限制，不允许指向本机回环或内网元数据地址');
  }
  let cleanPath = u.pathname.replace(/\/+$/, '');
  if (!cleanPath || cleanPath === '') {
    cleanPath = '/v1/chat/completions';
  } else if (/\/chat\/completions$/i.test(cleanPath)) {
    // already complete
  } else if (/\/(v\d+(?:beta\d*)?|openai|compatible-mode\/v\d+)$/i.test(cleanPath)) {
    cleanPath = `${cleanPath}/chat/completions`;
  } else if (!cleanPath.includes('completions')) {
    cleanPath = `${cleanPath}/chat/completions`;
  }
  u.pathname = cleanPath;
  return u.toString();
}

export function inferDefaultModel(apiUrl, explicitModel) {
  const m = String(explicitModel || '').trim();
  if (m) return m;
  const lower = String(apiUrl || '').toLowerCase();
  if (lower.includes('deepseek')) return 'deepseek-chat';
  if (lower.includes('dashscope') || lower.includes('aliyun')) return 'qwen-plus';
  if (lower.includes('volces') || lower.includes('ark.')) return 'doubao-1-5-pro-32k';
  if (lower.includes('generativelanguage') || lower.includes('gemini')) return 'gemini-2.5-flash';
  if (lower.includes('moonshot')) return 'moonshot-v1-8k';
  if (lower.includes('bigmodel') || lower.includes('zhipu')) return 'glm-4-flash';
  if (lower.includes('siliconflow')) return 'Qwen/Qwen2.5-7B-Instruct';
  return 'gpt-4o-mini';
}

export function stripThinkingBlocks(text) {
  return String(text || '')
    .replace(/<think>[\s\S]*?<\/think>/gi, '')
    .trim();
}

export function extractFirstJsonObject(rawText) {
  const cleaned = stripThinkingBlocks(rawText);
  if (!cleaned) return null;

  const fenced = cleaned.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fenced) {
    try {
      const parsed = JSON.parse(fenced[1].trim());
      if (parsed && typeof parsed === 'object') return parsed;
    } catch {}
  }

  try {
    const direct = JSON.parse(cleaned);
    if (direct && typeof direct === 'object') return direct;
  } catch {}

  const start = cleaned.indexOf('{');
  if (start < 0) return null;
  let depth = 0;
  let inStr = false;
  let escaped = false;
  for (let i = start; i < cleaned.length; i++) {
    const ch = cleaned[i];
    if (inStr) {
      if (escaped) escaped = false;
      else if (ch === '\\') escaped = true;
      else if (ch === '"') inStr = false;
      continue;
    }
    if (ch === '"') inStr = true;
    else if (ch === '{') depth++;
    else if (ch === '}') {
      depth--;
      if (depth === 0) {
        try {
          const obj = JSON.parse(cleaned.slice(start, i + 1));
          if (obj && typeof obj === 'object') return obj;
        } catch {}
        break;
      }
    }
  }
  return null;
}

async function callOpenAiChat({ apiUrl, apiKey, model, systemPrompt, userPrompt, timeoutMs = 25000, maxTokens = 900 }) {
  const endpoint = normalizeOpenAiEndpoint(apiUrl);
  const key = String(apiKey || '').trim();
  if (!key) throw new Error('请填写 API 密钥');
  const resolvedModel = inferDefaultModel(endpoint, model);

  const t0 = Date.now();
  const body = {
    model: resolvedModel,
    temperature: 0.15,
    max_tokens: maxTokens,
    messages: [
      ...(systemPrompt ? [{ role: 'system', content: systemPrompt }] : []),
      { role: 'user', content: userPrompt },
    ],
  };

  let resp;
  try {
    resp = await fetch(endpoint, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${key}`,
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (err) {
    const msg = err?.name === 'TimeoutError' ? `请求超时（>${Math.round(timeoutMs / 1000)}秒）` : (err?.message || '网络连接失败');
    throw new Error(`API 连接失败：${msg}`);
  }

  const rawText = await resp.text().catch(() => '');
  if (!resp.ok) {
    let errDetail = rawText.slice(0, 180);
    try {
      const j = JSON.parse(rawText);
      errDetail = j?.error?.message || j?.message || errDetail;
    } catch {}
    if (resp.status === 401 || resp.status === 403) {
      throw new Error(`API 鉴权失败（HTTP ${resp.status}），请检查 API 密钥或模型权限`);
    }
    throw new Error(`API 返回错误（HTTP ${resp.status}）：${String(errDetail || '').slice(0, 140)}`);
  }

  let json;
  try {
    json = JSON.parse(rawText);
  } catch {
    throw new Error('API 返回内容不是合法 JSON，请确认 API 地址兼容 OpenAI Chat Completions 格式');
  }
  const content = json?.choices?.[0]?.message?.content;
  if (typeof content !== 'string' || !content.trim()) {
    throw new Error('API 未返回有效文本内容');
  }
  return {
    text: stripThinkingBlocks(content),
    model: String(json?.model || resolvedModel),
    endpoint,
    latencyMs: Date.now() - t0,
  };
}

async function callGeminiWebBridge({ coldBridgeUrl, coldBridgeToken, prompt = '', probeOnly = false, timeoutMs = 80000, freshChat = true }) {
  const base = String(coldBridgeUrl || '').trim().replace(/\/+$/, '');
  if (!base) {
    throw new Error('服务端未配置新加坡 Gemini Web 通道（PM_COLD_BRIDGE_URL 为空）');
  }
  const t0 = Date.now();
  let resp;
  try {
    resp = await fetch(`${base}/ai/text`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-API-Token': String(coldBridgeToken || ''),
      },
      body: JSON.stringify({
        probe_only: Boolean(probeOnly),
        prompt,
        fresh_chat: freshChat,
        timeout_sec: Math.max(15, Math.min(110, Math.round(timeoutMs / 1000) - 5)),
      }),
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (err) {
    const msg = err?.name === 'TimeoutError' ? '新加坡 Gemini Web 响应超时' : (err?.message || '隧道连接失败');
    throw new Error(`新加坡免费通道暂不可用：${msg}`);
  }

  const raw = await resp.text().catch(() => '');
  let json = {};
  try {
    json = JSON.parse(raw || '{}');
  } catch {}

  if (!resp.ok || json.ok === false) {
    const baseErr = json.error || json.needs_human || `HTTP ${resp.status}`;
    if (json.needs_human) {
      throw new Error(`新加坡免费 Gemini Web 需要人工重新登录或解除限流：${String(baseErr).slice(0, 120)}`);
    }
    throw new Error(`新加坡免费通道异常：${String(baseErr).slice(0, 140)}`);
  }

  return {
    text: stripThinkingBlocks(json.text || ''),
    model: String(json.model || 'Gemini Web（新加坡免费）'),
    loggedIn: json.logged_in !== false,
    needsHuman: String(json.needs_human || ''),
    latencyMs: Number(json.latency_ms || (Date.now() - t0)),
  };
}

export async function testAiProvider({ provider, apiUrl, apiKey, model, coldBridgeUrl, coldBridgeToken }) {
  const cleanProvider = provider === 'gemini_web' ? 'gemini_web' : 'openai_api';
  if (cleanProvider === 'gemini_web') {
    const res = await callGeminiWebBridge({
      coldBridgeUrl,
      coldBridgeToken,
      probeOnly: true,
      timeoutMs: 20000,
    });
    if (!res.loggedIn) {
      return {
        ok: false,
        provider: 'gemini_web',
        model: res.model,
        latency_ms: res.latencyMs,
        error: res.needsHuman || '新加坡 Gemini Web 未登录',
      };
    }
    return {
      ok: true,
      provider: 'gemini_web',
      model: res.model,
      latency_ms: res.latencyMs,
      message: `新加坡免费通道已连通（${res.model} · ${res.latencyMs}ms）`,
    };
  }

  const res = await callOpenAiChat({
    apiUrl,
    apiKey,
    model,
    systemPrompt: '只回复 OK 两个字母。',
    userPrompt: '连通测试',
    timeoutMs: 18000,
    maxTokens: 16,
  });
  return {
    ok: true,
    provider: 'openai_api',
    model: res.model,
    endpoint: res.endpoint,
    latency_ms: res.latencyMs,
    message: `API 连通成功（${res.model} · ${res.latencyMs}ms）`,
  };
}

function buildExpansionPrompt(query, libraryHint) {
  return `你是个人图库深度搜图助手。用户正在用一段模糊或抽象的口语描述寻找图库里的照片（图库含汽车改装样品、散件配件，也可能有日常照/表情包/截图/文档）。

用户输入：「${query}」
${libraryHint ? `当前搜索范围提示：${libraryHint}\n` : ''}
请拆解用户真实意图，仅返回一个 JSON 对象（不要输出多余解释）：
{
  "intent_summary": "15字以内概括想找的画面",
  "positive_queries": ["3到6个高命中搜索短语，如车型+部位/风格/场景"],
  "scene_keywords": ["4到10个可能出现在图片摘要、配件名、材质、颜色、背景、包装或文字里的中文词"],
  "exclude_keywords": ["用户明确说不要或排斥的词，没有则为空数组"],
  "standalone": null
}
规则：
- standalone 字段：若用户明确要未装车散件/放地上/拆件填 true；明确要整车实拍/装车效果填 false；未强调填 null。
- 汽车改装常见隐喻请主动翻译为标准词，例如：“车顶方盒子”→车顶行李箱/车顶平台，“车头防撞铁架子”→前护杠/牛栏杠/防撞杠，“老改新”→W463/W464/老改新，“小书包”→备胎罩。`;
}

function formatCandidateLine(idx, item) {
  const carBits = [item.brand, item.model, item.year, item.kit].filter((v) => v && v !== '未知').join(' ');
  const stBit = item.standalone ? '未装车散件' : (item.brand ? '装车/实拍' : (item.media_kind || '图'));
  const partsBit = Array.isArray(item.parts) ? item.parts.slice(0, 5).join(',') : '';
  const userBit = Array.isArray(item.user_tags) && item.user_tags.length > 0 ? `人工:${item.user_tags.slice(0, 3).join(',')}` : '';
  const ocrBit = item.ocr_text ? `字:${String(item.ocr_text).replace(/\s+/g, ' ').slice(0, 24)}` : '';
  const summ = String(item.summary || '').replace(/\s+/g, ' ').slice(0, 68);
  const cols = [carBits, stBit, item.color || '', partsBit, userBit, ocrBit, summ].filter(Boolean);
  return `[${idx}] ${cols.join(' | ')}`;
}

function buildRerankPrompt(query, plan, candidates, maxPicks) {
  const lines = candidates.map((c, i) => formatCandidateLine(i, c.item)).join('\n');
  return `你是个人图库深度搜图精排专家。请根据用户的抽象描述，从下面的候选图片摘要中挑选最符合描述的图片，按贴合度从高到低排序。

用户原始描述：「${query}」
意图理解：${plan.intent_summary || query}
${Array.isArray(plan.exclude_keywords) && plan.exclude_keywords.length > 0 ? `需要排除：${plan.exclude_keywords.join('、')}\n` : ''}${plan.standalone === true ? '形态偏好：优先未装车散件\n' : plan.standalone === false ? '形态偏好：优先整车装车实拍\n' : ''}
候选清单（共 ${candidates.length} 张）：
${lines}

请严格只返回一个 JSON 对象：
{
  "explanation": "用1句简洁大白话总结筛出的结果特点（20~45字）",
  "picks": [
    {"idx": 0, "reason": "8~18字匹配理由"}
  ]
}
规则：
- 只选真正贴合用户描述的编号（最多 ${maxPicks} 个），明显无关或违反排除条件的不要选；
- idx 必须是清单中存在的整数，不可重复、不可编造；
- 若全部不太贴合，也请挑出最接近的 3~8 张，并在 explanation 里坦诚说明。`;
}

function extractCjkBigramsAndWords(text) {
  const norm = normalizeText(text);
  const out = new Set();
  for (const seg of norm.split(' ')) {
    if (!seg) continue;
    if (/^[a-z0-9]{2,}$/.test(seg)) {
      out.add(seg);
      continue;
    }
    const chars = [...seg];
    if (chars.length >= 2 && chars.length <= 6) out.add(seg);
    for (let i = 0; i + 1 < chars.length; i++) {
      const bg = chars[i] + chars[i + 1];
      if (!/^(那种|一个|这个|那个|就是|帮我|给我|找一|一下|有没有|不要|图片|照片)$/.test(bg)) {
        out.add(bg);
      }
    }
  }
  return [...out];
}

export function buildAiCandidatePool(scopedItems, rawQuery, plan = {}, maxCandidates = 72) {
  const scoreMap = new Map(); // item -> { item, score, reasons: Set }
  const addScore = (item, delta, reason = '') => {
    let rec = scoreMap.get(item);
    if (!rec) {
      rec = { item, score: 0, reasons: new Set() };
      scoreMap.set(item, rec);
    }
    rec.score += delta;
    if (reason) rec.reasons.add(reason);
  };

  const queries = [];
  const rawClean = String(rawQuery || '').trim();
  if (rawClean) queries.push({ q: rawClean, weight: 1.0 });
  if (Array.isArray(plan.positive_queries)) {
    for (const pq of plan.positive_queries.slice(0, 6)) {
      const s = String(pq || '').trim();
      if (s && !queries.some((x) => x.q === s)) {
        queries.push({ q: s, weight: 1.15 });
      }
    }
  }

  // Branch 1: Multi-query fuzzy search recall
  for (const { q, weight } of queries) {
    const parsed = parseQuery(q);
    if (parsed.concepts.length === 0 && parsed.residuals.length === 0) continue;
    const { results } = searchWithSoftFallback(scopedItems, q, { parsed, minFullMatches: 12 });
    const top = results.slice(0, 80);
    top.forEach((r, rank) => {
      const rankBonus = Math.max(0, 45 - rank * 0.5);
      addScore(r.item, Math.round((r.score * 0.35 + rankBonus) * weight), r.reasons?.[0] || q);
    });
  }

  // Branch 2: Scene / material / color / OCR / summary keyword & bigram recall
  const sceneKws = [];
  if (Array.isArray(plan.scene_keywords)) {
    for (const kw of plan.scene_keywords.slice(0, 12)) {
      const k = normalizeText(kw).replace(/\s+/g, '');
      if (k.length >= 2) sceneKws.push(k);
    }
  }
  const rawBigrams = extractCjkBigramsAndWords(rawClean);
  const excludeKws = Array.isArray(plan.exclude_keywords)
    ? plan.exclude_keywords.map((k) => normalizeText(k).replace(/\s+/g, '')).filter((k) => k.length >= 2)
    : [];

  for (const item of scopedItems) {
    const compact = item._idx?.rawCompact || normalizeText([item.brand, item.model, item.kit, ...(item.parts || []), item.summary, item.ocr_text, ...(item.user_tags || [])].join(' ')).replace(/\s+/g, '');
    if (!compact) continue;

    let kwPts = 0;
    let kwHits = 0;
    for (const k of sceneKws) {
      if (compact.includes(k)) {
        kwPts += 16 + Math.min(k.length, 6) * 2;
        kwHits++;
      }
    }
    let bgPts = 0;
    for (const bg of rawBigrams) {
      if (compact.includes(bg)) bgPts += 6;
    }
    const existing = scoreMap.get(item);
    if (existing || kwHits > 0 || bgPts >= 12) {
      if (kwPts > 0) addScore(item, kwPts);
      if (bgPts > 0) addScore(item, Math.min(bgPts, 36));
      if (plan.standalone === true) {
        addScore(item, item.standalone ? 30 : -24);
      } else if (plan.standalone === false) {
        addScore(item, !item.standalone ? 24 : -28);
      }
      for (const ex of excludeKws) {
        if (compact.includes(ex)) addScore(item, -42);
      }
    }
  }

  const ranked = [...scoreMap.values()]
    .filter((r) => r.score > 0)
    .sort((a, b) => b.score - a.score || String(b.item.cap || '').localeCompare(String(a.item.cap || '')));
  return ranked.slice(0, maxCandidates).map((r) => ({
    item: r.item,
    score: Math.round(r.score),
    reasons: [...r.reasons].slice(0, 3),
  }));
}

export async function runAiDeepSearch({
  query,
  scopedItems,
  provider = 'openai_api',
  apiUrl = '',
  apiKey = '',
  model = '',
  coldBridgeUrl = '',
  coldBridgeToken = '',
  libraryHint = '',
  maxResults = 24,
}) {
  const cleanQuery = String(query || '').trim();
  if (!cleanQuery) throw new Error('请输入要深度搜索的描述');
  if (!Array.isArray(scopedItems) || scopedItems.length === 0) {
    return {
      provider,
      model: model || (provider === 'gemini_web' ? 'Gemini Web' : ''),
      explanation: '当前搜索范围内暂无图片',
      intent_summary: cleanQuery,
      expanded_queries: [],
      candidate_count: 0,
      picks: [],
    };
  }

  const cleanProvider = provider === 'gemini_web' ? 'gemini_web' : 'openai_api';
  const invoke = async (sysPrompt, userPrompt, maxTokens, freshChat = true) => {
    if (cleanProvider === 'gemini_web') {
      const fullPrompt = sysPrompt ? `${sysPrompt}\n\n${userPrompt}` : userPrompt;
      return callGeminiWebBridge({
        coldBridgeUrl,
        coldBridgeToken,
        prompt: fullPrompt,
        freshChat,
        timeoutMs: 80000,
      });
    }
    return callOpenAiChat({
      apiUrl,
      apiKey,
      model,
      systemPrompt: sysPrompt,
      userPrompt,
      timeoutMs: 28000,
      maxTokens,
    });
  };

  // Stage 1: AI Intent Expansion
  const expPrompt = buildExpansionPrompt(cleanQuery, libraryHint);
  const stage1 = await invoke(
    '你是严谨的中文图库搜索意图解析器，只输出合法 JSON。',
    expPrompt,
    450,
    true
  );
  const plan = extractFirstJsonObject(stage1.text) || {
    intent_summary: cleanQuery,
    positive_queries: [cleanQuery],
    scene_keywords: [],
    exclude_keywords: [],
    standalone: null,
  };

  const candLimit = cleanProvider === 'gemini_web' ? 56 : 72;
  const candidates = buildAiCandidatePool(scopedItems, cleanQuery, plan, candLimit);
  if (candidates.length === 0) {
    return {
      provider: cleanProvider,
      model: stage1.model,
      explanation: `未能按「${plan.intent_summary || cleanQuery}」在当前图库召回匹配图片，可尝试放宽描述或切换目录范围`,
      intent_summary: String(plan.intent_summary || cleanQuery),
      expanded_queries: Array.isArray(plan.positive_queries) ? plan.positive_queries.slice(0, 6) : [],
      candidate_count: 0,
      picks: [],
    };
  }

  // Stage 2: AI Deep Semantic Rerank (reuses same chat on gemini_web for speed!)
  const cappedMax = Math.max(1, Math.min(40, Number(maxResults || 24)));
  let rerankObj = null;
  let usedModel = stage1.model;
  let fallbackUsed = false;
  try {
    const rrPrompt = buildRerankPrompt(cleanQuery, plan, candidates, cappedMax);
    const stage2 = await invoke(
      '你是严谨的中文图库语义精排专家，只输出合法 JSON。',
      rrPrompt,
      1100,
      false
    );
    usedModel = stage2.model || usedModel;
    rerankObj = extractFirstJsonObject(stage2.text);
  } catch {
    fallbackUsed = true;
  }

  const finalPicks = [];
  const seenIdx = new Set();
  if (rerankObj && Array.isArray(rerankObj.picks)) {
    for (const p of rerankObj.picks) {
      const idx = Number(p?.idx);
      if (!Number.isInteger(idx) || idx < 0 || idx >= candidates.length || seenIdx.has(idx)) continue;
      seenIdx.add(idx);
      const reason = String(p?.reason || '').trim().slice(0, 40);
      finalPicks.push({
        item: candidates[idx].item,
        score: 1000 - finalPicks.length * 10,
        reasons: reason ? [`✨ ${reason}`] : ['✨ AI 深度匹配'],
      });
      if (finalPicks.length >= cappedMax) break;
    }
  }

  // Graceful fallback if model returned empty/invalid picks or Stage 2 timed out
  if (finalPicks.length === 0) {
    fallbackUsed = true;
    for (const c of candidates.slice(0, cappedMax)) {
      finalPicks.push({
        item: c.item,
        score: c.score,
        reasons: c.reasons.length > 0 ? [`✨ ${c.reasons[0]}`] : ['✨ AI 扩词召回'],
      });
    }
  }

  const explanation = String(rerankObj?.explanation || '').trim() ||
    (fallbackUsed
      ? `AI 扩词「${plan.intent_summary || cleanQuery}」召回 ${finalPicks.length} 张候选图`
      : `AI 已深度筛出 ${finalPicks.length} 张贴合「${plan.intent_summary || cleanQuery}」的图片`);

  return {
    provider: cleanProvider,
    model: usedModel,
    explanation,
    intent_summary: String(plan.intent_summary || cleanQuery),
    expanded_queries: Array.isArray(plan.positive_queries) ? plan.positive_queries.slice(0, 6) : [],
    candidate_count: candidates.length,
    fallback_used: fallbackUsed,
    picks: finalPicks,
  };
}
