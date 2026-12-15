import http from 'node:http';
import crypto from 'node:crypto';
import os from 'node:os';

const HOST = process.env.HOST || '0.0.0.0';
const PORT = Number.parseInt(process.env.PORT || '8787', 10);
const DEFAULT_CHUNK_DELAY_MS = Number.parseInt(
  process.env.MOCK_CHUNK_DELAY_MS || '45',
  10,
);
const TIMEOUT_HOLD_MS = Number.parseInt(
  process.env.MOCK_TIMEOUT_HOLD_MS || '120000',
  10,
);

function nowUnixSeconds() {
  return Math.floor(Date.now() / 1000);
}

function makeCompletionId() {
  return `chatcmpl-mock-${crypto.randomBytes(6).toString('hex')}`;
}

function writeCorsHeaders(res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
}

function writeJson(res, statusCode, payload) {
  writeCorsHeaders(res);
  const body = JSON.stringify(payload);
  res.writeHead(statusCode, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
  });
  res.end(body);
}

function beginSse(res) {
  writeCorsHeaders(res);
  res.socket?.setNoDelay(true);
  res.writeHead(200, {
    'Content-Type': 'text/event-stream; charset=utf-8',
    'Cache-Control': 'no-cache, no-transform',
    Connection: 'keep-alive',
    'X-Accel-Buffering': 'no',
  });
}

