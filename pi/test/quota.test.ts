// Tests for pi/quota.ts. Stubbed fetch only: nothing here touches the network.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createQuota } from "../quota.ts";

const NOW_MS = Date.UTC(2026, 11, 17, 12, 0, 0);
const NOW = NOW_MS / 1000;
const isoAt = (s: number) => new Date(s * 1000).toISOString();

const TOKEN = "tok-SENTINEL-SECRET-7f3a";
const ACCT = "ACCTSENTINEL42";
const ERRMSG = "PROVIDER-MSG-SENTINEL";
const b64u = (o: unknown) => Buffer.from(JSON.stringify(o)).toString("base64url");
const jwt = (claims: unknown) => `${b64u({ alg: "RS256" })}.${b64u(claims)}.sig`;
const CODEX_TOKEN = jwt({ "https://api.openai.com/auth": { chatgpt_account_id: ACCT }, sub: TOKEN });

const BASE: Record<string, string> = {
  "openai-codex": "https://chatgpt.com/backend-api",
  "kimi-coding": "https://api.kimi.com/coding/v1",
  "zai": "https://api.z.ai/api/coding/paas/v4",
  "zai-coding-cn": "https://open.bigmodel.cn/api/coding/paas/v4",
  "opencode-go": "https://opencode.ai/inference/go/openai/v1",
  "bazaarlink": "https://api.bazaarlink.ai/v1",
  "google-ai-ultra": "https://generativelanguage.googleapis.com/v1beta",
};

type Auth = { ok: true; apiKey?: string; headers?: Record<string, string | null>; baseUrl?: string } | { ok: false; error: string };

function fakeCtx(provider: string, o: { baseUrl?: string; auth?: Auth; mode?: string; token?: string } = {}) {
  const calls: unknown[] = [];
  const ctx: any = {
    mode: o.mode ?? "tui",
    model: { provider, id: "m", baseUrl: o.baseUrl ?? BASE[provider] },
    modelRegistry: {
      getApiKeyAndHeaders: async (m: unknown) => { calls.push(m); return o.auth ?? { ok: true, apiKey: o.token ?? TOKEN }; },
      getApiKeyForProvider: async () => { throw new Error("must not be used"); },
    },
  };
  return { ctx, calls };
}

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

function harness(respond: (url: string, init: RequestInit) => Response | Promise<Response> = () => json({}), timeoutMs?: number) {
  let now = NOW_MS;
  const calls: { url: string; init: RequestInit }[] = [];
  let updates = 0;
  const q = createQuota(() => { updates++; }, {
    now: () => now,
    timeoutMs,
    fetch: (async (url: string, init: RequestInit) => { calls.push({ url, init }); return respond(url, init); }) as any,
  });
  return { q, calls, advance: (ms: number) => { now += ms; }, updates: () => updates };
}

const flush = async () => { for (let i = 0; i < 20; i++) await new Promise((r) => setImmediate(r)); };

