// coralline for pi — configuration.
//
// coralline.conf is sourced bash (themes are `. themes/<name>.conf`, users write
// `if` blocks), so a hand-written parser would only ever approximate it. bash
// evaluates it instead, once per session start, and prints every VL_* variable;
// the footer itself never forks. CORALLINE_HOST=pi is exported while the file
// runs so a config can branch on it.

import { execFile } from "node:child_process";
import { stat } from "node:fs/promises";
import { homedir } from "node:os";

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
  VL_NAME_MAX: "0",
  VL_COST_DECIMALS: "2",
  VL_CTX_ALWAYS_SHOW: "0",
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
  VL_CACHE_GLYPH: "⛁",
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
  if (c.VL_ASCII === "1") {
    c.VL_CAP_L = c.VL_CAP_R = c.VL_SEP = "";
    c.VL_BAR_FILL = "#"; c.VL_BAR_EMPTY = "-";
    c.VL_NODE_GLYPH = "node"; c.VL_PY_GLYPH = "py";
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
// Which file, and whether it exists, is decided once, in Node (loadConf); bash only
// sources the path it is handed (CORALLINE_PI_CONF) and proves it read it with the
// _CORALLINE_READ record: readable and parsing with `bash -n`. The source's own exit
// status is not used, because a valid config's last command may return 1.
const q = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;
const DUMP = `unset $(compgen -v VL_) 2>/dev/null
${Object.entries(DEFAULTS).map(([k, v]) => `${k}=${q(v)}`).join("\n")}
CORALLINE_HOST=pi; export CORALLINE_HOST
f="\${CORALLINE_PI_CONF:-}"
if [ -n "$f" ]; then
  { [ -r "$f" ] && "$BASH" -n "$f"; } >/dev/null 2>&1 && _cor_ok=1
  . "$f" </dev/null >/dev/null 2>&1
  [ -z "\${_cor_ok:-}" ] || printf '_CORALLINE_READ=1\\0'
fi
for v in $(compgen -v VL_); do printf '%s=%s\\0' "$v" "\${!v}"; done`;

export function parseDump(out: string): Conf {
  const c: Conf = {};
  for (const rec of out.split("\0")) {
    const i = rec.indexOf("=");
    if (i > 0) c[rec.slice(0, i)] = rec.slice(i + 1);
  }
  return c;
}

type ConfState = "missing" | "present" | "unknown";

// The file statusline.sh would read: ${CORALLINE_CONFIG:-$HOME/.claude/coralline.conf}
// (an empty HOME falls back to the OS home directory), and whether it is there.
// ENOENT/ENOTDIR mean no config; any other error, or a lookup stuck for 5 s on a dead
// mount, means one may exist that cannot be read.
async function locate(): Promise<{ file: string; home: string; state: ConfState }> {
  const home = process.env.HOME || homedir();
  const file = process.env.CORALLINE_CONFIG || `${home}/.claude/coralline.conf`;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const state = await Promise.race([
    stat(file).then((): ConfState => "present",
      (e: { code?: string }) => (e.code === "ENOENT" || e.code === "ENOTDIR" ? "missing" : "unknown")),
    new Promise<ConfState>((r) => { timer = setTimeout(() => r("unknown"), 5000); }),
  ]);
  clearTimeout(timer);
  return { file, home, state };
}

// Never rejects. Quota stays on only when the config is missing or was read; no bash,
// a timeout, an unreadable, unparsable or unreachable config all give the default look
// (or whatever bash could source) with VL_PI_QUOTA=0: an unread opt-out must not turn
// into credentialed requests.
export async function loadConf(): Promise<Conf> {
  const { file, home, state } = await locate();
  const out = await new Promise<string | undefined>((done) =>
    execFile("bash", ["-c", DUMP], {
      timeout: 5000, maxBuffer: 1 << 20,
      env: { ...process.env, HOME: home, CORALLINE_PI_CONF: state === "present" ? file : "" },
    }, (err, stdout) => done(err ? undefined : stdout)));
  const c = out === undefined ? {} : parseDump(out);
  const read = c._CORALLINE_READ === "1";
  delete c._CORALLINE_READ;
  if (out === undefined || state === "unknown" || (state === "present" && !read)) c.VL_PI_QUOTA = "0";
  return resolveConf(c);
}