function formatOpenAiChunk({ id, created, model, role, content, finishReason }) {
  const delta = {};
  if (role) delta.role = role;
  if (content !== undefined) delta.content = content;

  const payload = {
    id,
    object: 'chat.completion.chunk',
    created,
    model,
    choices: [
      {
        index: 0,
        delta,
        finish_reason: finishReason ?? null,
      },
    ],
  };
  return `data: ${JSON.stringify(payload)}\n\n`;
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let totalBytes = 0;
    const maxBytes = 2 * 1024 * 1024;

    req.on('data', (chunk) => {
      totalBytes += chunk.length;
      if (totalBytes > maxBytes) {
        reject(new Error('Request body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });

    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8').trim();
      if (!raw) {
        resolve({});
        return;
      }
      try {
        resolve(JSON.parse(raw));
      } catch (err) {
        reject(new Error(`Invalid JSON body: ${err.message}`));
      }
    });

    req.on('error', reject);
  });
}

function extractLastUserText(messages) {
  if (!Array.isArray(messages)) return '';
  for (let i = messages.length - 1; i >= 0; i -= 1) {
    const item = messages[i];
    if (item && item.role === 'user') {
      if (typeof item.content === 'string') return item.content;
      if (Array.isArray(item.content)) {
        return item.content
          .map((part) => (typeof part?.text === 'string' ? part.text : ''))
          .join('');
      }
    }
  }
  return '';
}

function buildNormalMarkdownReply(userPrompt, messageCount) {
  const safePrompt = (userPrompt || '你好').trim().slice(0, 80);
  return [
    `### 收到你的消息：「${safePrompt}」\n\n`,
    `这是一段来自 **本地 Mock SSE 服务** 的 OpenAI 兼容协议流式回复（当前上下文消息数：\`${messageCount}\`）。`,
    `本回复包含中文、English 与常见 Markdown 元素，可用于验证流式渲染与自动滚动体验。\n\n`,
    `#### 1. 核心验证点\n`,
    `- **逐字/分块流式渲染**：通过 \`text/event-stream\` 持续推送 \`choices[0].delta.content\`。\n`,
    `- **状态机流转**：依次覆盖 \`pending\` -> \`streaming\` -> \`completed\`，并支持随时点击停止进入 \`stopped\`。\n`,
    `- **多字节与长文本**：支持中文标点、Emoji 🚀✅ 与长段落换行排版。\n\n`,
    `#### 2. Dart 代码块示例\n`,
    `\`\`\`dart\n`,
    `final stream = byteStream\n`,
    `    .cast<List<int>>()\n`,
    `    .transform(const Utf8Decoder(allowMalformed: false));\n`,
    `\`\`\`\n\n`,
    `> 提示：你可以发送 \`error_500\`、\`error_429\`、\`timeout\`、\`read_timeout\`、\`broken_stream\`、\`bad_json\` 或 \`utf8_split\` 来触发对应异常与边界测试场景。\n\n`,
    `#### 3. 验收检查表\n`,
    `1. 生成过程中向上滑动历史记录时，列表不应强制拉回底部。\n`,
    `2. 生成中途点击「停止」应立即断开当前 HTTP 流并保留已输出内容。\n`,
    `3. 杀掉进程重启 App 后，本条记录应能从本地 SQLite 完整恢复。\n`,
  ].join('');
}

function splitToChunks(text, minSize = 2, maxSize = 6) {
  const chars = Array.from(text);
  const chunks = [];
  let cursor = 0;
  let step = 0;
  while (cursor < chars.length) {
    const span = minSize + (step % (maxSize - minSize + 1));
    chunks.push(chars.slice(cursor, cursor + span).join(''));
    cursor += span;
    step += 1;
  }
  return chunks;
}

function scheduleSteps(res, req, steps, onFinish) {
  let closed = false;
  const timers = new Set();

  const cleanup = () => {
    if (closed) return;
    closed = true;
    for (const timer of timers) {
      clearTimeout(timer);
    }
    timers.clear();
  };

  req.on('close', () => {
    if (!res.writableEnded) {
      console.log('[MockSSE] Client disconnected early (cancelled)');
    }
    cleanup();
  });
  res.on('close', cleanup);

  let elapsed = 0;
  for (const step of steps) {
    elapsed += step.delayMs;
    const timer = setTimeout(() => {
      timers.delete(timer);
      if (closed || res.writableEnded) return;
      step.run();
    }, elapsed);
    timers.add(timer);
  }

  if (onFinish) {
    const endTimer = setTimeout(() => {
      timers.delete(endTimer);
      if (closed || res.writableEnded) return;
      onFinish();
    }, elapsed + 10);
    timers.add(endTimer);
  }
}

function handleErrorStatus(res, statusCode, code, message) {
  console.log(`[MockSSE] -> HTTP ${statusCode} (${code})`);
  writeJson(res, statusCode, {
    error: {
      message,
      type: statusCode === 429 ? 'rate_limit_error' : 'server_error',
      code,
    },
  });
}

function handleTimeout(req, res, { afterFirstChunk }) {
  const mode = afterFirstChunk ? 'read_timeout (after first chunk)' : 'timeout (no headers)';
  console.log(`[MockSSE] -> Simulating ${mode}, holding for ${TIMEOUT_HOLD_MS}ms`);

  let timer = null;
  const clearHold = () => {
    if (timer) {
      clearTimeout(timer);
      timer = null;
    }
  };
  res.on('close', () => {
    if (!res.writableEnded) {
      console.log(`[MockSSE] Client closed connection during ${mode}`);
    }
    clearHold();
  });
  req.on('aborted', () => {
    console.log(`[MockSSE] Client aborted request during ${mode}`);
    clearHold();
  });

  if (afterFirstChunk) {
    const id = makeCompletionId();
    const created = nowUnixSeconds();
    beginSse(res);
    res.write(
      formatOpenAiChunk({
        id,
        created,
        model: 'ai-chat-mock-sse',
        role: 'assistant',
        content: '正在流式生成中，接下来将模拟服务端长时间无响应（读取超时）...',
      }),
    );
  }

  timer = setTimeout(() => {
    if (!res.writableEnded) {
      if (!res.headersSent) {
        writeJson(res, 504, {
          error: {
            message: 'Mock gateway timeout after hold window',
            type: 'timeout_error',
            code: 'mock_timeout',
          },
        });
      } else {
        res.end();
      }
    }
  }, TIMEOUT_HOLD_MS);
}

function handleBrokenStream(req, res, model) {
  console.log('[MockSSE] -> Simulating broken_stream (abrupt TCP destroy mid-stream)');
  const id = makeCompletionId();
  const created = nowUnixSeconds();
  beginSse(res);

  const partialChunks = [
    '### 异常断流测试\n\n',
    '正在正常输出前半段内容，',
    '客户端应当已经进入 `streaming` 状态并展示这部分文本。',
    '\n\n接下来服务端将在未发送 `[DONE]` 的情况下强制断开连接……',
  ];

  const steps = partialChunks.map((text, idx) => ({
    delayMs: idx === 0 ? 60 : DEFAULT_CHUNK_DELAY_MS * 2,
    run: () => {
      res.write(
        formatOpenAiChunk({
          id,
          created,
          model,
          role: idx === 0 ? 'assistant' : undefined,
          content: text,
        }),
      );
    },
  }));

  steps.push({
    delayMs: 120,
    run: () => {
      console.log('[MockSSE] Destroying TCP socket abruptly');
      res.socket?.destroy();
    },
  });

  scheduleSteps(res, req, steps);
}

function handleBadJson(req, res, model) {
  console.log('[MockSSE] -> Simulating bad_json (malformed JSON SSE payload)');
  const id = makeCompletionId();
  const created = nowUnixSeconds();
  beginSse(res);

  const steps = [
    {
      delayMs: 50,
      run: () => {
        res.write(
          formatOpenAiChunk({
            id,
            created,
            model,
            role: 'assistant',
            content: '前两条 chunk 正常解析，下一条将发送非法 JSON：',
          }),
        );
      },
    },
    {
      delayMs: 80,
      run: () => {
        res.write('data: {"id":"chatcmpl-bad","choices":[{"delta":{"content":"broken\n\n');
      },
    },
    {
      delayMs: 60,
      run: () => {
        res.write('data: not_valid_json_at_all\n\n');
        res.write('data: [DONE]\n\n');
        res.end();
      },
    },
  ];

  scheduleSteps(res, req, steps);
}

function handleUtf8AndPacketSplit(req, res, model) {
  console.log('[MockSSE] -> Simulating utf8_split (cross-chunk UTF-8 + sticky/half TCP packets)');
  const id = makeCompletionId();
  const created = nowUnixSeconds();
  beginSse(res);

  const frame1 = Buffer.from(
    formatOpenAiChunk({
      id,
      created,
      model,
      role: 'assistant',
      content: '【跨包UTF-8测试】中文多字节字符与Emoji🚀',
    }),
    'utf8',
  );
  const frame2 = Buffer.from(
    formatOpenAiChunk({
      id,
      created,
      model,
      content: '被故意从字节中间截断，',
    }),
    'utf8',
  );
  const frame3 = Buffer.from(
    formatOpenAiChunk({
      id,
      created,
      model,
      content: '并且与下一帧粘包发送 ✅。\n',
    }),
    'utf8',
  );
  const frameDone = Buffer.from(
    `${formatOpenAiChunk({
      id,
      created,
      model,
      finishReason: 'stop',
    })}data: [DONE]\n\n`,
    'utf8',
  );

  // 故意在 frame1 内部多字节中文/Emoji 处按奇数偏移切开，并把 frame2+frame3 粘包发送
  const splitIdx1 = Math.floor(frame1.length * 0.62);
  const splitIdx2 = Math.min(frame1.length - 3, splitIdx1 + 5);

  const rawPackets = [
    frame1.subarray(0, splitIdx1),
    frame1.subarray(splitIdx1, splitIdx2),
    Buffer.concat([frame1.subarray(splitIdx2), frame2.subarray(0, 12)]),
    Buffer.concat([frame2.subarray(12), frame3]),
    frameDone,
  ];

  const steps = rawPackets.map((buf, idx) => ({
    delayMs: idx === 0 ? 50 : 70,
    run: () => res.write(buf),
  }));

  scheduleSteps(res, req, steps, () => res.end());
}

function handleNormalStream(req, res, { model, userPrompt, messageCount }) {
  console.log(`[MockSSE] -> Streaming normal Markdown reply (messages=${messageCount})`);
  const id = makeCompletionId();
  const created = nowUnixSeconds();
  beginSse(res);

  // 先发送一条 SSE 注释心跳，检验解析器忽略 `:` 注释行
  res.write(': mock-sse-connected\n\n');

  const fullText = buildNormalMarkdownReply(userPrompt, messageCount);
  const chunks = splitToChunks(fullText, 3, 8);

  const steps = chunks.map((text, idx) => ({
    delayMs: idx === 0 ? 120 : DEFAULT_CHUNK_DELAY_MS,
    run: () => {
      res.write(
        formatOpenAiChunk({
          id,
          created,
          model,
          role: idx === 0 ? 'assistant' : undefined,
          content: text,
        }),
      );
    },
  }));

  steps.push({
    delayMs: DEFAULT_CHUNK_DELAY_MS,
    run: () => {
      res.write(
        formatOpenAiChunk({
          id,
          created,
          model,
          finishReason: 'stop',
        }),
      );
      res.write('data: [DONE]\n\n');
    },
  });

  scheduleSteps(res, req, steps, () => res.end());
}

async function handleChatCompletions(req, res) {
  let body;
  try {
    body = await readJsonBody(req);
  } catch (err) {
    handleErrorStatus(res, 400, 'invalid_request_body', err.message);
    return;
  }

  const model = typeof body.model === 'string' && body.model.trim()
    ? body.model.trim()
    : 'ai-chat-mock-sse';
  const messages = Array.isArray(body.messages) ? body.messages : [];
  const lastUserText = extractLastUserText(messages);
  const lower = lastUserText.toLowerCase();

  console.log(
    `[MockSSE] POST ${req.url} model=${model} stream=${body.stream !== false} prompt="${lastUserText.slice(0, 60)}"`,
  );

  if (lower.includes('error_500')) {
    handleErrorStatus(
      res,
      500,
      'mock_internal_server_error',
      '模拟服务端内部错误（HTTP 500），请点击重试。',
    );
    return;
  }

  if (lower.includes('error_429')) {
    handleErrorStatus(
      res,
      429,
      'mock_rate_limit_exceeded',
      '模拟请求过于频繁（HTTP 429），请稍后重试。',
    );
    return;
  }

  if (lower.includes('read_timeout')) {
    handleTimeout(req, res, { afterFirstChunk: true });
    return;
  }

  if (lower.includes('timeout')) {
    handleTimeout(req, res, { afterFirstChunk: false });
    return;
  }

  if (lower.includes('broken_stream')) {
    handleBrokenStream(req, res, model);
    return;
  }

  if (lower.includes('bad_json')) {
    handleBadJson(req, res, model);
    return;
  }

  if (lower.includes('utf8_split')) {
    handleUtf8AndPacketSplit(req, res, model);
    return;
  }

  // 支持非流式调试请求（stream: false）
  if (body.stream === false) {
    const content = buildNormalMarkdownReply(lastUserText, messages.length);
    writeJson(res, 200, {
      id: makeCompletionId(),
      object: 'chat.completion',
      created: nowUnixSeconds(),
      model,
      choices: [
        {
          index: 0,
          message: { role: 'assistant', content },
          finish_reason: 'stop',
        },
      ],
    });
    return;
  }

  handleNormalStream(req, res, {
    model,
    userPrompt: lastUserText,
    messageCount: messages.length,
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);

  if (req.method === 'OPTIONS') {
    writeCorsHeaders(res);
    res.writeHead(204);
    res.end();
    return;
  }

  if (req.method === 'GET' && (url.pathname === '/health' || url.pathname === '/')) {
    writeJson(res, 200, {
      status: 'ok',
      service: 'ai-chat-mock-sse',
      endpoints: ['POST /v1/chat/completions'],
      triggers: [
        'normal (default Markdown stream)',
        'error_500',
        'error_429',
        'timeout',
        'read_timeout',
        'broken_stream',
        'bad_json',
        'utf8_split',
      ],
    });
    return;
  }

  if (
    req.method === 'POST' &&
    (url.pathname === '/v1/chat/completions' || url.pathname === '/chat/completions')
  ) {
    await handleChatCompletions(req, res);
    return;
  }

  handleErrorStatus(res, 404, 'not_found', `Route not found: ${req.method} ${url.pathname}`);
});

function isPrivateLanIpv4(address) {
  return (
    address.startsWith('192.168.') ||
    address.startsWith('10.') ||
    /^172\.(1[6-9]|2\d|3[0-1])\./.test(address)
  );
}

function getLanAddresses() {
  const interfaces = os.networkInterfaces();
  const preferred = [];
  const fallback = [];
  for (const [name, entries] of Object.entries(interfaces)) {
    if (!entries) continue;
    const isVirtualTunnel = /^(utun|tun|tap|awdl|llw|bridge|docker)/i.test(name);
    for (const entry of entries) {
      const isIpv4 = entry.family === 'IPv4' || entry.family === 4;
      if (!isIpv4 || entry.internal || !entry.address) continue;
      if (!isVirtualTunnel && isPrivateLanIpv4(entry.address)) {
        preferred.push({ name, address: entry.address });
      } else if (!isVirtualTunnel) {
        fallback.push({ name, address: entry.address });
      }
    }
  }
  return preferred.length > 0 ? preferred : fallback;
}

server.on('error', (err) => {
  if (err && err.code === 'EADDRINUSE') {
    console.error(`[MockSSE] 启动失败：端口 ${PORT} 已被占用。`);
    console.error(`[MockSSE] 排查占用进程：lsof -nP -iTCP:${PORT} -sTCP:LISTEN`);
    console.error(`[MockSSE] 或指定其他端口启动：PORT=${PORT + 1} npm start`);
    process.exit(1);
  }
  throw err;
});

server.listen(PORT, HOST, () => {
  const lanAddresses = getLanAddresses();
  console.log(`[MockSSE] Listening on http://${HOST}:${PORT}`);
  console.log(`[MockSSE] ${'Local / iOS Base URL:'.padEnd(28)}http://127.0.0.1:${PORT}/v1`);
  console.log(`[MockSSE] ${'Android Emulator Base URL:'.padEnd(28)}http://10.0.2.2:${PORT}/v1`);
  if (lanAddresses.length > 0) {
    for (const { name, address } of lanAddresses) {
      const label = `LAN Base URL (${name}):`;
      console.log(`[MockSSE] ${label.padEnd(28)}http://${address}:${PORT}/v1`);
    }
  } else {
    console.log(`[MockSSE] ${'LAN Base URL:'.padEnd(28)}(未检测到可用局域网 IPv4 地址)`);
  }
  console.log(`[MockSSE] ${'Chat Completions Endpoint:'.padEnd(28)}POST /v1/chat/completions`);
  console.log(`[MockSSE] ${'Health check:'.padEnd(28)}GET  http://127.0.0.1:${PORT}/health`);
});