// ── fixtures (shapes pinned from openai/codex and @narumitw/pi-usage@0.66.0; OpenCode from opencode.ai/docs/go) ──
const FIX: Record<string, { body: unknown; five?: { pct: number; resetsAt?: number }; seven?: { pct: number; resetsAt?: number } }> = {
  "openai-codex": {
    body: { plan_type: "plus", rate_limit: { allowed: true, limit_reached: false,
      primary_window: { used_percent: 42, limit_window_seconds: 18000, reset_after_seconds: 3600, reset_at: NOW + 3600 },
      secondary_window: { used_percent: 7, limit_window_seconds: 604800, reset_after_seconds: 86400, reset_at: NOW + 86400 } },
      additional_rate_limits: [{ limit_name: "spark", rate_limit: { primary_window: { used_percent: 99, limit_window_seconds: 18000, reset_at: NOW } } }] },
    five: { pct: 42, resetsAt: NOW + 3600 }, seven: { pct: 7, resetsAt: NOW + 86400 },
  },
  "kimi-coding": {
    body: { usage: { limit: "100", used: "13", remaining: "87", resetTime: isoAt(NOW + 5 * 86400) },
      limits: [{ window: { duration: 300, timeUnit: "TIME_UNIT_MINUTE" }, detail: { limit: "100", remaining: "60", resetTime: isoAt(NOW + 7200) } }] },
    five: { pct: 40, resetsAt: NOW + 7200 }, seven: { pct: 13, resetsAt: NOW + 5 * 86400 },
  },
  "zai": {
    body: { code: 200, success: true, data: { level: "pro", limits: [
      { type: "TOKENS_LIMIT", unit: 3, number: 5, percentage: 25, nextResetTime: (NOW + 3000) * 1000 },
      { type: "TOKENS_LIMIT", unit: 6, number: 1, usage: 1000, currentValue: 300, nextResetTime: (NOW + 4 * 86400) * 1000 },
      { type: "TIME_LIMIT", unit: 5, number: 1, usage: 100, currentValue: 5, percentage: 5 }] } },
    five: { pct: 25, resetsAt: NOW + 3000 }, seven: { pct: 30, resetsAt: NOW + 4 * 86400 },
  },
  "opencode-go": {
    body: { usage: {
      rolling: { status: "ok", percent: 30, resetsAt: isoAt(NOW + 9000) },
      weekly: { status: "rate-limited", percent: 100, resetsAt: isoAt(NOW + 3 * 86400) },
      monthly: { status: "ok", percent: 50, resetsAt: isoAt(NOW + 20 * 86400) } } },
    five: { pct: 30, resetsAt: NOW + 9000 }, seven: { pct: 100, resetsAt: NOW + 3 * 86400 },
  },
};
FIX["zai-coding-cn"] = FIX.zai;

const URLS: Record<string, string> = {
  "openai-codex": "https://chatgpt.com/backend-api/wham/usage",
  "kimi-coding": "https://api.kimi.com/coding/v1/usages",
  "zai": "https://api.z.ai/api/monitor/usage/quota/limit",
  "zai-coding-cn": "https://open.bigmodel.cn/api/monitor/usage/quota/limit",
  "opencode-go": "https://opencode.ai/inference/go/v1/usage",
};

for (const p of Object.keys(FIX)) {
  test(`${p}: fixture parses to five/seven, fixed URL, credentials only in headers`, async () => {
    const h = harness(() => json(FIX[p].body));
    const { ctx, calls } = fakeCtx(p, { token: p === "openai-codex" ? CODEX_TOKEN : TOKEN });
    h.q.refresh(ctx, true);
    await flush();
    assert.equal(h.calls.length, 1);
    const { url, init } = h.calls[0];
    assert.equal(url, URLS[p]);
    assert.ok(!url.includes(TOKEN) && !url.includes(ACCT));
    assert.equal(init.method, "GET");
    assert.equal(init.redirect, "error");
    assert.ok(init.signal instanceof AbortSignal);
    const hd = init.headers as Record<string, string>;
    if (p === "openai-codex") {
      assert.equal(hd.Authorization, `Bearer ${CODEX_TOKEN}`);
      assert.equal(hd["chatgpt-account-id"], ACCT);
    } else if (p.startsWith("zai")) {
      assert.equal(hd.Authorization, TOKEN);   // raw key, no Bearer
    } else {
      assert.equal(hd.Authorization, `Bearer ${TOKEN}`);
    }
    assert.equal(calls[0], ctx.model);   // resolved with getApiKeyAndHeaders(ctx.model)
    const got = h.q.get(p);
    assert.deepEqual(got.five, FIX[p].five);
    assert.deepEqual(got.seven, FIX[p].seven);
    assert.equal(h.updates(), 1);
  });
}

