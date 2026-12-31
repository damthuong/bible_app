/**
 * Cloudflare Worker proxy for Kinh Thanh AI mobile app.
 *
 * Keeps GEMINI_API_KEY in Cloudflare Secrets, enforces per-device rate limits
 * via Workers KV, and caches embeddings/answers to conserve quota.
 */

const GEMINI_BASE_URL =
  'https://generativelanguage.googleapis.com/v1beta/models';
const DEFAULT_EMBEDDING_MODEL = 'gemini-embedding-001';
const DEFAULT_ANSWER_MODEL = 'gemini-3.1-flash-lite';
const EMBEDDING_DIM = 768;
const DEFAULT_DAILY_LIMIT = 20;
const DEFAULT_MINUTE_LIMIT = 10;

const PACK_FILES = {
  '/pack/manifest.json': {
    key: 'manifest.json',
    contentType: 'application/json; charset=utf-8',
  },
  '/pack/bible_knowledge.db.gz': {
    key: 'bible_knowledge.db.gz',
    contentType: 'application/gzip',
  },
};

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, X-App-Token, X-Device-Id',
};

function jsonResponse(data, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

async function sha256Hex(text) {
  const bytes = new TextEncoder().encode(text);
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

function getClientIdentity(request) {
  const deviceId = (request.headers.get('X-Device-Id') || '').trim();
  const ip = (request.headers.get('CF-Connecting-IP') || 'unknown').trim();
  if (deviceId && deviceId.length >= 8 && deviceId.length <= 128) {
    return `dev:${deviceId}`;
  }
  return `ip:${ip}`;
}

function todayUtcKey() {
  return new Date().toISOString().slice(0, 10); // YYYY-MM-DD
}

function currentMinuteKey() {
  return new Date().toISOString().slice(0, 16); // YYYY-MM-DDTHH:MM
}

async function checkAndIncrementLimit(kv, key, limit, ttlSeconds) {
  if (!kv || limit <= 0) {
    return { allowed: true, count: 0, remaining: limit };
  }
  const raw = await kv.get(key);
  const current = raw ? parseInt(raw, 10) || 0 : 0;
  if (current >= limit) {
    return { allowed: false, count: current, remaining: 0 };
  }
  const next = current + 1;
  await kv.put(key, String(next), { expirationTtl: ttlSeconds });
  return { allowed: true, count: next, remaining: Math.max(0, limit - next) };
}

async function callGemini(apiKey, model, method, payload) {
  const url = `${GEMINI_BASE_URL}/${model}:${method}?key=${encodeURIComponent(apiKey)}`;
  const resp = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  });
  const text = await resp.text();
  return { status: resp.status, text };
}

