// coralline for pi — pure renderer: (config, state) → footer lines.
// A TypeScript port of statusline.sh's segments and row assembly. Each seg_*
// keeps the bash text byte-for-byte so a theme looks the same in both hosts.
// No I/O here: index.ts gathers State in event handlers, render() only reads it.

import type { Conf } from "./config.ts";

// resetsAt: epoch seconds. label replaces the pill's "5h"/"7d" when the provider's window
// is another length (Google AI Ultra's monthly allowance rides in the 7d slot as "mo").
export interface Window { pct: number; resetsAt?: number; label?: string }

export interface State {
  now: number;                 // epoch seconds
  width: number;               // terminal columns (0 = unknown)
  home: string;
  cwd: string;
  git?: { branch: string; marks: string; ab: string; root?: string };
  model?: string;
  effort?: string;
  ctxPct?: number | null;      // null = unknown (e.g. right after compaction)
  tok?: { input: number; output: number; cacheRead: number; cacheWrite: number };
  cost?: number;
  durationMs?: number;
  node?: string;
  python?: string;
  five?: Window;
  seven?: Window;
  cacheHit?: number;           // session prompt-cache hit ratio, 0..100
  cacheExp?: number;           // epoch seconds the cache expires; undefined = lifetime unknown
  toks?: number;               // decode rate, tok/s, of the last response that could be timed
  toksFloor?: boolean;         // no measured rate held: toks is a whole-request lower bound (≥)
  ttft?: number;               // ms from the request leaving to its first streamed token
  balance?: number;            // API credit left in USD (pi quota adapters that report one)
  subagents?: number;          // subagents running now (pi-subagents' fleet)
}

// One subagent row's data, in statusline.sh's panel-task terms.
export interface SubTask {
  name?: string;               // agent
  role?: string;
  label?: string;              // what it was asked to do
  status?: string;             // running | completed | failed | other
  model?: string;              // display name
  effort?: string;
  tok?: number;                // tokens in its context window now
  cws?: number;                // that window's size (0/undefined = unknown: bare count)
  startMs?: number;            // epoch ms it started
}

const R = "\x1b[0m", BOLD = "\x1b[1m", NORM = "\x1b[22m";

// statusline.sh fg()/bg(): "R,G,B" truecolor, a bare number is a 256 index,
// empty inherits. Anything else is dropped rather than written into an escape.
function color(spec: string, layer: 38 | 48): string {
  if (/^\d{1,3},\d{1,3},\d{1,3}$/.test(spec)) return `\x1b[${layer};2;${spec.replace(/,/g, ";")}m`;
  if (/^\d{1,3}$/.test(spec)) return `\x1b[${layer};5;${spec}m`;
  return "";
}
export const fg = (s: string) => color(s, 38);
export const bg = (s: string) => color(s, 48);

// Strip C0/C1/DEL so a directory or model name cannot smuggle escapes into the footer.
export const clean = (s: string) => s.replace(/[\x00-\x1f\x7f-\x9f]/g, "");

// printf '%.0f': round half to even, as the bash segments do.
export function round0(x: number): number {
  const f = Math.floor(x), d = x - f;
  return d > 0.5 ? f + 1 : d < 0.5 ? f : f % 2 === 0 ? f : f + 1;
}

// printf '%.Nf' (x >= 0): round the double's EXACT binary value half to even.
// toFixed differs on exact ties (0.125 → "0.13", printf "0.12"); float guesses at
// "is this a tie" misfire on near-ties (0.015), so work in BigInt on the bits.
export function fixedEven(x: number, d: number): string {
  const v = new DataView(new ArrayBuffer(8));
  v.setFloat64(0, x);
  const bits = v.getBigUint64(0), e = Number((bits >> 52n) & 0x7ffn);
  let mant = bits & 0xfffffffffffffn, exp = -1074;
  if (e) { mant |= 1n << 52n; exp = e - 1075; }
  let num = mant * 10n ** BigInt(d), den = 1n;     // x * 10^d = num / den, exactly
  if (exp >= 0) num <<= BigInt(exp); else den <<= BigInt(-exp);
  let q = num / den;
  const r2 = (num % den) * 2n;
  if (r2 > den || (r2 === den && q % 2n === 1n)) q++;
  const s = q.toString().padStart(d + 1, "0");
  return d ? `${s.slice(0, -d)}.${s.slice(-d)}` : s;
}

