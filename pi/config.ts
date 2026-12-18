// coralline for pi — configuration.
//
// coralline.conf is sourced bash (themes are `. themes/<name>.conf`, users write
// `if` blocks), so a hand-written parser would only ever approximate it. bash
// evaluates it instead, once per session start, and prints every VL_* variable;
// the footer itself never forks. CORALLINE_HOST=pi is exported while the file
// runs so a config can branch on it.

import { execFile } from "node:child_process";
import { mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";

export type Conf = Record<string, string>;

// Main-bar defaults, mirroring statusline.sh's "Defaults" block (claude-coral).
export const DEFAULTS: Conf = {
  VL_STYLE: "pill",
  VL_LEAN_SEP: "",
  VL_LEAN_BG: "",
  VL_LEAN_CAP_R: "",
  VL_LEAN_CAP_L: "",
  VL_LEAN_FG: "",
  VL_LAYOUT: "fixed",
  VL_MAX_LINES: "3",
  VL_WRAP_MARGIN: "4",
  VL_SEGMENTS: "dir git model ctx limit5h limit7d cost clock",
  VL_SEGMENTS2: "",
  VL_SEGMENTS3: "",
  VL_HEAD_SEGMENTS: "",
  VL_BAR_WIDTH: "5",
  VL_BAR_FILL: "▰",
  VL_BAR_EMPTY: "▱",
  VL_CTX_GLYPH: "⬡",
  VL_PROJECT_GLYPH: "⬢",
  VL_CLOCK: "12h",
  VL_CLOCK_SECONDS: "1",
  VL_PATH_DEPTH: "4",
  VL_DISPLAY_HOME: "",
  VL_NAME_MAX: "0",
  VL_COST_DECIMALS: "2",
  VL_CTX_ALWAYS_SHOW: "0",
  VL_CTX_CACHE_TOKENS: "1",
  VL_COST_ALWAYS_SHOW: "0",
  VL_WARN_PCT: "50",
  VL_HOT_PCT: "75",
  VL_ASCII: "0",
  VL_CAP_L: "\u{E0B6}",
  VL_CAP_R: "\u{E0B4}",
  VL_SEP: "\u{E0B0}",
  VL_BG_DIR: "81,166,199",
  VL_BG_PROJECT: "",
  VL_BG_GIT_OK: "65",
  VL_BG_GIT_DIRTY: "130",
  VL_BG_MODEL: "173",
  VL_BG_CTX: "238",
  VL_BG_5H: "237",
  VL_BG_7D: "236",
  VL_BG_COST: "212,125,145",
  VL_BG_BALANCE: "",               // pi only; empty -> VL_BG_COST
  VL_BG_CLOCK: "70,80,110",
  VL_BG_DURATION: "60",
  VL_BG_EFFORT: "141",
  VL_BG_NODE: "",
  VL_BG_PYTHON: "",
  VL_BG_BAR: "",
  // Not drawn in pi, but a config may build colors from them ("$VL_BG_LINES").
  VL_BG_STASH: "",
  VL_BG_RELAY: "",
  VL_BG_FABLE: "",
  VL_BG_LINES: "240",
  VL_BG_STYLE: "96",
  VL_BG_CACHE: "",
  VL_BG_TOKS: "",
  VL_BG_TTFT: "",
  VL_BG_SUBAGENTS: "",
  // Subagent rows (statusline.sh's panel rows). VL_BG_SUB_NAME and VL_FG_SUB_* are left
  // unset on purpose: resolveConf fills them only while the palette is the stock one.
  VL_SUB_SEGMENTS: "name model ctx elapsed",
  VL_BG_SUB_MODEL: "",
  VL_BG_SUB_CTX: "",
  VL_BG_SUB_ELAPSED: "",
  VL_BG_SUB_EFFORT: "",
  // pi only: 1 = one row per running subagent under the bar (pi-subagents' fleet status).
  VL_PI_SUB_ROWS: "1",
  VL_CACHE_GLYPH: "⛁",
  VL_TOKS_GLYPH: "\u{F0E4}",
  VL_TTFT_GLYPH: "\u{F251}",
  VL_BG_TTFT: "",
  // pi only: 1 = show the quota lookup's fixed failure code (gate, http_4xx, ...) on the
  // status line under the bar, to see why a quota or balance pill is missing.
  VL_PI_DEBUG: "0",
  VL_NODE_GLYPH: "\u{E718}",
  VL_PY_GLYPH: "\u{E73C}",
  VL_FG_TEXT: "231",
  VL_FG_DIM: "245",
  VL_FG_OK: "114",
  VL_FG_WARN: "179",
  VL_FG_HOT: "167",
  // pi only: per-provider quota for limit5h/limit7d (0 = no network calls).
  VL_PI_QUOTA: "1",
};

// statusline.sh knob_validate_all: [maxlen, min, max, fallback].
const BOUNDED: Record<string, [number, number, number, number]> = {
  VL_BAR_WIDTH: [2, 0, 64, 5],
  VL_PATH_DEPTH: [3, 1, 256, 4],
  VL_NAME_MAX: [4, 0, 4096, 0],
  VL_COST_DECIMALS: [1, 0, 9, 2],
  VL_WARN_PCT: [3, 0, 100, 50],
  VL_HOT_PCT: [3, 0, 100, 75],
  VL_MAX_LINES: [2, 1, 64, 3],
  VL_WRAP_MARGIN: [5, 0, 32767, 4],
};

// statusline.sh's subagent name pill colors, resolved after the config ran: a theme's
// _VL_SUB_* candidates (or claude-coral's stock ones) are adopted only while the palette
// they were solved against is intact, nothing set VL_BG_SUB_NAME or VL_LEAN_FG, and a
// lean or classic bar is the one they were tuned for. A key that is present, even empty,
// is set, as bash's ${VAR-default} sees it.
const STOCK = [DEFAULTS.VL_BG_DIR, DEFAULTS.VL_FG_TEXT, DEFAULTS.VL_FG_OK, DEFAULTS.VL_FG_HOT, DEFAULTS.VL_FG_DIM].join("|");
const STOCK_BAR = `${DEFAULTS.VL_BG_BAR}|${DEFAULTS.VL_LEAN_BG}`;
function subPalette(c: Conf): void {
  const set = (k: string) => Object.hasOwn(c, k);
  const or = (k: string, fb: string) => (set(k) ? c[k] : fb);
  let ok = !set("VL_BG_SUB_NAME") && !c.VL_LEAN_FG;
  const bar = `${c.VL_BG_BAR}|${c.VL_LEAN_BG}`;
  if (c.VL_STYLE === "lean" && (!c.VL_LEAN_BG || bar !== or("_VL_SUB_BAR", STOCK_BAR))) ok = false;
  if (c.VL_STYLE === "classic" && bar !== or("_VL_SUB_BAR", STOCK_BAR)) ok = false;
  const fp = [c.VL_BG_DIR, c.VL_FG_TEXT, c.VL_FG_OK, c.VL_FG_HOT, c.VL_FG_DIM].join("|");
  if (!ok || fp !== or("_VL_SUB_FP", STOCK)) return;
  c.VL_BG_SUB_NAME = or("_VL_SUB_BG_NAME", "68,68,68");
  c.VL_FG_SUB_TEXT = or("VL_FG_SUB_TEXT", or("_VL_SUB_FG_TEXT", "255,255,255"));
  c.VL_FG_SUB_OK = or("VL_FG_SUB_OK", or("_VL_SUB_FG_OK", ""));
  c.VL_FG_SUB_HOT = or("VL_FG_SUB_HOT", or("_VL_SUB_FG_HOT", "231,157,157"));
  c.VL_FG_SUB_DIM = or("VL_FG_SUB_DIM", or("_VL_SUB_FG_DIM", "177,177,177"));
}

// Defaults + the sourced values, then the same normalization statusline.sh runs
// after sourcing: bounded integers, VL_ASCII, classic → lean on a bar, lean.
export function resolveConf(sourced: Conf): Conf {
  const c: Conf = { ...DEFAULTS, ...sourced };
  for (const [k, [len, min, max, fb]] of Object.entries(BOUNDED)) {
    const raw = c[k];
    const ok = /^[0-9]+$/.test(raw) && raw.length <= len && +raw >= min && +raw <= max;
    c[k] = String(ok ? +raw : fb);
  }
  if (+c.VL_HOT_PCT < +c.VL_WARN_PCT) { c.VL_WARN_PCT = "50"; c.VL_HOT_PCT = "75"; }
  subPalette(c);
  if (c.VL_ASCII === "1") {
    c.VL_CAP_L = c.VL_CAP_R = c.VL_SEP = "";
    c.VL_BAR_FILL = "#"; c.VL_BAR_EMPTY = "-";
    c.VL_NODE_GLYPH = "node"; c.VL_PY_GLYPH = "py";
    c.VL_TOKS_GLYPH = "";   // the pill already says tok/s
    c.VL_TTFT_GLYPH = "ttft";   // a bare "2.4s" would not say what it measures
  }
  if (c.VL_STYLE === "classic") {
    c.VL_STYLE = "lean";
    if (!c.VL_LEAN_BG) c.VL_LEAN_BG = c.VL_BG_BAR || "238";
    if (!c.VL_LEAN_CAP_R) c.VL_LEAN_CAP_R = c.VL_SEP;
  }
  if (c.VL_STYLE === "lean") {
    c.VL_CAP_L = c.VL_CAP_R = "";
    c.VL_FG_TEXT = c.VL_LEAN_FG;
  }
  return c;
}

// The config runs with the defaults already assigned, as in statusline.sh, so
// `VL_SEGMENTS="$VL_SEGMENTS duration"` extends the default list; inherited VL_*
// environment values are cleared first for the same reason.
//
// Which file and whether it exists are decided in Node. The config is read once, and
// the dump bash sources a private copy of those bytes with one line appended,
// VL__PI_END=1. bash parses as it runs, so a parse error anywhere (whatever shopt the
// config did or did not run) stops the source before that line: the copy's last
// record proves the whole file ran. A valid config whose last command returns 1 still
// reaches it. ponytail: inside the config BASH_SOURCE names the copy, and a top-level
// `return` that skips the rest also skips the proof (quota off); the config is the
// user's own code, so one written to rewrite the dump itself is out of scope, as it is
// for statusline.sh.
const q = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;
const DUMP = `unset $(compgen -v VL_) $(compgen -v _VL_SUB_) 2>/dev/null
${Object.entries(DEFAULTS).map(([k, v]) => `${k}=${q(v)}`).join("\n")}
CORALLINE_HOST=pi; export CORALLINE_HOST
f="\${CORALLINE_PI_CONF:-}"
[ -z "$f" ] || . "$f" </dev/null >/dev/null 2>&1
for v in $(compgen -v VL_) $(compgen -v _VL_SUB_); do printf '%s=%s\\0' "$v" "\${!v}"; done`;
const END = "VL__PI_END";

export function parseDump(out: string): Conf {
  const c: Conf = {};
  for (const rec of out.split("\0")) {
    const i = rec.indexOf("=");
    // only VL_* and a theme's _VL_SUB_* candidates (a config can print anything)
    if (i > 0 && (rec.startsWith("VL_") || rec.startsWith("_VL_SUB_"))) c[rec.slice(0, i)] = rec.slice(i + 1);
  }
  return c;
}

type ConfState = "missing" | "present" | "unknown";
type Env = Record<string, string | undefined>;

// A path whose stat or read once hung past the bound: a dead mount keeps a libuv
// thread busy, so it is not asked again in this process (the pool has 4 threads).
const stuck = new Set<string>();

function bounded<T>(p: Promise<T>, onTimeout: () => T): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  return Promise.race([p, new Promise<T>((r) => { timer = setTimeout(() => r(onTimeout()), 5000); })])
    .finally(() => clearTimeout(timer));
}

