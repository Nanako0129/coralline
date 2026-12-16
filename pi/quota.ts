// coralline for pi — per-provider subscription quota (5 h / 7 d windows) for the footer.
//
// Trust boundary: the active model's credential leaves this process only when
//   - the provider has an adapter below (everything else, incl. github-copilot, gets {}),
//   - the model's baseUrl origin is that provider's official origin,
//   - pi's resolved auth (getApiKeyAndHeaders) is ok, its baseUrl (if any) has the same
//     origin, and its headers carry no Authorization override (except an adapter that
//     opts in with bearerFromHeaders: there the single plain Bearer header IS the token),
// and then only in headers, to one fixed GET URL on that origin, redirects refused.
// Only numbers leave this module: no provider strings, plan names, ids or error text.

import { createHash } from "node:crypto";
import type { ExtensionContext } from "@earendil-works/pi-coding-agent";
import type { Window } from "./render.ts";

// balance: prepaid credit left in USD, for API-key providers that report one.
type Windows = { five?: Window; seven?: Window; balance?: number };
type Code = "gate" | "network" | "http_4xx" | "http_5xx" | "timeout" | "too_large" | "parse";
type Obj = Record<string, unknown>;
interface Adapter {
  origin: string;
  url: string;
  headers(token: string): Record<string, string> | undefined;   // undefined = refuse (gate)
  parse(body: unknown, now: number): Windows;                      // now: epoch seconds
  // pi hands this provider's credential over as the request's own Authorization header
  // (no apiKey). Only then is that header the token rather than an override.
  bearerFromHeaders?: true;
}

const MIN_INTERVAL_MS = 60_000;     // at most one fetch per provider per minute
const BACKOFF_MS = 30_000;          // after any failure
const TIMEOUT_MS = 10_000;          // covers headers and body
const MAX_BODY = 64 * 1024;         // counted on the stream, Content-Length is not trusted
const H5 = 5 * 3600, D7 = 7 * 86400;
const MIN_RESET = 1_577_836_800;    // 2020-01-01: anything earlier is garbage
const MAX_RESET_AHEAD = 40 * 86400;

// ── strict readers: no string coercion except where a field is documented as a numeric string ──
const obj = (v: unknown): Obj | undefined => (v && typeof v === "object" && !Array.isArray(v) ? v as Obj : undefined);
const num = (v: unknown): number | undefined => (typeof v === "number" && Number.isFinite(v) ? v : undefined);
// Kimi documents counters as numeric strings ("100"); accept those and plain non-negative integers only.
const count = (v: unknown): number | undefined =>
  typeof v === "string" ? (/^\d{1,15}$/.test(v) ? Number(v) : undefined)
  : Number.isSafeInteger(v) && (v as number) >= 0 ? v as number : undefined;
const ISO = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$/;
// Date.parse rolls an impossible date over (2026-02-30 becomes March 2): check the
// calendar first, so a malformed timestamp is rejected rather than moved.
const iso = (v: unknown): number | undefined => {
  const m = typeof v === "string" ? ISO.exec(v) : null;
  if (!m) return;
  const [y, mo, d, h, mi, s] = m.slice(1, 7).map(Number);
  if (mo < 1 || mo > 12 || d < 1 || d > new Date(Date.UTC(y, mo, 0)).getUTCDate() || h > 23 || mi > 59 || s > 59) return;
  return num(Date.parse(v as string) / 1000);
};
const ratio = (used: number, cap: number) => Math.min(100, Math.max(0, (used / cap) * 100));

function win(pct: number | undefined, reset: number | undefined, now: number): Window | undefined {
  if (pct === undefined || !(pct >= 0)) return;
  const w: Window = { pct: Math.min(100, pct) };   // an overage reads as a full bar, not a vanished one
  if (reset !== undefined && reset >= MIN_RESET && reset <= now + MAX_RESET_AHEAD) w.resetsAt = Math.floor(reset);
  return w;
}

function originOf(u: unknown): string | undefined {
  if (typeof u !== "string") return;
  try { return new URL(u).origin; } catch { return; }
}

// ── adapters ──
// Field names pinned from openai/codex codex-backend-openapi-models (RateLimitWindowSnapshot) and
// @narumitw/pi-usage@0.66.0 src/providers/{codex,kimi-coding,zai,opencode-zen}.ts.

const bearer = (token: string) => ({ Authorization: `Bearer ${token}`, Accept: "application/json" });