export function fmtTok(n: number): string {
  if (n >= 1e6) return `${Math.floor(n / 1e6)}.${Math.floor((n % 1e6) / 1e5)}M`;
  if (n >= 1e3) return `${Math.floor(n / 1e3)}.${Math.floor((n % 1e3) / 100)}k`;
  return String(n);
}

const pad2 = (n: number) => String(n).padStart(2, "0");

export function fmtCountdown(resetsAt: number, now: number): string {
  const diff = Math.floor(resetsAt) - Math.floor(now);
  if (diff <= 0) return "now";
  const d = Math.floor(diff / 86400), h = Math.floor((diff % 86400) / 3600), m = Math.floor((diff % 3600) / 60);
  if (d > 0) return `${d}d${pad2(h)}h`;
  if (h > 0) return `${h}h${pad2(m)}m`;
  return `${m}m`;
}

export function fmtDuration(ms: number, secs = false): string {
  const s = Math.floor(ms / 1000), h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60);
  if (secs) {
    if (h > 0) return `${h}h${pad2(m)}m${pad2(s % 60)}s`;
    if (m > 0) return `${m}m${pad2(s % 60)}s`;
    return `${s}s`;
  }
  if (h > 0) return `${h}h${pad2(m)}m`;
  if (m > 0) return `${m}m`;
  return `${s}s`;
}

export function trunc(s: string, max: number): string {
  const cs = [...s];
  if (max <= 0 || cs.length <= max) return s;
  if (max < 3) return cs.slice(0, max).join("");
  const head = Math.floor((max - 1) / 2), tail = max - 1 - head;
  return cs.slice(0, head).join("") + "…" + cs.slice(cs.length - tail).join("");
}

export function makeBar(pct: number, c: Conf): string {
  const w = +c.VL_BAR_WIDTH;
  const filled = Math.min(w, Math.max(0, Math.floor((Math.max(0, pct) * w + 50) / 100)));
  return c.VL_BAR_FILL.repeat(filled) + c.VL_BAR_EMPTY.repeat(w - filled);
}

const pctFg = (pct: number, c: Conf) =>
  pct >= +c.VL_HOT_PCT ? c.VL_FG_HOT : pct >= +c.VL_WARN_PCT ? c.VL_FG_WARN : c.VL_FG_OK;