test("openai-codex: weekly-only plan (primary null) fills seven only", async () => {
  const h = harness(() => json({ rate_limit: { primary_window: null,
    secondary_window: { used_percent: 61, limit_window_seconds: 604800, reset_after_seconds: 100 } } }));
  h.q.refresh(fakeCtx("openai-codex", { token: CODEX_TOKEN }).ctx, true);
  await flush();
  assert.deepEqual(h.q.get("openai-codex"), { seven: { pct: 61, resetsAt: NOW + 100 } });
});

test("unsupported providers (github-copilot, anthropic) never fetch and get {}", async () => {
  const h = harness();
  for (const p of ["github-copilot", "anthropic", "__proto__", "constructor"]) {
    h.q.refresh(fakeCtx(p, { baseUrl: "https://api.githubcopilot.com" }).ctx, true);
    await flush();
    assert.deepEqual(h.q.get(p), {});
  }
  assert.equal(h.calls.length, 0);
});

// ── gate ──
const gateCases: [string, () => any][] = [
  ["spoofed model.baseUrl (suffix host)", () => fakeCtx("kimi-coding", { baseUrl: "https://api.kimi.com.evil.example/coding/v1" }).ctx],
  ["spoofed model.baseUrl (userinfo)", () => fakeCtx("kimi-coding", { baseUrl: "https://api.kimi.com@evil.example/coding/v1" }).ctx],
  ["spoofed model.baseUrl (query)", () => fakeCtx("zai", { baseUrl: "https://evil.example/?u=https://api.z.ai" }).ctx],
  ["http scheme", () => fakeCtx("zai", { baseUrl: "http://api.z.ai/api/coding/paas/v4" }).ctx],
  ["malformed baseUrl", () => fakeCtx("opencode-go", { baseUrl: "not a url" }).ctx],
  ["cross-region baseUrl", () => fakeCtx("zai-coding-cn", { baseUrl: BASE.zai }).ctx],
  ["mismatched resolved baseUrl", () => fakeCtx("kimi-coding", { auth: { ok: true, apiKey: TOKEN, baseUrl: "https://proxy.example/coding/v1" } }).ctx],
  ["malformed resolved baseUrl", () => fakeCtx("kimi-coding", { auth: { ok: true, apiKey: TOKEN, baseUrl: "" } }).ctx],
  ["authorization header override", () => fakeCtx("opencode-go", { auth: { ok: true, apiKey: TOKEN, headers: { AUTHORIZATION: "Bearer other" } } }).ctx],
  ["authorization header removal (null)", () => fakeCtx("zai", { auth: { ok: true, apiKey: TOKEN, headers: { authorization: null } } }).ctx],
  ["resolution not ok", () => fakeCtx("kimi-coding", { auth: { ok: false, error: ERRMSG } }).ctx],
  ["no api key", () => fakeCtx("kimi-coding", { auth: { ok: true } }).ctx],
  ["provider mismatch (zai provider, kimi origin)", () => fakeCtx("zai", { baseUrl: BASE["kimi-coding"] }).ctx],
  ["codex token is not a JWT", () => fakeCtx("openai-codex", { token: "a.b" }).ctx],
  ["codex JWT payload not JSON", () => fakeCtx("openai-codex", { token: "x.%%%.y" }).ctx],
  ["codex account id with bad chars", () => fakeCtx("openai-codex", { token: jwt({ "https://api.openai.com/auth": { chatgpt_account_id: "bad id\r\nX: y" } }) }).ctx],
  ["codex account id too long", () => fakeCtx("openai-codex", { token: jwt({ "https://api.openai.com/auth": { chatgpt_account_id: "a".repeat(129) } }) }).ctx],
  ["codex account id missing", () => fakeCtx("openai-codex", { token: jwt({ sub: "x" }) }).ctx],
];
for (const [name, mk] of gateCases) {
  test(`gate: ${name} → no request`, async () => {
    const h = harness(() => json(FIX.zai.body));
    const ctx = mk();
    h.q.refresh(ctx, true);
    await flush();
    assert.equal(h.calls.length, 0);
    assert.deepEqual(h.q.get(ctx.model.provider), {});
    assert.equal(h.q.lastError(ctx.model.provider), "gate");
  });
}