// pi's own codex transport (openai-codex-responses extractAccountId) reads the account id from
// the access token's JWT payload at ["https://api.openai.com/auth"].chatgpt_account_id.
function codexAccountId(token: string): string | undefined {
  const parts = token.split(".");
  if (parts.length !== 3) return;
  try {
    const id = obj(obj(JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8")))?.["https://api.openai.com/auth"])?.chatgpt_account_id;
    return typeof id === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(id) ? id : undefined;
  } catch { return; }
}

function kimiRow(v: unknown, now: number): Window | undefined {
  const o = obj(v);
  const limit = count(o?.limit);
  if (!o || !limit) return;
  const used = count(o.used), rem = count(o.remaining);
  if ((o.used !== undefined && used === undefined) || (o.remaining !== undefined && rem === undefined)) return;
  // Untouched rows omit both counters; some report only `remaining` (pi-usage, observed live).
  return win(ratio(used ?? (rem === undefined ? 0 : limit - rem), limit), iso(o.resetTime), now);
}

const KIMI_UNIT = new Map([["TIME_UNIT_MINUTE", 1], ["TIME_UNIT_HOUR", 60], ["TIME_UNIT_DAY", 1440], ["TIME_UNIT_WEEK", 10080]]);

function zaiParse(b: unknown, now: number): Windows {
  const out: Windows = {};
  const limits = obj(obj(b)?.data)?.limits;
  for (const v of Array.isArray(limits) ? limits : []) {
    const o = obj(v);
    // ponytail: TIME_LIMIT (monthly MCP allowance) and any other type are dropped.
    if (!o || (o.type !== "TOKENS_LIMIT" && o.type !== "CREDIT_LIMIT")) continue;
    // (unit, number): unit 3 counts hours, unit 6 counts weeks; number defaults to 5 h / 1 w.
    const hours = o.unit === 3 ? (num(o.number) ?? 5) : o.unit === 6 ? (num(o.number) ?? 1) * 168 : undefined;
    const reset = num(o.nextResetTime);   // epoch ms
    const r = reset === undefined ? undefined : reset / 1000;
    if (hours === 5 && !out.five) out.five = win(num(o.percentage), r, now);
    else if (hours === 168 && !out.seven) {
      const used = num(o.currentValue), cap = num(o.usage);
      out.seven = win(used !== undefined && cap !== undefined && cap > 0 && used >= 0 ? ratio(used, cap) : num(o.percentage), r, now);
    }
  }
  return out;
}

const zai = (origin: string): Adapter => ({
  origin,
  url: `${origin}/api/monitor/usage/quota/limit`,
  headers: (token) => ({ Authorization: token, Accept: "application/json" }),   // raw key, no Bearer
  parse: zaiParse,
});

const ADAPTERS = new Map<string, Adapter>([
  ["openai-codex", {
    origin: "https://chatgpt.com",
    url: "https://chatgpt.com/backend-api/wham/usage",
    headers(token) {
      const id = codexAccountId(token);
      return id ? { ...bearer(token), "chatgpt-account-id": id } : undefined;
    },
    parse(b, now) {
      const out: Windows = {};
      const rl = obj(obj(b)?.rate_limit);
      for (const v of [rl?.primary_window, rl?.secondary_window]) {   // primary is null on weekly-only plans
        const o = obj(v);
        if (!o) continue;
        const secs = num(o.limit_window_seconds);
        // ponytail: windows of any other length, and additional_rate_limits model buckets, are dropped.
        const slot = secs === H5 ? "five" : secs === D7 ? "seven" : undefined;
        const after = num(o.reset_after_seconds);
        const reset = num(o.reset_at) ?? (after === undefined ? undefined : now + after);   // epoch s
        if (slot && !out[slot]) out[slot] = win(num(o.used_percent), reset, now);
      }
      return out;
    },
  }],
  ["kimi-coding", {
    origin: "https://api.kimi.com",
    url: "https://api.kimi.com/coding/v1/usages",
    headers: bearer,
    parse(b, now) {
      const o = obj(b);
      const five = (Array.isArray(o?.limits) ? o.limits : []).filter((l) => {
        const w = obj(obj(l)?.window);
        const d = count(w?.duration), u = KIMI_UNIT.get(w?.timeUnit as string);
        return d !== undefined && u !== undefined && d * u === 300;
      });
      // ponytail: other limits[] windows and the usages{limit_*} ratio map (monthly plans) are dropped.
      return {
        five: five.length === 1 ? kimiRow(obj(five[0])?.detail, now) : undefined,   // duplicates are ambiguous: drop
        seven: kimiRow(o?.usage, now),   // top-level usage is the weekly summary
      };
    },
  }],
  ["zai", zai("https://api.z.ai")],
  ["zai-coding-cn", zai("https://open.bigmodel.cn")],
  // Google AI Ultra plan (pi's toAuth: the access token as a plain Bearer header, no DPoP
  // on model calls). Undocumented account-level meter, reported working on the same
  // generative-language.peruserquota scope; the per-model form answers {}. One monthly
  // pool shared by every model: it rides in the 7d slot labelled "mo".
  // { remainingPercentage: 0..100, resetTime: RFC 3339, modelUsages: [...] }
  ["google-ai-ultra", {
    origin: "https://generativelanguage.googleapis.com",
    url: "https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota",
    headers: bearer,
    bearerFromHeaders: true,
    parse(b, now) {
      const o = obj(b);
      const reset = iso(o?.resetTime);
      // proto3 drops a zero: a reset with no percentage means 0% left; {} means no data.
      // Only a reset win() would keep (2020 .. now + 40 d) can stand in for that zero.
      const validReset = reset !== undefined && reset >= MIN_RESET && reset <= now + MAX_RESET_AHEAD;
      // A resetTime that is present but not plausible discredits the whole answer: no window.
      if (o?.resetTime !== undefined && !validReset) return {};
      const rem = num(o?.remainingPercentage) ?? (validReset && o?.remainingPercentage === undefined ? 0 : undefined);
      // ponytail: modelUsages is each model's share of what was used, not its own quota: not shown.
      const w = rem === undefined || !(rem >= 0 && rem <= 100) ? undefined : win(100 - rem, reset, now);
      return w ? { seven: { ...w, label: "mo" } } : {};
    },
  }],
  // BazaarLink (an OpenRouter-style gateway a user extension registers as "bazaarlink"):
  // documented at https://bazaarlink.ai/en/docs/api ("Credits"), Bearer sk-bl- key,
  // { data: { total_credits, total_usage } } in USD. The reference page (account/get-credits)
  // defines total_credits as "the current available balance" and total_usage as lifetime
  // spend, so the balance is total_credits alone (credits - usage showed -$66.28 for $12.36).
  // A negative balance (overdraft) is shown, not hidden.
  ["bazaarlink", {
    origin: "https://api.bazaarlink.ai",
    url: "https://api.bazaarlink.ai/v1/credits",
    headers: bearer,
    parse(b) {
      const d = obj(obj(b)?.data);
      const credits = num(d?.total_credits);
      if (credits === undefined || Math.abs(credits) > 1e9) return {};
      return { balance: credits };
    },
  }],
  // Documented at https://opencode.ai/docs/go/ ("Usage"), unlike the other endpoints here.
  ["opencode-go", {
    origin: "https://opencode.ai",
    url: "https://opencode.ai/inference/go/v1/usage",
    headers: bearer,
    parse(b, now) {
      const u = obj(obj(b)?.usage);
      const meter = (v: unknown) => {
        const o = obj(v);
        return o && (o.status === "ok" || o.status === "rate-limited") ? win(num(o.percent), iso(o.resetsAt), now) : undefined;
      };
      // ponytail: the monthly meter is dropped (the bar has 5 h / 7 d slots only).
      return { five: meter(u?.rolling), seven: meter(u?.weekly) };   // rolling = the 5-hour limit
    },
  }],
]);

async function readCapped(res: Response, ctrl: AbortController): Promise<string | undefined> {
  const reader = res.body?.getReader();
  if (!reader) return "";
  const chunks: Uint8Array[] = [];
  let n = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    n += value.byteLength;
    if (n > MAX_BODY) {
      ctrl.abort();
      reader.cancel().catch(() => {});
      return;
    }
    chunks.push(value);
  }
  return new TextDecoder().decode(Buffer.concat(chunks));
}

export interface QuotaOptions { fetch?: typeof fetch; now?: () => number; timeoutMs?: number }

export function createQuota(onUpdate: () => void, opts: QuotaOptions = {}) {
  const doFetch = opts.fetch ?? ((u: string, i: RequestInit) => fetch(u, i));
  const clock = opts.now ?? Date.now;
  const timeoutMs = opts.timeoutMs ?? TIMEOUT_MS;
  const cache = new Map<string, { fp: string; w: Windows }>();   // in memory only, never on disk
  const fpNow = new Map<string, string>();     // sha256 of the token last resolved per provider
  const next = new Map<string, number>();      // earliest next fetch, epoch ms
  const inflight = new Map<string, AbortController>();
  const errors = new Map<string, Code>();
  let enabled = false, disposed = false;
  let active: string | undefined;

  function fail(p: string, code: Code) {
    if (disposed) return;
    errors.set(p, code);
    next.set(p, Math.max(next.get(p) ?? 0, clock() + BACKOFF_MS));
    if (cache.delete(p)) onUpdate();
  }

  function stopAll() {
    for (const c of inflight.values()) c.abort();
    inflight.clear();
  }

  async function run(ctx: ExtensionContext, p: string, a: Adapter, ctrl: AbortController) {
    const model = ctx.model!;
    const current = () => !ctrl.signal.aborted && active === p && ctx.model?.provider === p && ctx.model?.baseUrl === model.baseUrl;
    if (originOf(model.baseUrl) !== a.origin) return fail(p, "gate");
    let auth: Awaited<ReturnType<ExtensionContext["modelRegistry"]["getApiKeyAndHeaders"]>>;
    try { auth = await ctx.modelRegistry.getApiKeyAndHeaders(model); } catch { return fail(p, "gate"); }
    if (!current()) { next.delete(p); return; }   // model changed while resolving: nothing was sent
    const authz = Object.entries(auth.ok ? auth.headers ?? {} : {}).filter(([k]) => k.toLowerCase() === "authorization");
    // An Authorization header is an override for every provider except one whose token
    // arrives that way: then it must be the only such header, a plain Bearer token, and
    // no apiKey besides.
    const fromHeader = a.bearerFromHeaders && auth.ok && auth.apiKey === undefined && authz.length === 1
      && typeof authz[0][1] === "string" ? /^Bearer ([A-Za-z0-9._~+/-]+=*)$/.exec(authz[0][1])?.[1] : undefined;
    const token = auth.ok ? (fromHeader ?? auth.apiKey) : undefined;
    if (!auth.ok || typeof token !== "string" || !token
      || (auth.baseUrl !== undefined && originOf(auth.baseUrl) !== a.origin)
      || (authz.length > 0 && fromHeader === undefined)) return fail(p, "gate");
    const headers = a.headers(token);
    if (!headers) return fail(p, "gate");
    const fp = createHash("sha256").update(token).digest("hex");
    fpNow.set(p, fp);

    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; ctrl.abort(); }, timeoutMs);
    let text: string | undefined;
    try {
      const res = await doFetch(a.url, { method: "GET", headers, redirect: "error", signal: ctrl.signal });
      if (!res.ok) {
        res.body?.cancel().catch(() => {});
        return fail(p, res.status >= 500 ? "http_5xx" : "http_4xx");
      }
      text = await readCapped(res, ctrl);
      if (text === undefined) return fail(p, "too_large");
    } catch {
      if (timedOut) return fail(p, "timeout");
      if (ctrl.signal.aborted) return;   // disposed or disabled
      return fail(p, "network");
    } finally {
      clearTimeout(timer);
    }
    const w: Windows = {};
    try {
      const r = a.parse(JSON.parse(text), clock() / 1000);
      if (r.five) w.five = r.five;
      if (r.seven) w.seven = r.seven;
      if (r.balance !== undefined) w.balance = r.balance;
    } catch { return fail(p, "parse"); }
    if (!current() || fpNow.get(p) !== fp) return;   // stale: model/account changed in flight (the request was sent: keep the cooldown)
    cache.set(p, { fp, w });
    errors.delete(p);
    onUpdate();
  }

  return {
    // Fire-and-forget; never throws.
    refresh(ctx: ExtensionContext, on: boolean): void {
      try {
        if (disposed) return;
        enabled = on && ctx.mode === "tui";
        if (!enabled) {
          stopAll();
          if (cache.size) { cache.clear(); onUpdate(); }
          return;
        }
        const p = ctx.model?.provider;
        active = p;
        const a = p === undefined ? undefined : ADAPTERS.get(p);
        if (p === undefined || !a) return;
        // A model of this provider on a custom endpoint must not inherit the official
        // account's numbers, even inside the throttle window.
        if (originOf(ctx.model?.baseUrl) !== a.origin) {
          errors.set(p, "gate");
          if (cache.delete(p)) onUpdate();
          return;
        }
        if (inflight.has(p) || clock() < (next.get(p) ?? 0)) return;
        next.set(p, clock() + MIN_INTERVAL_MS);
        const ctrl = new AbortController();
        inflight.set(p, ctrl);
        run(ctx, p, a, ctrl)
          .catch(() => fail(p, "parse"))
          .finally(() => { if (inflight.get(p) === ctrl) inflight.delete(p); });
      } catch { /* never throw into pi's event loop */ }
    },
    // Pure in-memory read, called every frame.
    get(provider: string | undefined): Windows {
      if (!enabled || provider === undefined) return {};
      const e = cache.get(provider);
      if (!e || e.fp !== fpNow.get(provider)) return {};
      // A window whose reset has passed is no longer this percentage; hide it until the next fetch.
      const t = clock() / 1000, live = (w?: Window) => (w && !(w.resetsAt !== undefined && w.resetsAt <= t) ? w : undefined);
      const out: Windows = {}, five = live(e.w.five), seven = live(e.w.seven);
      if (five) out.five = five;
      if (seven) out.seven = seven;
      if (e.w.balance !== undefined) out.balance = e.w.balance;
      return out;
    },
    // Fixed failure code for diagnostics/tests; never carries provider text.
    lastError(provider: string): Code | undefined {
      return errors.get(provider);
    },
    dispose(): void {
      disposed = true;
      enabled = false;
      stopAll();
      cache.clear();
      fpNow.clear();
    },
  };
}