// statusline.sh text_width: terminal columns, ANSI stripped; wide CJK/emoji = 2,
// combining/zero-width = 0. Same ranges, so wrap points match the bash renderer.
export function textWidth(s: string): number {
  let w = 0;
  for (const ch of s.replace(/\x1b\[[0-9;]*m/g, "")) {
    const cp = ch.codePointAt(0)!;
    if (cp < 768) { w++; continue; }
    if ((cp >= 768 && cp <= 879) || (cp >= 8203 && cp <= 8207) || (cp >= 65024 && cp <= 65039)) continue;
    const wide = (cp >= 4352 && cp <= 4447) || (cp >= 11904 && cp <= 42191) || (cp >= 44032 && cp <= 55203)
      || (cp >= 63744 && cp <= 64255) || (cp >= 65040 && cp <= 65049) || (cp >= 65072 && cp <= 65103)
      || (cp >= 65280 && cp <= 65376) || (cp >= 65504 && cp <= 65510) || (cp >= 127744 && cp <= 129791)
      || (cp >= 131072 && cp <= 262143);
    w += wide ? 2 : 1;
  }
  return w;
}

interface Seg { bg: string; txt: string }
type SegFn = (c: Conf, s: State, row: string[]) => Seg | undefined;

export function shortDir(cwd: string, home: string, depth: number, win32 = process.platform === "win32"): string {
  const h = (win32 ? home.replace(/\\/g, "/") : home).replace(/\/+$/, "");
  let matched = false;
  if (h) {
    if (win32) {
      const cl = cwd.toLowerCase(), hl = h.toLowerCase();
      matched = cl === hl || cl.startsWith(hl + "/");
    } else {
      matched = cwd === h || cwd.startsWith(h + "/");
    }
  }
  const short = matched ? "~" + cwd.slice(h.length) : cwd;
  const parts = short.split("/");
  if (parts.length > 1 && parts[parts.length - 1] === "") parts.pop();   // bash IFS drops a trailing empty field
  return parts.length > depth ? `${parts[0]}/${parts[1]}/…/${parts[parts.length - 1]}` : short;
}

function limitPill(label: string, w: Window | undefined, bgc: string, c: Conf, now: number): Seg | undefined {
  if (!w || !Number.isFinite(w.pct)) return;
  const v = round0(w.pct);
  let rst = "";
  if (w.resetsAt !== undefined && Number.isFinite(w.resetsAt)) rst = `${fg(c.VL_FG_DIM)}↺${fmtCountdown(w.resetsAt, now)}`;
  return { bg: bgc, txt: `${fg(pctFg(v, c))} ${w.label ?? label} ${makeBar(v, c)} ${v}% ${rst} ` };
}

// One response's stream as pi/index.ts stamps it (epoch ms, 0 = never).
export interface Stream {
  out: unknown;           // usage.output: reasoning tokens included
  reasoning: unknown;     // usage.reasoning: pi's OpenAI-completions adapter reports 0 for "not sent"
  countsReasoning: boolean;   // this provider/model has reported a count above 0: its 0 is real
  hidden: boolean;        // a reasoning model whose thinking did not stream
  toolOpened: boolean;    // the first delta was a tool call's
  deltas: number;         // streamed *_delta events
  firstDelta: number;     // the first of them: the decode window opens
  respStart: number;      // the provider request that produced the response
  end: number;            // message_end
}

// A first delta that waited more than this many times the stream's own length marks a
// response delivered in one flush rather than streamed as generated: BazaarLink's :floor
// route sent 993 tokens within 1362 ms after a 10058 ms wait (729 tok/s), and its own
// /v1/generation stats saw the same late first token, so nothing downstream can time the
// decode. ponytail: a ratio, not a measurement; a long prefill before a short reply also
// trips it and keeps the previous rate. Raise it if honest streams stop updating the rate.
const FLUSH_RATIO = 4;

// Decode rate of one response, in tok/s, or undefined when it cannot be timed: all output
// over the first delta to the end. Tool-call arguments can be buffered and land in one
// burst (BazaarLink: 95 tokens within 1 ms, after a 299 ms pause in which they were
// generated): after streamed text or thinking that pause sits inside the window, but a
// response the burst opens has no window, nor has a flushed response (FLUSH_RATIO). Under
// hidden reasoning the first delta comes after the reasoning: subtract a reported count,
// and trust a 0 only from a model known to report counts (see Stream.reasoning).
export function decodeRate(s: Stream): number | undefined {
  const out = s.out, r = s.reasoning, w = s.end - s.firstDelta;
  if (!s.firstDelta || typeof out !== "number" || !(out > 0) || s.deltas < 2 || w < 2 || s.toolOpened) return;
  if (s.respStart > 0 && s.firstDelta - s.respStart > FLUSH_RATIO * w) return;
  if (!s.hidden || (r === 0 && s.countsReasoning)) return (out * 1000) / w;
  if (typeof r === "number" && r > 0 && r < out) return ((out - r) * 1000) / w;
}

export interface Toks { toks: number; floor: boolean }

// The rate to show after a response closes. A timed response shows its own rate. One that
// streamed output it cannot time keeps a measured rate; with none yet it shows the
// whole-request floor (output over respStart to end, drawn with ≥). That floor is output
// over a near-fixed 2-15 s wait, so it tracks the reply's length: short replies after long
// tools read far below the decode rate (measured 2026-12-19: ≥13 to ≥35 between 280 tok/s
// readings), which is why it never replaces a measurement. A response that produced
// nothing to time (it failed before streaming, or was aborted before reporting usage)
// clears the rate.
export function nextToks(prev: Toks | undefined, s: Stream): Toks | undefined {
  const m = decodeRate(s);
  if (m !== undefined) return { toks: m, floor: false };
  if (!s.firstDelta || typeof s.out !== "number" || !(s.out > 0)) return;
  if (prev && !prev.floor) return prev;
  if (s.respStart > 0 && s.end - s.respStart >= 2) return { toks: (s.out * 1000) / (s.end - s.respStart), floor: true };
  return prev;
}

const SEGS: Record<string, SegFn> = {
  dir(c, s) {
    if (!s.cwd) return;
    return { bg: c.VL_BG_DIR, txt: `${BOLD}${fg(c.VL_FG_TEXT)} ${clean(shortDir(s.cwd, c.VL_DISPLAY_HOME || s.home, +c.VL_PATH_DEPTH))} ${NORM}` };
  },
  project(c, s, row) {
    if (!s.git?.root) return row.includes("dir") ? undefined : SEGS.dir(c, s, row);
    return { bg: c.VL_BG_PROJECT || c.VL_BG_DIR,
      txt: `${BOLD}${fg(c.VL_FG_TEXT)} ${c.VL_PROJECT_GLYPH} ${clean(trunc(s.git.root, +c.VL_NAME_MAX))} ${NORM}` };
  },
  git(c, s) {
    const g = s.git;
    if (!g?.branch) return;
    return { bg: g.marks ? c.VL_BG_GIT_DIRTY : c.VL_BG_GIT_OK,
      txt: `${BOLD}${fg(c.VL_FG_TEXT)} ⎇ ${clean(trunc(g.branch, +c.VL_NAME_MAX))}${g.marks}${g.ab} ${NORM}` };
  },
  model(c, s) {
    if (!s.model) return;
    return { bg: c.VL_BG_MODEL, txt: `${BOLD}${fg(c.VL_FG_TEXT)} ◆ ${clean(s.model.replace(/^Claude /, ""))} ${NORM}` };
  },
  ctx(c, s) {
    // pi reports a number (0 for an empty window) or null for "unknown", e.g. right
    // after compaction: unknown hides even under VL_CTX_ALWAYS_SHOW.
    if (typeof s.ctxPct !== "number" || !Number.isFinite(s.ctxPct)) return;
    const ci = round0(s.ctxPct);
    const t = s.tok ?? { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
    const cachePart = c.VL_CTX_CACHE_TOKENS === "0" ? "" : ` cr:${fmtTok(t.cacheRead)} cw:${fmtTok(t.cacheWrite)}`;
    return { bg: c.VL_BG_CTX,
      txt: `${fg(pctFg(ci, c))} ${c.VL_CTX_GLYPH} ${makeBar(ci, c)} ${ci}% ${fg(c.VL_FG_DIM)}↑${fmtTok(t.input)} ↓${fmtTok(t.output)}${cachePart} ` };
  },
  limit5h: (c, s) => limitPill("5h", s.five, c.VL_BG_5H, c, s.now),
  limit7d: (c, s) => limitPill("7d", s.seven, c.VL_BG_7D, c, s.now),
  // pi only: prepaid API credit left for the active provider (BazaarLink). statusline.sh
  // has no such segment and skips the name. Cost's ground, ink and decimals: a hot ink
  // on the pastel cost pill was unreadable (morning-haze), so a negative value shows
  // only its minus sign.
  balance(c, s) {
    const v = s.balance;
    if (v === undefined || !Number.isFinite(v)) return;
    const amt = `${v < 0 ? "-" : ""}$${fixedEven(Math.abs(v), +c.VL_COST_DECIMALS)}`;
    return { bg: c.VL_BG_BALANCE || c.VL_BG_COST, txt: `${fg(c.VL_FG_TEXT)} ${amt} left ` };
  },
  cost(c, s) {
    let v = s.cost;
    // statusline.sh's printf rejects most subnormals (strtod ERANGE): 5e-324..1e-310 hide
    // there, 2.225073858507201e-308 shows. ponytail: the exact cut is libc's; 1e-308 matches
    // every value measured on macOS, and no real cost lives down here.
    if (v === undefined || !Number.isFinite(v) || v < 0 || v > 1e9 || (v > 0 && v < 1e-308)) return;
    if (v === 0 && c.VL_COST_ALWAYS_SHOW !== "1") return;
    return { bg: c.VL_BG_COST, txt: `${fg(c.VL_FG_TEXT)} $${fixedEven(v, +c.VL_COST_DECIMALS)} ` };
  },
  clock(c, s) {
    if (c.VL_CLOCK === "off") return;
    const d = new Date(s.now * 1000), H = d.getHours(), M = pad2(d.getMinutes()), S = pad2(d.getSeconds());
    const sec = c.VL_CLOCK_SECONDS === "1";
    const t = c.VL_CLOCK === "24h"
      ? `${pad2(H)}:${M}${sec ? ":" + S : ""}`
      : `${pad2(H % 12 || 12)}:${M}${sec ? ":" + S : ""} ${H < 12 ? "am" : "pm"}`;
    return { bg: c.VL_BG_CLOCK, txt: `${fg(c.VL_FG_TEXT)} ⊙ ${t} ` };
  },
  duration(c, s) {
    if (!s.durationMs || s.durationMs <= 0) return;
    return { bg: c.VL_BG_DURATION, txt: `${fg(c.VL_FG_TEXT)} ⧖ ${fmtDuration(s.durationMs)} ` };
  },
  // statusline.sh seg_cache: inverted thresholds (a high hit ratio is good), then the
  // countdown to the cache expiring (seconds under an hour) or "cold". pi knows the
  // lifetime only for models that declare one; without it there is nothing to count
  // down to, so neither marker is drawn rather than a "cold" that may be false.
  cache(c, s) {
    if (s.cacheHit === undefined || !Number.isFinite(s.cacheHit)) return;
    const v = round0(s.cacheHit);
    let left = "";
    if (s.cacheExp !== undefined) {
      const diff = Math.floor(s.cacheExp) - Math.floor(s.now);
      left = diff > 0 ? `${fg(c.VL_FG_DIM)}↺${fmtDuration(diff * 1000, diff < 3600)} ` : `${fg(c.VL_FG_DIM)}cold `;
    }
    return { bg: c.VL_BG_CACHE || c.VL_BG_CTX, txt: `${fg(pctFg(100 - v, c))} ${c.VL_CACHE_GLYPH} ${v}% ${left}` };
  },
  // statusline.sh seg_toks: the value in OK, the unit in DIM, on the ctx ground. pi
  // streams every response, so the rate is always the measured decode rate (no "≥").
  // statusline.sh seg_ttft: tenths of a second under 10 s, whole seconds (rounded) above.
  // pi times every response from the provider request to its first delta, where the
  // bash renderer can only recover responses that open with thinking.
  ttft(c, s) {
    if (s.ttft === undefined || !Number.isFinite(s.ttft) || s.ttft < 0) return;
    const g = c.VL_TTFT_GLYPH ? `${c.VL_TTFT_GLYPH} ` : "";
    const t = Math.floor((s.ttft + 50) / 100);   // tenths
    const v = t < 100 ? `${Math.floor(t / 10)}.${t % 10}${fg(c.VL_FG_DIM)}s` : `${fmtDuration(Math.floor((s.ttft + 500) / 1000) * 1000, true)}${fg(c.VL_FG_DIM)}`;
    return { bg: c.VL_BG_TTFT || c.VL_BG_CTX, txt: `${fg(c.VL_FG_OK)} ${g}${v} ` };
  },
  toks(c, s) {
    if (s.toks === undefined || !Number.isFinite(s.toks) || s.toks <= 0) return;
    const g = c.VL_TOKS_GLYPH ? `${c.VL_TOKS_GLYPH} ` : "";
    return { bg: c.VL_BG_TOKS || c.VL_BG_CTX, txt: `${fg(c.VL_FG_OK)} ${g}${s.toksFloor ? "≥" : ""}${fmtTok(Math.round(s.toks))} ${fg(c.VL_FG_DIM)}tok/s ` };
  },
  subagents(c, s) {   // statusline.sh seg_subagents
    if (!s.subagents || !Number.isSafeInteger(s.subagents) || s.subagents < 0) return;
    return { bg: c.VL_BG_SUBAGENTS || c.VL_BG_DURATION, txt: `${fg(c.VL_FG_TEXT)} ⇉ ${s.subagents} ` };
  },
  effort(c, s) {
    if (!s.effort || s.effort === "off") return;
    return { bg: c.VL_BG_EFFORT, txt: `${fg(c.VL_FG_TEXT)} ψ ${s.effort === "medium" ? "med" : clean(s.effort)} ` };
  },
  node(c, s) {
    if (!s.node) return;
    return { bg: c.VL_BG_NODE || c.VL_BG_MODEL, txt: `${fg(c.VL_FG_TEXT)} ${c.VL_NODE_GLYPH} ${clean(s.node)} ` };
  },
  python(c, s) {
    if (!s.python) return;
    return { bg: c.VL_BG_PYTHON || c.VL_BG_MODEL, txt: `${fg(c.VL_FG_TEXT)} ${c.VL_PY_GLYPH} ${clean(s.python)} ` };
  },
};
// ponytail: segments with no pi data (burn, fable, relay, subagents,
// style, lines, stash) are skipped like any unknown name; add one when pi exposes its data.

export const words = (list: string) => list.split(/\s+/).filter(Boolean);

function build(list: string, c: Conf, s: State, row: string[]): Seg[] {
  const out: Seg[] = [];
  for (const name of words(list)) {
    const seg = Object.hasOwn(SEGS, name) ? SEGS[name](c, s, row) : undefined;
    if (seg) out.push(seg);
  }
  return out;
}

// statusline.sh render_range.
function renderRow(segs: Seg[], c: Conf): string {
  if (c.VL_STYLE === "lean") {
    const lbg = c.VL_LEAN_BG ? bg(c.VL_LEAN_BG) : "";
    let out = lbg && c.VL_LEAN_CAP_L ? `${R}${fg(c.VL_LEAN_BG)}${c.VL_LEAN_CAP_L}` : "";
    segs.forEach((g, i) => {
      out += `${R}${lbg}${fg(g.bg)}${g.txt}`;
      if (i < segs.length - 1) out += `${R}${lbg}${c.VL_LEAN_SEP}`;
    });
    if (lbg && c.VL_LEAN_CAP_R) out += `${R}${fg(c.VL_LEAN_BG)}${c.VL_LEAN_CAP_R}`;
    return out + R;
  }
  let out = `${R}${fg(segs[0].bg)}${c.VL_CAP_L}`;
  segs.forEach((g, i) => {
    out += `${bg(g.bg)}${g.txt}`;
    if (i < segs.length - 1) out += `${bg(segs[i + 1].bg)}${fg(g.bg)}${c.VL_SEP}`;
  });
  return out + `${R}${fg(segs[segs.length - 1].bg)}${c.VL_CAP_R}${R}`;
}

export function render(c: Conf, s: State): string[] {
  const lines: string[] = [];
  const row = words([c.VL_HEAD_SEGMENTS, c.VL_SEGMENTS, c.VL_SEGMENTS2, c.VL_SEGMENTS3].join(" "));   // _SEG_ROWS
  const head = build(c.VL_HEAD_SEGMENTS, c, s, row);
  if (head.length) lines.push(renderRow(head, c));

  if (c.VL_LAYOUT !== "auto") {
    for (const list of [c.VL_SEGMENTS, c.VL_SEGMENTS2, c.VL_SEGMENTS3]) {
      const segs = build(list, c, s, row);
      if (segs.length) lines.push(renderRow(segs, c));
    }
    return lines;
  }
  const segs = build(c.VL_SEGMENTS, c, s, row);
  if (!segs.length) return lines;
  if (s.width <= 0 || +c.VL_MAX_LINES <= 1) return [...lines, renderRow(segs, c)];
  // Greedy wrap; past VL_MAX_LINES everything left stays on the last line.
  const W = Math.max(1, s.width - +c.VL_WRAP_MARGIN);
  // statusline.sh's widths as written: pill counts 2 for the caps and 1 per separator
  // even when VL_ASCII empties them; lean counts characters (${#VL_LEAN_*}).
  const lean = c.VL_STYLE === "lean";
  const chars = (x: string) => [...x].length;
  const capW = lean ? chars(c.VL_LEAN_CAP_L) + chars(c.VL_LEAN_CAP_R) : 2;
  const sepW = lean ? chars(c.VL_LEAN_SEP) : 1;
  let start = 0, line = 1, cur = capW + textWidth(segs[0].txt);
  for (let i = 1; i < segs.length; i++) {
    const need = cur + sepW + textWidth(segs[i].txt);
    if (need > W && line < +c.VL_MAX_LINES) {
      lines.push(renderRow(segs.slice(start, i), c));
      start = i; line++; cur = capW + textWidth(segs[i].txt);
    } else cur = need;
  }
  lines.push(renderRow(segs.slice(start), c));
  return lines;
}

// statusline.sh model_short: claude-opus-5-5[1m] / claude-opus-5-5-20261201 → Opus 5.5;
// anything else unchanged.
export function modelShort(id: string): string {
  let s = id;
  if (!s.startsWith("claude-")) return id;
  s = s.slice(7);
  if (s.endsWith("]") && s.includes("[")) s = s.slice(0, s.lastIndexOf("["));
  s = s.replace(/-[0-9]{8}$/, "");
  const fam = s.split("-")[0], ver = s.slice(fam.length).replace(/^-/, "");
  if (!ver || !/^[0-9-]+$/.test(ver) || !fam || !/^[a-z]+$/.test(fam)) return id;
  return fam[0].toUpperCase() + fam.slice(1) + " " + ver.replace(/-/g, ".");
}

// statusline.sh's subseg_* panel segments, one row per task.
const SUBSEGS: Record<string, (c: Conf, t: SubTask, now: number) => Seg | undefined> = {
  name(c, t) {
    const name = clean(t.name ?? ""), role = clean(t.role ?? ""), detail = clean(t.label ?? "");
    let identity = name || role;
    if (name && role && name !== role) identity = `${name} (${role})`;
    let label: string;
    if (identity) {
      label = identity;
      if (detail && detail !== name && detail !== role) label += ` · ${detail}`;
    } else label = detail;
    if (!label) return;
    const st = t.status ?? "";
    const col = ["running", "in_progress", "active"].includes(st) ? c.VL_FG_SUB_TEXT || c.VL_FG_TEXT
      : ["completed", "success", "done"].includes(st) ? c.VL_FG_SUB_OK || c.VL_FG_OK
      : ["failed", "error", "cancelled"].includes(st) ? c.VL_FG_SUB_HOT || c.VL_FG_HOT
      : c.VL_FG_SUB_DIM || c.VL_FG_DIM;
    return { bg: c.VL_BG_SUB_NAME || c.VL_BG_DIR, txt: `${BOLD}${fg(col)} ${trunc(label, +c.VL_NAME_MAX)} ${NORM}` };
  },
  model(c, t) {
    if (!t.model) return;
    return { bg: c.VL_BG_SUB_MODEL || c.VL_BG_MODEL, txt: `${BOLD}${fg(c.VL_FG_TEXT)} ◆ ${clean(modelShort(t.model))} ${NORM}` };
  },
  effort(c, t) {
    if (!t.effort) return;
    return { bg: c.VL_BG_SUB_EFFORT || c.VL_BG_EFFORT, txt: `${fg(c.VL_FG_TEXT)} ψ ${t.effort === "medium" ? "med" : clean(t.effort)} ` };
  },
  ctx(c, t) {
    if (t.tok === undefined || !Number.isSafeInteger(t.tok) || t.tok < 0) return;
    const ground = c.VL_BG_SUB_CTX || c.VL_BG_CTX;
    if (t.cws && Number.isSafeInteger(t.cws) && t.cws > 0) {
      const ci = Math.min(100, Math.floor((t.tok * 100) / t.cws));
      return { bg: ground, txt: `${fg(pctFg(ci, c))} ${c.VL_CTX_GLYPH} ${makeBar(ci, c)} ${ci}% ${fg(c.VL_FG_DIM)}${fmtTok(t.tok)} ` };
    }
    return { bg: ground, txt: `${fg(c.VL_FG_DIM)} ${c.VL_CTX_GLYPH} ${fmtTok(t.tok)} ` };
  },
  elapsed(c, t, now) {
    if (t.startMs === undefined || !Number.isSafeInteger(t.startMs) || t.startMs < 0) return;
    const diff = Math.floor(now) - Math.floor(t.startMs / 1000);
    if (diff < 0) return;
    return { bg: c.VL_BG_SUB_ELAPSED || c.VL_BG_DURATION, txt: `${fg(c.VL_FG_TEXT)} ⧖ ${fmtDuration(diff * 1000, true)} ` };
  },
};

// statusline.sh --subagent: one row per task, VL_SUB_SEGMENTS in order; a task with no
// segment to show draws no row. now: epoch seconds.
export function renderSubRows(c: Conf, tasks: SubTask[], now: number): string[] {
  const rows: string[] = [];
  for (const t of tasks) {
    const segs: Seg[] = [];
    for (const name of words(c.VL_SUB_SEGMENTS)) {
      const seg = Object.hasOwn(SUBSEGS, name) ? SUBSEGS[name](c, t, now) : undefined;
      if (seg) segs.push(seg);
    }
    if (segs.length) rows.push(renderRow(segs, c));
  }
  return rows;
}

// statusline.sh read_git: one `git status --porcelain=v2 --branch`.
export function parseGitStatus(out: string): { branch: string; marks: string; ab: string } | undefined {
  let oid = "", head = "", a = 0, b = 0, staged = false, unstaged = false, untracked = false;
  for (const line of out.split("\n")) {
    if (line.startsWith("# branch.oid ")) oid = line.slice(13);
    else if (line.startsWith("# branch.head ")) head = line.slice(14);
    else if (line.startsWith("# branch.ab ")) { const [x, y] = line.slice(12).split(" "); a = +x.replace("+", "") || 0; b = +(y ?? "").replace("-", "") || 0; }
    else if (line.startsWith("? ")) untracked = true;
    else if (/^[12] /.test(line)) { if (line[2] !== ".") staged = true; if (line[3] !== ".") unstaged = true; }
    else if (line.startsWith("u ")) unstaged = true;
  }
  if (!oid) return;
  const branch = head === "(detached)" || !head ? oid.slice(0, 7) : head;
  const marks = (staged ? "+" : "") + (unstaged ? "!" : "") + (untracked ? "?" : "");
  return { branch, marks, ab: (a > 0 ? `⇡${a}` : "") + (b > 0 ? `⇣${b}` : "") };
}