test("gate: mode !== tui and enabled=false → no resolution, no request, get {}", async () => {
  const h = harness(() => json(FIX["kimi-coding"].body));
  const a = fakeCtx("kimi-coding", { mode: "rpc" });
  h.q.refresh(a.ctx, true);
  const b = fakeCtx("kimi-coding");
  h.q.refresh(b.ctx, false);
  await flush();
  assert.equal(h.calls.length, 0);
  assert.equal(a.calls.length + b.calls.length, 0);
  assert.deepEqual(h.q.get("kimi-coding"), {});
});

test("gate: model switched while resolving → no request", async () => {
  const h = harness(() => json(FIX["kimi-coding"].body));
  const { ctx } = fakeCtx("kimi-coding");
  h.q.refresh(ctx, true);
  ctx.model = { provider: "anthropic", id: "x", baseUrl: "https://api.anthropic.com" };
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 0);
});

test("disabling after data clears it", async () => {
  const h = harness(() => json(FIX["kimi-coding"].body));
  const { ctx } = fakeCtx("kimi-coding");
  h.q.refresh(ctx, true);
  await flush();
  assert.ok(h.q.get("kimi-coding").five);
  h.q.refresh(ctx, false);
  assert.deepEqual(h.q.get("kimi-coding"), {});
});

// ── transport ──
test("transport: oversized streamed body is rejected despite a small Content-Length", async () => {
  let pulled = 0, cancelled = false;
  const h = harness(() => new Response(new ReadableStream({
    pull(c) { pulled++; c.enqueue(new Uint8Array(16 * 1024).fill(0x20)); },
    cancel() { cancelled = true; },
  }), { status: 200, headers: { "content-length": "10" } }));
  h.q.refresh(fakeCtx("kimi-coding").ctx, true);
  await flush();
  assert.equal(h.q.lastError("kimi-coding"), "too_large");
  assert.ok(pulled <= 6, `read ${pulled} chunks`);
  assert.ok(cancelled);
  assert.deepEqual(h.q.get("kimi-coding"), {});
});

test("transport: timeout covers the body read", async () => {
  const h = harness((_u, init) => new Response(new ReadableStream({
    start(c) { init.signal!.addEventListener("abort", () => c.error(new Error("aborted"))); c.enqueue(new TextEncoder().encode("{")); },
  })), 30);
  h.q.refresh(fakeCtx("kimi-coding").ctx, true);
  await new Promise((r) => setTimeout(r, 80));
  await flush();
  assert.equal(h.q.lastError("kimi-coding"), "timeout");
});

test("transport: network error / redirect refusal maps to a fixed code", async () => {
  const h = harness(() => { throw new TypeError(`fetch failed: redirect ${ERRMSG} ${TOKEN}`); });
  h.q.refresh(fakeCtx("zai").ctx, true);
  await flush();
  assert.equal(h.q.lastError("zai"), "network");
});

test("http 4xx/5xx and bad JSON map to fixed codes and clear stale data", async () => {
  let res: () => Response = () => json(FIX["opencode-go"].body);
  const h = harness(() => res());
  const { ctx } = fakeCtx("opencode-go");
  h.q.refresh(ctx, true);
  await flush();
  assert.ok(h.q.get("opencode-go").five);
  for (const [r, code] of [[() => json({}, 503), "http_5xx"], [() => json({}, 401), "http_4xx"], [() => new Response("{not json"), "parse"]] as const) {
    res = r;
    h.advance(61_000);
    h.q.refresh(ctx, true);
    await flush();
    assert.equal(h.q.lastError("opencode-go"), code);
    assert.deepEqual(h.q.get("opencode-go"), {});
  }
});