export default {
  async fetch(request, env) {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const embeddingModel = env.GEMINI_EMBEDDING_MODEL || DEFAULT_EMBEDDING_MODEL;
    const answerModel = env.GEMINI_ANSWER_MODEL || DEFAULT_ANSWER_MODEL;
    const dailyLimit = parseInt(env.DAILY_LIMIT || String(DEFAULT_DAILY_LIMIT), 10);
    const minuteLimit = parseInt(env.MINUTE_LIMIT || String(DEFAULT_MINUTE_LIMIT), 10);

    if (request.method === 'GET' && url.pathname === '/health') {
      return jsonResponse({
        ok: true,
        embeddingModel,
        answerModel,
        dailyLimit,
        minuteLimit,
        hasGeminiKey: Boolean(env.GEMINI_API_KEY),
        hasKv: Boolean(env.RATE_LIMIT_KV),
        hasPackBucket: Boolean(env.PACK_BUCKET),
      });
    }

    const packFile = request.method === 'GET' ? PACK_FILES[url.pathname] : null;
    if (packFile) {
      if (!env.PACK_BUCKET) {
        return jsonResponse(
          {
            error: 'pack_storage_unavailable',
            message: 'Kho gói tri thức chưa được kích hoạt.',
          },
          503,
        );
      }
      const obj = await env.PACK_BUCKET.get(packFile.key);
      if (!obj) {
        return jsonResponse(
          {
            error: 'pack_not_found',
            message: 'Gói tri thức chưa được tải lên.',
          },
          404,
        );
      }
      return new Response(obj.body, {
        status: 200,
        headers: {
          'Content-Type': packFile.contentType,
          'Content-Length': String(obj.size),
          'Cache-Control': 'public, max-age=3600',
          ...CORS_HEADERS,
        },
      });
    }

    if (request.method !== 'POST') {
      return jsonResponse({ error: 'method_not_allowed' }, 405);
    }

    // Verify lightweight app token if configured.
    if (env.AI_PROXY_TOKEN) {
      const provided = (request.headers.get('X-App-Token') || '').trim();
      if (provided !== env.AI_PROXY_TOKEN) {
        return jsonResponse({ error: 'unauthorized', message: 'App token không hợp lệ.' }, 401);
      }
    }

    if (!env.GEMINI_API_KEY) {
      return jsonResponse(
        { error: 'server_misconfigured', message: 'Proxy chưa được cấu hình GEMINI_API_KEY.' },
        500,
      );
    }

    let body;
    try {
      body = await request.json();
    } catch {
      return jsonResponse({ error: 'invalid_json', message: 'Dữ liệu JSON không hợp lệ.' }, 400);
    }

    const clientId = getClientIdentity(request);
    const kv = env.RATE_LIMIT_KV;

    // Per-minute burst guard for all POST endpoints.
    const minCheck = await checkAndIncrementLimit(
      kv,
      `rl:min:${clientId}:${currentMinuteKey()}`,
      minuteLimit,
      120,
    );
    if (!minCheck.allowed) {
      return jsonResponse(
        {
          error: 'rate_limit_exceeded',
          scope: 'minute',
          limit: minuteLimit,
          message: 'Bạn đang hỏi quá nhanh. Vui lòng đợi 1 phút rồi thử lại.',
        },
        429,
      );
    }

    if (url.pathname === '/v1/embed') {
      const query = typeof body.query === 'string' ? body.query.trim() : '';
      if (!query) {
        return jsonResponse({ error: 'missing_query', message: 'Thiếu nội dung câu hỏi.' }, 400);
      }

      const cacheKey = `cache:embed:${embeddingModel}:${await sha256Hex(query.toLowerCase())}`;
      if (kv) {
        const cached = await kv.get(cacheKey);
        if (cached) {
          return new Response(cached, {
            status: 200,
            headers: {
              'Content-Type': 'application/json; charset=utf-8',
              'X-Cache': 'HIT',
              ...CORS_HEADERS,
            },
          });
        }
      }

      const result = await callGemini(env.GEMINI_API_KEY, embeddingModel, 'embedContent', {
        model: `models/${embeddingModel}`,
        content: { parts: [{ text: query }] },
        taskType: 'RETRIEVAL_QUERY',
        outputDimensionality: EMBEDDING_DIM,
      });

      if (result.status === 200 && kv) {
        await kv.put(cacheKey, result.text, { expirationTtl: 60 * 60 * 24 * 7 });
      }

      return new Response(result.text, {
        status: result.status,
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'X-Cache': 'MISS',
          ...CORS_HEADERS,
        },
      });
    }

    if (url.pathname === '/v1/answer') {
      const query = typeof body.query === 'string' ? body.query.trim() : '';
      const contextBlock = typeof body.contextBlock === 'string' ? body.contextBlock : '';
      if (!query) {
        return jsonResponse({ error: 'missing_query', message: 'Thiếu nội dung câu hỏi.' }, 400);
      }

      const cacheKey = `cache:ans:${answerModel}:${await sha256Hex(`${query.toLowerCase()}\n---\n${contextBlock}`)}`;
      if (kv) {
        const cached = await kv.get(cacheKey);
        if (cached) {
          return new Response(cached, {
            status: 200,
            headers: {
              'Content-Type': 'application/json; charset=utf-8',
              'X-Cache': 'HIT',
              ...CORS_HEADERS,
            },
          });
        }
      }

      // Daily quota per device (only charged on /v1/answer cache misses).
      const dayCheck = await checkAndIncrementLimit(
        kv,
        `rl:day:${clientId}:${todayUtcKey()}`,
        dailyLimit,
        60 * 60 * 36,
      );
      if (!dayCheck.allowed) {
        return jsonResponse(
          {
            error: 'rate_limit_exceeded',
            scope: 'daily',
            limit: dailyLimit,
            message: `Bạn đã dùng hết ${dailyLimit} lượt hỏi miễn phí hôm nay. Vui lòng quay lại vào ngày mai.`,
          },
          429,
          {
            'X-RateLimit-Limit': String(dailyLimit),
            'X-RateLimit-Remaining': '0',
          },
        );
      }

      const prompt = `Bạn là trợ lý tra cứu Kinh Thánh tiếng Việt. Chỉ trả lời dựa trên ngữ cảnh được cung cấp dưới đây; nếu ngữ cảnh không đủ thông tin, hãy nói rõ.
Trả về JSON hợp lệ theo đúng cấu trúc:
{"answer": "câu trả lời ngắn gọn, chính xác bằng tiếng Việt", "references": [{"book_slug": "mã sách", "chapter": 1, "verse_start": 1, "verse_end": 1, "reason": "lý do trích dẫn"}]}

Ngữ cảnh Kinh Thánh:
${contextBlock}

Câu hỏi: ${query}`;

      const result = await callGemini(env.GEMINI_API_KEY, answerModel, 'generateContent', {
        contents: [{ parts: [{ text: prompt }] }],
        generationConfig: {
          responseMimeType: 'application/json',
          temperature: 0.2,
        },
      });

      if (result.status === 200 && kv) {
        await kv.put(cacheKey, result.text, { expirationTtl: 60 * 60 * 24 });
      }

      return new Response(result.text, {
        status: result.status,
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'X-Cache': 'MISS',
          'X-RateLimit-Limit': String(dailyLimit),
          'X-RateLimit-Remaining': String(dayCheck.remaining),
          ...CORS_HEADERS,
        },
      });
    }

    return jsonResponse({ error: 'not_found' }, 404);
  },
};