// The file statusline.sh reads, exactly: ${CORALLINE_CONFIG:-$HOME/.claude/coralline.conf},
// so an empty HOME means /.claude/... in both. Only a regular file counts, as its
// [ -f ]. ENOENT/ENOTDIR or a non-file mean no config; any other error, or a lookup
// stuck for 5 s, means one may exist that cannot be read.
async function locate(e: Env): Promise<{ file: string; state: ConfState }> {
  const file = e.CORALLINE_CONFIG || `${e.HOME ?? homedir()}/.claude/coralline.conf`;
  if (stuck.has(file)) return { file, state: "unknown" };
  const state = await bounded(
    stat(file).then((st): ConfState => (st.isFile() ? "present" : "missing"),
      (err: { code?: string }) => (err.code === "ENOENT" || err.code === "ENOTDIR" ? "missing" : "unknown")),
    (): ConfState => { stuck.add(file); return "unknown"; });
  return { file, state };
}

function run(args: string[], e: Env): Promise<string | undefined> {
  return new Promise((done) =>
    execFile("bash", args, { timeout: 5000, maxBuffer: 1 << 20, env: e }, (err, out) => done(err ? undefined : out)));
}

// Never rejects. Quota stays on only when the config is missing, or was read and ran
// to its end, and the dump came back whole. No bash, a timeout, an unreadable or
// unreachable config (not sourced: default look), a config that stopped early (its
// look up to that point is kept), or a dump without VL_PI_QUOTA (always assigned
// before the config runs) give VL_PI_QUOTA=0: an unread opt-out must not turn into
// credentialed requests.
export async function loadConf(): Promise<Conf> {
  const e: Env = { ...process.env };
  delete e.BASH_ENV;   // nothing but the config itself runs before the dump
  delete e.ENV;
  const { file, state } = await locate(e);
  const bytes = state !== "present" ? undefined
    : await bounded(readFile(file).then((b) => b, () => undefined), (): Buffer | undefined => { stuck.add(file); return undefined; });
  let dir: string | undefined;
  let copy = "";
  try {
    if (bytes) {
      // A temp dir that cannot be made or written leaves copy "" (nothing sourced,
      // quota off) rather than rejecting, which would leave pi without a footer.
      try {
        dir = await mkdtemp(join(tmpdir(), "coralline-pi-"));   // 0700
        await writeFile(join(dir, "coralline.conf"), Buffer.concat([bytes, Buffer.from(`\n${END}=1\n`)]), { mode: 0o600 });
        copy = join(dir, "coralline.conf");
      } catch { /* copy stays "" */ }
    }
    const out = await run(["-c", DUMP], { ...e, CORALLINE_PI_CONF: copy });
    const c = out === undefined ? {} : parseDump(out);
    const ranToEnd = c[END] === "1";
    delete c[END];
    if (state === "unknown" || (state === "present" && !ranToEnd) || out === undefined || c.VL_PI_QUOTA === undefined) c.VL_PI_QUOTA = "0";
    return resolveConf(c);
  } finally {
    if (dir) await rm(dir, { recursive: true, force: true }).catch(() => {});
  }
}