// ── numbers ──
test("numbers: strings, negative pct and implausible resets are dropped; overage clamps to 100", async () => {
  const h = harness(() => json({ rate_limit: {
    primary_window: { used_percent: "42", limit_window_seconds: 18000, reset_at: NOW + 60 },
    secondary_window: { used_percent: 150, limit_window_seconds: 604800, reset_at: NOW + 60 } } }));
  h.q.refresh(fakeCtx("openai-codex", { token: CODEX_TOKEN }).ctx, true);
  await flush();
  assert.deepEqual(h.q.get("openai-codex"), { seven: { pct: 100, resetsAt: NOW + 60 } });   // "42" (a string) dropped

  const hn = harness(() => json({ rate_limit: {
    primary_window: { used_percent: -1, limit_window_seconds: 18000, reset_at: NOW + 60 } } }));
  hn.q.refresh(fakeCtx("openai-codex", { token: CODEX_TOKEN }).ctx, true);
  await flush();
  assert.deepEqual(hn.q.get("openai-codex"), {});

  const h2 = harness(() => json({ data: { limits: [
    { type: "TOKENS_LIMIT", unit: 3, number: 5, percentage: 10, nextResetTime: (NOW + 50 * 86400) * 1000 },
    { type: "TOKENS_LIMIT", unit: 6, number: 1, percentage: 20, nextResetTime: 1_000_000_000_000 }] } }));
  h2.q.refresh(fakeCtx("zai").ctx, true);
  await flush();
  assert.deepEqual(h2.q.get("zai"), { five: { pct: 10 }, seven: { pct: 20 } });

  const h3 = harness(() => json({ usage: { limit: "1e2", used: "13" },
    limits: [{ window: { duration: 5, timeUnit: "TIME_UNIT_HOUR" }, detail: { limit: 100, used: -1 } }] }));
  h3.q.refresh(fakeCtx("kimi-coding").ctx, true);
  await flush();
  assert.deepEqual(JSON.parse(JSON.stringify(h3.q.get("kimi-coding"))), {});
});

// ── leakage ──
test("leakage: token, account id and provider text never reach get(), errors or logs", async () => {
  const logged: string[] = [];
  const orig = { log: console.log, warn: console.warn, error: console.error, info: console.info, debug: console.debug };
  for (const k of Object.keys(orig) as (keyof typeof orig)[]) (console as any)[k] = (...a: unknown[]) => logged.push(a.map(String).join(" "));
  try {
    const sentinels = [TOKEN, ACCT, ERRMSG];
    const outputs: unknown[] = [];
    const bodies = [
      () => json({ error: { message: `${ERRMSG} ${TOKEN}` }, msg: ERRMSG }, 403),
      () => json({ error: { message: ERRMSG } }, 500),
      () => json({ plan_type: ERRMSG, rate_limit: { primary_window: { used_percent: 5, limit_window_seconds: 18000, reset_at: NOW + 5, note: ERRMSG } } }),
      () => new Response(`${ERRMSG} ${TOKEN}`),
      () => { throw new Error(`${ERRMSG} ${TOKEN} ${ACCT}`); },
    ];
    for (const b of bodies) {
      const h = harness(b);
      h.q.refresh(fakeCtx("openai-codex", { token: CODEX_TOKEN }).ctx, true);
      await flush();
      assert.equal(h.calls.length, 1);
      outputs.push(h.q.get("openai-codex"), h.q.lastError("openai-codex"));
    }
    const h = harness();
    h.q.refresh(fakeCtx("kimi-coding", { auth: { ok: false, error: `${ERRMSG} ${TOKEN}` } }).ctx, true);
    await flush();
    outputs.push(h.q.get("kimi-coding"), h.q.lastError("kimi-coding"));
    const all = JSON.stringify(outputs) + logged.join("\n");
    for (const s of sentinels) assert.ok(!all.includes(s), `leaked ${s}`);
    assert.deepEqual(outputs[4], { five: { pct: 5, resetsAt: NOW + 5 } });
  } finally {
    Object.assign(console, orig);
  }
});

// ── staleness / concurrency ──
test("staleness: result dropped after a model switch mid-flight", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  const h = harness(async (url) => {
    if (url === URLS["kimi-coding"]) { await gate; return json(FIX["kimi-coding"].body); }
    return json(FIX.zai.body);
  });
  const { ctx } = fakeCtx("kimi-coding");
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 1);
  ctx.model = { provider: "zai", id: "glm", baseUrl: BASE.zai };
  h.q.refresh(ctx, true);
  await flush();
  release();
  await flush();
  assert.deepEqual(h.q.get("kimi-coding"), {});
  assert.deepEqual(h.q.get("zai").five, FIX.zai.five);
  // The dropped kimi request was sent: switching back inside the minute must not send another.
  ctx.model = { provider: "kimi-coding", id: "m", baseUrl: BASE["kimi-coding"] };
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.filter((c) => c.url === URLS["kimi-coding"]).length, 1);
});

test("a custom-endpoint model of a cached provider drops the official numbers inside the throttle", async () => {
  const h = harness(() => json(FIX.zai.body));
  const { ctx } = fakeCtx("zai");
  h.q.refresh(ctx, true);
  await flush();
  assert.deepEqual(h.q.get("zai").five, FIX.zai.five);
  ctx.model = { provider: "zai", id: "glm", baseUrl: "https://proxy.example/v4" };
  h.q.refresh(ctx, true);
  await flush();
  assert.deepEqual(h.q.get("zai"), {});
  assert.equal(h.calls.length, 1);
});

test("staleness: a different token hides the previous account's data at once", async () => {
  let release!: () => void;
  const hold = new Promise<void>((r) => { release = r; });
  let n = 0;
  const h = harness(async () => { if (n++ > 0) await hold; return json(FIX["kimi-coding"].body); });
  h.q.refresh(fakeCtx("kimi-coding").ctx, true);
  await flush();
  assert.ok(h.q.get("kimi-coding").five);
  h.advance(61_000);
  h.q.refresh(fakeCtx("kimi-coding", { token: "tok-other-account" }).ctx, true);
  await flush();
  assert.equal(h.calls.length, 2);
  assert.deepEqual(h.q.get("kimi-coding"), {});   // old account's numbers hidden while the new fetch is in flight
  release();
  await flush();
  assert.ok(h.q.get("kimi-coding").five);
});

test("concurrency: one in-flight request per provider; dispose aborts it", async () => {
  let signal: AbortSignal | undefined;
  const h = harness((_u, init) => new Promise((_r, rej) => { signal = init.signal!; signal.addEventListener("abort", () => rej(new Error("aborted"))); }));
  const { ctx } = fakeCtx("kimi-coding");
  h.q.refresh(ctx, true);
  h.advance(120_000);
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 1);
  h.q.dispose();
  assert.ok(signal?.aborted);
  await flush();
  assert.equal(h.updates(), 0);
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 1);
  assert.deepEqual(h.q.get("kimi-coding"), {});
});

// ── cadence ──
test("throttle: second refresh within 60 s does not fetch; after 60 s it does", async () => {
  const h = harness(() => json(FIX["kimi-coding"].body));
  const { ctx } = fakeCtx("kimi-coding");
  h.q.refresh(ctx, true);
  await flush();
  h.advance(59_000);
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 1);
  h.advance(2_000);
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 2);
});

test("backoff: a failure blocks retries for 30 s past the 60 s floor", async () => {
  const h = harness(() => json({}, 500));
  const { ctx } = fakeCtx("kimi-coding");
  h.q.refresh(ctx, true);
  await flush();
  h.advance(29_000);
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 1);
  h.advance(32_000);
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 2);
});

test("refresh never throws, even with a hostile ctx", () => {
  const h = harness();
  const bad: any = { get mode() { throw new Error(TOKEN); } };
  assert.doesNotThrow(() => h.q.refresh(bad, true));
});

test("a window whose reset has passed is hidden until the next fetch", async () => {
  const h = harness(() => json({ rate_limit: {
    primary_window: { used_percent: 95, limit_window_seconds: 18000, reset_at: NOW + 60 },
    secondary_window: { used_percent: 30, limit_window_seconds: 604800, reset_at: NOW + 86400 } } }));
  h.q.refresh(fakeCtx("openai-codex", { token: CODEX_TOKEN }).ctx, true);
  await flush();
  assert.equal(h.q.get("openai-codex").five?.pct, 95);
  h.advance(61_000);
  assert.deepEqual(h.q.get("openai-codex"), { seven: { pct: 30, resetsAt: NOW + 86400 } });
});

// ── google-ai-ultra: the token arrives as pi's own Authorization header ──
const ULTRA_URL = "https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota";
const ultra = (headers: Record<string, string | null>, extra: object = {}) =>
  fakeCtx("google-ai-ultra", { auth: { ok: true, headers, ...extra } as any }).ctx;

test("google-ai-ultra: account meter -> monthly window in the 7d slot, Bearer from pi's header", async () => {
  const h = harness(() => json({ remainingPercentage: 64, resetTime: isoAt(NOW + 10 * 86400),
    modelUsages: [{ modelId: "gemini-4-neon", usedPercentage: 93.7 }] }));
  h.q.refresh(ultra({ Authorization: `Bearer ${TOKEN}` }), true);
  await flush();
  assert.equal(h.calls.length, 1);
  assert.equal(h.calls[0].url, ULTRA_URL);
  assert.equal((h.calls[0].init.headers as Record<string, string>).Authorization, `Bearer ${TOKEN}`);
  assert.equal(h.calls[0].init.redirect, "error");
  assert.deepEqual(h.q.get("google-ai-ultra"), { seven: { pct: 36, resetsAt: NOW + 10 * 86400, label: "mo" } });
});

test("google-ai-ultra: proto3 zero, empty answer and bad numbers", async () => {
  const cases: [unknown, unknown][] = [
    [{ resetTime: isoAt(NOW + 86400) }, { seven: { pct: 100, resetsAt: NOW + 86400, label: "mo" } }],   // 0% left, field omitted
    [{}, {}],                                                                                          // no data, not "used up"
    [{ resetTime: "1970-01-01T00:00:00Z" }, {}],                                                      // implausible reset: no inferred zero
    [{ resetTime: isoAt(NOW + 90 * 86400) }, {}],                                                     // too far out, same
    [{ resetTime: "2026-12-31T25:00:00Z" }, {}],                                                      // impossible hour
    [{ remainingPercentage: 25, resetTime: "1970-01-01T00:00:00Z" }, {}],                             // explicit value, bad reset
    [{ remainingPercentage: 25, resetTime: "2026-12-31T00:00:00+08:00" }, { seven: { pct: 75, resetsAt: Date.UTC(2026, 11, 30, 16) / 1000, label: "mo" } }],
    [{ remainingPercentage: 150, resetTime: isoAt(NOW + 86400) }, {}],
    [{ remainingPercentage: "40", resetTime: isoAt(NOW + 86400) }, {}],                               // no string coercion
    [{ remainingPercentage: 100 }, { seven: { pct: 0, label: "mo" } }],
  ];
  for (const [body, want] of cases) {
    const h = harness(() => json(body));
    h.q.refresh(ultra({ Authorization: `Bearer ${TOKEN}` }), true);
    await flush();
    assert.deepEqual(JSON.parse(JSON.stringify(h.q.get("google-ai-ultra"))), want, JSON.stringify(body));
  }
});

test("google-ai-ultra: header token only as the single plain Bearer, never beside an apiKey", async () => {
  const refused: [string, () => any][] = [
    ["Basic scheme", () => ultra({ Authorization: "Basic abc" })],
    ["two authorization headers", () => ultra({ Authorization: `Bearer ${TOKEN}`, authorization: `Bearer ${TOKEN}` })],
    ["header injection", () => ultra({ Authorization: `Bearer ${TOKEN}\r\nX: y` })],
    ["a space inside", () => ultra({ Authorization: `Bearer a b` })],
    ["header removed (null)", () => ultra({ Authorization: null })],
    ["apiKey beside the header", () => ultra({ Authorization: `Bearer ${TOKEN}` }, { apiKey: TOKEN })],
    ["no credential", () => ultra({})],
    ["custom base URL", () => { const c = ultra({ Authorization: `Bearer ${TOKEN}` }); c.model.baseUrl = "https://proxy.example/v1beta"; return c; }],
  ];
  for (const [name, mk] of refused) {
    const h = harness(() => json({ remainingPercentage: 50 }));
    h.q.refresh(mk(), true);
    await flush();
    assert.equal(h.calls.length, 0, name);
    assert.deepEqual(h.q.get("google-ai-ultra"), {}, name);
  }
  // Every other provider still treats an Authorization header as an override.
  const h = harness(() => json(FIX["kimi-coding"].body));
  h.q.refresh(fakeCtx("kimi-coding", { auth: { ok: true, headers: { Authorization: `Bearer ${TOKEN}` } } }).ctx, true);
  await flush();
  assert.equal(h.calls.length, 0);
});

test("an impossible calendar date is rejected, not rolled over (2027-02-30 is not March 2)", async () => {
  const h = harness(() => json({ remainingPercentage: 25, resetTime: "2027-02-30T00:00:00Z" }));
  h.advance(60 * 86400 * 1000);   // 2027-02-15: a rolled-over March 2 would be a plausible, future reset
  h.q.refresh(ultra({ Authorization: `Bearer ${TOKEN}` }), true);
  await flush();
  assert.equal(h.calls.length, 1);
  assert.deepEqual(h.q.get("google-ai-ultra"), {});
});

// ── bazaarlink: prepaid credit, not a window ──
test("bazaarlink: total_credits is the balance (usage is lifetime spend), Bearer key, fixed URL", async () => {
  const h = harness(() => json({ data: { total_credits: 100, total_usage: 12.34 } }));
  const { ctx } = fakeCtx("bazaarlink");
  h.q.refresh(ctx, true);
  await flush();
  assert.equal(h.calls.length, 1);
  assert.equal(h.calls[0].url, "https://api.bazaarlink.ai/v1/credits");
  assert.equal((h.calls[0].init.headers as Record<string, string>).Authorization, `Bearer ${TOKEN}`);
  assert.equal(h.q.get("bazaarlink").balance, 100);
  h.advance(10 * 86400 * 1000);   // a balance has no reset: get() keeps it
  assert.equal(h.q.get("bazaarlink").balance, 100);
});

test("bazaarlink: an overdrawn account shows a negative balance", async () => {
  const h = harness(() => json({ data: { total_credits: -1.2, total_usage: 80 } }));
  h.q.refresh(fakeCtx("bazaarlink").ctx, true);
  await flush();
  assert.equal(h.q.get("bazaarlink").balance, -1.2);
});

test("bazaarlink: malformed answers and foreign origins give nothing", async () => {
  for (const body of [{}, { data: {} }, { data: { total_credits: "100", total_usage: 1 } }, { data: { total_usage: 1 } }, { data: { total_credits: 2e9, total_usage: 0 } }, { data: { total_credits: -2e9 } }]) {
    const h = harness(() => json(body));
    h.q.refresh(fakeCtx("bazaarlink").ctx, true);
    await flush();
    assert.equal(h.q.get("bazaarlink").balance, undefined, JSON.stringify(body));
  }
  const h = harness(() => json({ data: { total_credits: 100, total_usage: 0 } }));
  h.q.refresh(fakeCtx("bazaarlink", { baseUrl: "https://bazaarlink.example/v1" }).ctx, true);
  await flush();
  assert.equal(h.calls.length, 0);
});
