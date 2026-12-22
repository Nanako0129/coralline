// coralline for pi: renderer tests. Run: node --test pi/test/
// The golden test renders the same config and values through statusline.sh and
// render.ts and requires byte-identical rows, across every theme and look.

import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { chmodSync, mkdtempSync, mkdirSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { loadConf, parseDump, resolveConf } from "../config.ts";
import type { SubTask } from "../render.ts";
import { clean, decodeRate, fixedEven, modelShort, nextToks, renderSubRows, fmtCountdown, fmtDuration, fmtTok, parseGitStatus, render, round0, shortDir, textWidth, trunc } from "../render.ts";

const REPO = resolve(import.meta.dirname, "../..");

// Exact decimal expansion of a non-negative double (finite: m * 2^e has at most 1074 fraction digits).
function exactDecimal(x: number): string {
  const v = new DataView(new ArrayBuffer(8));
  v.setFloat64(0, x);
  const bits = v.getBigUint64(0), e = Number((bits >> 52n) & 0x7ffn);
  let m = bits & 0xfffffffffffffn, exp = -1074;
  if (e) { m |= 1n << 52n; exp = e - 1075; }
  if (exp >= 0) return (m << BigInt(exp)).toString();
  const digits = (m * 5n ** BigInt(-exp)).toString().padStart(-exp + 1, "0");   // m / 2^k = m * 5^k / 10^k
  return `${digits.slice(0, exp)}.${digits.slice(exp)}`;
}

test("formatters match the bash helpers", () => {
  assert.equal(fmtTok(999), "999");
  assert.equal(fmtTok(1234), "1.2k");
  assert.equal(fmtTok(1234567), "1.2M");
  assert.equal(fmtCountdown(100, 100), "now");
  assert.equal(fmtCountdown(100 + 2 * 86400 + 5 * 3600 + 59, 100), "2d05h");
  assert.equal(fmtCountdown(100 + 3 * 3600 + 7 * 60, 100), "3h07m");
  assert.equal(fmtCountdown(100 + 59, 100), "0m");
  assert.equal(fmtDuration(5432100), "1h30m");
  assert.equal(fmtDuration(59999), "59s");
  assert.equal(round0(62.5), 62);
  assert.equal(round0(63.5), 64);
  assert.equal(round0(41.2), 41);
  assert.equal(fixedEven(0.125, 2), "0.12");
  assert.equal(fixedEven(0.135, 2), "0.14");
  assert.equal(fixedEven(2.5, 0), "2");
  assert.equal(fixedEven(3.5, 0), "4");
  assert.equal(fixedEven(1.2345, 2), "1.23");
  // printf on the exact double: near-ties go by their true side, exact ties to even.
  // printf gets the double's exact decimal expansion, so an x86 bash (long double)
  // reads the same value an arm64 one does.
  const printf = (x: number, d: number) =>
    execFileSync("bash", ["-c", `LC_ALL=C printf '%.${d}f' ${exactDecimal(x)}`]).toString();
  for (const [x, d] of [[0.015, 2], [731.555, 2], [0.0425, 3], [5e-9, 8], [123456789.00195312, 8], [999999999.0009765625, 9], [0, 2], [1e9, 0]] as const)
    assert.equal(fixedEven(x, d), printf(x, d), `${x} @${d}`);
  for (let k = 5; k < 200000; k += 1000) assert.equal(fixedEven(k / 1000, 2), printf(k / 1000, 2), String(k / 1000));
  assert.equal(trunc("feature-branch-name", 9), "feat…name");
  assert.equal(textWidth("\x1b[1m中文ab\x1b[0m"), 6);
  assert.equal(clean("a\x1b[31mb\x07c\x9b"), "a[31mbc");
});

test("git status parser", () => {
  const g = parseGitStatus("# branch.oid abcdef1234\n# branch.head main\n# branch.ab +2 -1\n1 M. N... 100644 100644 100644 a b f\n? new\n");
  assert.deepEqual(g, { branch: "main", marks: "+?", ab: "⇡2⇣1" });
  assert.equal(parseGitStatus("# branch.oid abcdef1234\n# branch.head (detached)\n")?.branch, "abcdef1");
  assert.equal(parseGitStatus(""), undefined);
});

test("config normalization mirrors statusline.sh", () => {
  assert.deepEqual(parseDump("VL_A=1\0VL_B=x=y\0_CORALLINE_READ=1\0X=2\0"), { VL_A: "1", VL_B: "x=y" });
  const c = resolveConf({ VL_STYLE: "classic", VL_ASCII: "1", VL_BAR_WIDTH: "99", VL_WARN_PCT: "90", VL_HOT_PCT: "10" });
  assert.equal(c.VL_STYLE, "lean");
  assert.equal(c.VL_LEAN_BG, "238");
  assert.equal(c.VL_BAR_FILL, "#");
  assert.equal(c.VL_BAR_WIDTH, "5");
  assert.deepEqual([c.VL_WARN_PCT, c.VL_HOT_PCT], ["50", "75"]);
});

test("quota stays on only for a missing or fully read config", async () => {
  const dir = mkdtempSync(join(tmpdir(), "coralline-pi-conf-"));
  const saved = { PATH: process.env.PATH, CONF: process.env.CORALLINE_CONFIG, HOME: process.env.HOME };
  const locked: string[] = [];
  const quota = async (conf: string | undefined, home = dir) => {
    if (conf === undefined) delete process.env.CORALLINE_CONFIG; else process.env.CORALLINE_CONFIG = conf;
    process.env.HOME = home;
    const c = await loadConf();
    return [c.VL_PI_QUOTA, c.VL_STYLE];
  };
  const file = (body: string, mode = 0o644) => {
    const f = join(dir, `c${Math.random()}.conf`);
    writeFileSync(f, body, { mode });
    return f;
  };
  try {
    assert.deepEqual(await quota(join(dir, "none.conf")), ["1", "pill"]);                              // ENOENT
    assert.deepEqual(await quota(join(file(""), "x.conf")), ["1", "pill"]);                            // ENOTDIR
    assert.deepEqual(await quota(file('VL_STYLE="lean"\n[ -n "" ] && true\n')), ["1", "lean"]);        // last command returns 1
    assert.deepEqual(await quota(file('VL_STYLE="lean"\nVL_PI_QUOTA=0\n')), ["0", "lean"]);            // the opt-out itself
    assert.deepEqual(await quota(file('VL_STYLE="lean"\nif then\nVL_PI_QUOTA=0\n')), ["0", "lean"]);   // syntax error before it: look so far kept
    // extglob without its own shopt stops the source before the opt-out: quota off.
    assert.deepEqual(await quota(file('case x in @(x|y)) VL_STYLE="lean";; esac\nVL_PI_QUOTA=0\n')), ["0", "pill"]);
    // ...and so does a shopt that never runs (a false branch), however the text reads.
    assert.deepEqual(await quota(file('if false; then shopt -s extglob; fi\ncase x in @(x|y)) VL_STYLE="lean";; esac\nVL_PI_QUOTA=0\n')), ["0", "pill"]);
    assert.deepEqual(await quota(file('VL_STYLE="lean"\nreturn 0\nVL_PI_QUOTA=1\n')), ["0", "lean"]);  // stopped early: quota off
    // A config that enables extglob itself is read: its look and its own quota setting apply.
    assert.deepEqual(await quota(file('shopt -s extglob\ncase x in @(x|y)) VL_STYLE="lean";; esac\n')), ["1", "lean"]);
    assert.deepEqual(await quota(file('shopt -s nullglob extglob\ncase x in @(x|y)) VL_STYLE="lean";; esac\nVL_PI_QUOTA=0\n')), ["0", "lean"]);
    assert.deepEqual(await quota(dir), ["1", "pill"]);                                                // a directory is no config ([ -f ])
    // A dump that lost VL_PI_QUOTA (here a config that broke compgen) counts as unread.
    assert.deepEqual(await quota(file('VL_PI_QUOTA=0\ncompgen() { :; }\n')), ["0", "pill"]);
    // Default path: $HOME/.claude/coralline.conf.
    const h1 = join(dir, "h1"); mkdirSync(join(h1, ".claude"), { recursive: true });
    writeFileSync(join(h1, ".claude", "coralline.conf"), 'VL_STYLE="lean"\n');
    assert.deepEqual(await quota(undefined, h1), ["1", "lean"]);
    assert.deepEqual(await quota(undefined, join(dir, "h-missing")), ["1", "pill"]);
    if (process.getuid?.() !== 0) {
      assert.deepEqual(await quota(file("VL_PI_QUOTA=1\n", 0o000)), ["0", "pill"]);                   // unreadable
      const h2 = join(dir, "h2"); mkdirSync(join(h2, ".claude"), { recursive: true });
      writeFileSync(join(h2, ".claude", "coralline.conf"), "VL_PI_QUOTA=0\n");
      chmodSync(join(h2, ".claude"), 0o000); locked.push(join(h2, ".claude"));
      assert.deepEqual(await quota(undefined, h2), ["0", "pill"]);                                      // EACCES on the way
    }
    // No usable temp dir for the private copy: still resolves (the footer must install), quota off.
    const savedTmp = { TMPDIR: process.env.TMPDIR, TMP: process.env.TMP, TEMP: process.env.TEMP };
    process.env.TMPDIR = process.env.TMP = process.env.TEMP = join(dir, "no-such-tmp");
    try { assert.deepEqual(await quota(file('VL_STYLE="lean"\n')), ["0", "pill"]); }
    finally { for (const [k, v] of Object.entries(savedTmp)) if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    process.env.PATH = "/nonexistent";   // no bash at all
    assert.deepEqual(await quota(join(dir, "none.conf")), ["0", "pill"]);
  } finally {
    process.env.PATH = saved.PATH;
    for (const [k, v] of [["CORALLINE_CONFIG", saved.CONF], ["HOME", saved.HOME]] as const)
      if (v === undefined) delete process.env[k]; else process.env[k] = v;
    for (const d of locked) chmodSync(d, 0o700);
    rmSync(dir, { recursive: true, force: true });
  }
});

test("unknown segments and missing data render nothing", () => {
  const c = resolveConf({ VL_SEGMENTS: "cache toks burn nope __proto__ constructor" });
  assert.deepEqual(render(c, { now: 0, width: 80, home: "/h", cwd: "/h/x" }), []);
});

test("a window label replaces the slot's 5h/7d (monthly allowance)", () => {
  const c = resolveConf({ VL_SEGMENTS: "limit7d", VL_ASCII: "1" });
  const [row] = render(c, { now: 0, width: 0, home: "/h", cwd: "/h", seven: { pct: 36, resetsAt: 10 * 86400, label: "mo" } });
  assert.match(row.replace(/\x1b\[[0-9;]*m/g, ""), / mo ##--- 36% ↺10d00h /);
});

test("terminal escapes in names are stripped", () => {
  const c = resolveConf({ VL_SEGMENTS: "dir model" });
  const [row] = render(c, { now: 0, width: 0, home: "/h", cwd: "/h/evil\x1b]0;pwn\x07", model: "M\x1b[2J" });
  assert.ok(!row.includes("\x1b]0;") && !row.includes("\x07") && !row.includes("\x1b[2J"));
});

// ── Golden: statusline.sh vs render.ts ─────────────────────────────────────
const SEGS = "dir model effort ctx limit5h limit7d cost duration";
const now = Math.floor(Date.now() / 1000);
const five = now + 3 * 3600 + 30, seven = now + 2 * 86400 + 5 * 3600 + 30;

function bashRows(conf: string, cwd: string, home: string, columns?: number, cost = 1.2345, extra: object = {}): string[] {
  const payload = {
    ...extra,
    session_id: "golden", cwd, workspace: { current_dir: cwd },
    model: { display_name: "Claude Fable 5" }, effort: { level: "medium" },
    context_window: { used_percentage: 62.5, total_input_tokens: 1234567, total_output_tokens: 45678,
      current_usage: { cache_read_input_tokens: 98765, cache_creation_input_tokens: 4321 } },
    rate_limits: { five_hour: { used_percentage: 41.2, resets_at: five }, seven_day: { used_percentage: 78.9, resets_at: seven } },
    cost: { total_cost_usd: cost, total_duration_ms: 5432100 },
  };
  const out = execFileSync("bash", [join(REPO, "statusline.sh")], {
    input: JSON.stringify(payload), cwd: home,
    env: { PATH: process.env.PATH, HOME: home, CORALLINE_CONFIG: conf, CORALLINE_NO_SAMPLE: "1",
      ...(columns ? { COLUMNS: String(columns) } : {}) },
  }).toString();
  return out.split("\n").filter(Boolean);
}

test("golden parity with statusline.sh across themes and looks", async () => {
  const home = mkdtempSync(join(tmpdir(), "coralline-pi-"));
  const cwd = join(home, "proj", "a", "b", "c", "d");
  mkdirSync(cwd, { recursive: true });
  const themes = readdirSync(join(REPO, "themes")).filter((f) => f.endsWith(".conf"));
  assert.ok(themes.length >= 10);
  const looks = [
    { style: "pill", ascii: "0", layout: "fixed", columns: 0 },
    { style: "lean", ascii: "0", layout: "fixed", columns: 0 },
    { style: "classic", ascii: "0", layout: "fixed", columns: 0 },
    { style: "pill", ascii: "1", layout: "fixed", columns: 0 },
    { style: "pill", ascii: "0", layout: "auto", columns: 70 },
    { style: "lean", ascii: "0", layout: "auto", columns: 60 },
    { style: "pill", ascii: "1", layout: "auto", columns: 120 },
    { style: "classic", ascii: "1", layout: "auto", columns: 90 },
  ];
  const saved = process.env.CORALLINE_CONFIG;
  try {
    for (const theme of themes) for (const l of looks) {
      const conf = join(home, `${theme}-${l.style}-${l.ascii}-${l.layout}.conf`);
      writeFileSync(conf, `. "${join(REPO, "themes", theme)}"\nVL_STYLE="${l.style}"\nVL_ASCII=${l.ascii}\nVL_LAYOUT="${l.layout}"\nVL_SEGMENTS="${SEGS}"\nVL_LEAN_SEP="·"\n`);
      process.env.CORALLINE_CONFIG = conf;
      const c = await loadConf();
      const ts = render(c, {
        now, width: l.columns, home, cwd, model: "Claude Fable 5", effort: "medium", ctxPct: 62.5,
        tok: { input: 1234567, output: 45678, cacheRead: 98765, cacheWrite: 4321 },
        cost: 1.2345, durationMs: 5432100,
        five: { pct: 41.2, resetsAt: five }, seven: { pct: 78.9, resetsAt: seven },
      });
      assert.deepEqual(ts, bashRows(conf, cwd, home, l.columns), `${theme} ${JSON.stringify(l)}`);
    }
  } finally {
    if (saved === undefined) delete process.env.CORALLINE_CONFIG; else process.env.CORALLINE_CONFIG = saved;
    rmSync(home, { recursive: true, force: true });
  }
});

// Cases the theme sweep does not reach: head row vs project, cost ties, a config
// that extends the defaults, and a wrap that depends on the width accumulator.
test("golden parity: head rows, cost ties, extended defaults, tight wraps", async () => {
  const home = mkdtempSync(join(tmpdir(), "coralline-pi-"));
  const cwd = join(home, "plain");
  mkdirSync(cwd);
  const base = { now, width: 0, home, cwd, model: "Claude Fable 5", effort: "medium", ctxPct: 62.5,
    tok: { input: 1234567, output: 45678, cacheRead: 98765, cacheWrite: 4321 }, cost: 1.2345, durationMs: 5432100,
    five: { pct: 41.2, resetsAt: five }, seven: { pct: 78.9, resetsAt: seven } };
  const cases: { conf: string; cost?: number; columns?: number }[] = [
    { conf: 'VL_HEAD_SEGMENTS="dir"\nVL_SEGMENTS="project model"' },
    { conf: 'VL_SEGMENTS="cost"', cost: 0.125 },
    { conf: 'VL_SEGMENTS="cost"\nVL_COST_DECIMALS=0', cost: 2.5 },
    // Near-ties (0.015) stay in the unit test above: jq hands statusline.sh a decimal
    // string, which an x86 bash reads as a long double, not as pi's double.
    { conf: 'VL_SEGMENTS="cost"\nVL_COST_ALWAYS_SHOW=1', cost: 5e-324 },
    { conf: 'VL_SEGMENTS="cost model"\nVL_BG_COST="$VL_BG_LINES"\nVL_BG_MODEL="$VL_BG_STYLE"' },
    { conf: 'VL_SEGMENTS="$VL_SEGMENTS duration"\nVL_CLOCK=off' },   // clock off: bash reads its own clock
    ...[40, 55, 64, 75, 88, 101].map((columns) => ({ conf: `VL_LAYOUT="auto"\nVL_SEGMENTS="${SEGS}"`, columns })),
  ];
  const saved = process.env.CORALLINE_CONFIG;
  try {
    for (const [i, k] of cases.entries()) {
      const conf = join(home, `case-${i}.conf`);
      writeFileSync(conf, k.conf + "\n");
      process.env.CORALLINE_CONFIG = conf;
      const c = await loadConf();
      const cost = k.cost ?? 1.2345;
      const ts = render(c, { ...base, cost, width: k.columns ?? 0 });
      assert.deepEqual(ts, bashRows(conf, cwd, home, k.columns, cost), `${k.conf} @${k.columns ?? 0}`);
    }
  } finally {
    if (saved === undefined) delete process.env.CORALLINE_CONFIG; else process.env.CORALLINE_CONFIG = saved;
    rmSync(home, { recursive: true, force: true });
  }
});

// cache: statusline.sh reads prompt_cache.hit_ratio (0..1) and expires_at; pi computes
// the same two numbers. Same theme, same values, same row.
test("golden parity: cache countdown, long countdown and cold", async () => {
  const home = mkdtempSync(join(tmpdir(), "coralline-pi-"));
  const saved = process.env.CORALLINE_CONFIG;
  try {
    for (const theme of ["claude-coral.conf", "nord.conf"]) for (const ascii of ["0", "1"]) {
      const conf = join(home, `cache-${theme}-${ascii}`);
      writeFileSync(conf, `. "${join(REPO, "themes", theme)}"\nVL_SEGMENTS="cache"\nVL_ASCII=${ascii}\n`);
      process.env.CORALLINE_CONFIG = conf;
      const c = await loadConf();
      for (const [hit, ahead] of [[0.9812, 125], [0.42, 4000], [0.3, -5], [0.1, 59]] as const) {
        // statusline.sh reads its own clock: allow the second it may tick over between the two.
        const t = Math.floor(Date.now() / 1000), exp = t + ahead;
        const bash = bashRows(conf, home, home, 0, 1.2345, { prompt_cache: { hit_ratio: hit, expires_at: exp } });
        const ts = [t, t + 1, t + 2].map((n) => render(c, { now: n, width: 0, home, cwd: home, cacheHit: hit * 100, cacheExp: exp }));
        assert.ok(ts.some((r) => JSON.stringify(r) === JSON.stringify(bash)), `${theme} ${ascii} ${hit} ${ahead}: ${JSON.stringify(bash)} vs ${JSON.stringify(ts[0])}`);
      }
    }
  } finally {
    if (saved === undefined) delete process.env.CORALLINE_CONFIG; else process.env.CORALLINE_CONFIG = saved;
    rmSync(home, { recursive: true, force: true });
  }
});

// Subagent rows: statusline.sh --subagent takes Claude Code's {columns, tasks} panel
// payload; renderSubRows gets the same tasks. Role and effort come from a transcript
// there, so the unit test below covers them.
function bashSubRows(conf: string, home: string, tasks: object[]): string[] {
  const out = execFileSync("bash", [join(REPO, "statusline.sh"), "--subagent"], {
    input: JSON.stringify({ columns: 120, tasks }), cwd: home,
    env: { PATH: process.env.PATH, HOME: home, CORALLINE_CONFIG: conf, CORALLINE_NO_SAMPLE: "1" },
  }).toString();
  return out.split("\n").filter(Boolean).map((l) => JSON.parse(l).content);
}

test("golden parity: subagent rows across themes, looks and palette overrides", async () => {
  const home = mkdtempSync(join(tmpdir(), "coralline-pi-"));
  const saved = process.env.CORALLINE_CONFIG;
  const t0 = Date.now();
  // [panel task, the same task as pi hands it over]
  const tasks: [object, SubTask][] = [
    [{ id: "a", name: "worker", label: "theme lane", type: "local_agent", status: "running", startTime: t0 - 153_000, model: "claude-opus-5-5[1m]", contextWindowSize: 200000, tokenCount: 40123 },
     { name: "worker", label: "theme lane", status: "running", startMs: t0 - 153_000, model: "claude-opus-5-5[1m]", cws: 200000, tok: 40123 }],
    [{ id: "b", name: "reviewer", label: "reviewer", status: "completed", startTime: t0 - 3_725_000, model: "DeepSeek V4.1 Flash", contextWindowSize: 100000, tokenCount: 91600 },
     { name: "reviewer", label: "reviewer", status: "completed", startMs: t0 - 3_725_000, model: "DeepSeek V4.1 Flash", cws: 100000, tok: 91600 }],
    [{ id: "c", label: "a very long task description that the name cap cuts", status: "failed", startTime: t0 - 9_000, tokenCount: 512 },
     { label: "a very long task description that the name cap cuts", status: "failed", startMs: t0 - 9_000, tok: 512 }],
    [{ id: "d", name: "scout", status: "queued", model: "claude-fable-5-20261201", contextWindowSize: 1000000, tokenCount: 640000 },
     { name: "scout", status: "queued", model: "claude-fable-5-20261201", cws: 1000000, tok: 640000 }],
  ];
  const looks = ['VL_STYLE="pill"', 'VL_STYLE="lean"', 'VL_STYLE="lean"\nVL_LEAN_BG="236"', 'VL_STYLE="classic"', "VL_ASCII=1",
    'VL_FG_OK="0,0,0"', 'VL_BG_SUB_NAME=""', 'VL_BG_SUB_NAME="30"\nVL_FG_SUB_TEXT="226"', 'VL_LEAN_FG="250"\nVL_STYLE="lean"\nVL_LEAN_BG="236"', 'VL_LEAN_FG="250"',
    'VL_NAME_MAX=12\nVL_SUB_SEGMENTS="elapsed name ctx"', 'VL_BG_SUB_MODEL="94"\nVL_BG_SUB_CTX="17"\nVL_BG_SUB_ELAPSED="52"'];
  try {
    // "" = no theme: the built-in palette and claude-coral's stock candidates.
    for (const theme of ["", ...readdirSync(join(REPO, "themes")).filter((f) => f.endsWith(".conf"))]) for (const look of looks) {
      const conf = join(home, "sub.conf");
      writeFileSync(conf, `${theme ? `. "${join(REPO, "themes", theme)}"` : ""}\n${look}\n`);
      process.env.CORALLINE_CONFIG = conf;
      const c = await loadConf();
      const t = Math.floor(Date.now() / 1000);
      const bash = bashSubRows(conf, home, tasks.map(([p]) => p));
      const ts = [t, t + 1, t + 2].map((n) => renderSubRows(c, tasks.map(([, q]) => q), n));
      assert.ok(ts.some((r) => JSON.stringify(r) === JSON.stringify(bash)), `${theme} ${look}:\n${JSON.stringify(bash)}\n${JSON.stringify(ts[0])}`);
    }
  } finally {
    if (saved === undefined) delete process.env.CORALLINE_CONFIG; else process.env.CORALLINE_CONFIG = saved;
    rmSync(home, { recursive: true, force: true });
  }
});

test("subagent rows: role, effort, and the subagents count pill", () => {
  const c = resolveConf({ VL_SUB_SEGMENTS: "name effort" });
  const [row] = renderSubRows(c, [{ name: "worker", role: "figure lane", status: "running", effort: "medium" }], 0);
  assert.ok(row.includes(" worker (figure lane) "), row);
  assert.ok(row.includes(`\x1b[38;5;231m ψ med `), row);                       // subseg_effort, VL_BG_EFFORT ground
  assert.deepEqual(renderSubRows(c, [{ status: "running" }], 0), []);           // nothing to show: no row
  assert.equal(modelShort("claude-opus-5-5[1m]"), "Opus 5.5");
  assert.equal(modelShort("DeepSeek V4.1 Flash"), "DeepSeek V4.1 Flash");
  const p = resolveConf({ VL_SEGMENTS: "subagents" });
  assert.ok(render(p, { now: 0, width: 0, home: "/h", cwd: "/h", subagents: 2 })[0].includes(`\x1b[48;5;60m\x1b[38;5;231m ⇉ 2 `));   // VL_BG_DURATION
  assert.deepEqual(render(p, { now: 0, width: 0, home: "/h", cwd: "/h", subagents: 0 }), []);
});

test("ttft matches seg_ttft: tenths under 10 s, rounded whole seconds above, word in ASCII", () => {
  const c = resolveConf({ VL_SEGMENTS: "ttft" });
  const at = (ms: number, conf = c) => render(conf, { now: 0, width: 0, home: "/h", cwd: "/h", ttft: ms })[0];
  assert.ok(at(2449).includes(`\x1b[38;5;114m \u{F251} 2.4\x1b[38;5;245ms `));
  assert.ok(at(9949).includes(` 9.9\x1b[38;5;245ms `));
  assert.ok(at(9950).includes(` 10s\x1b[38;5;245m `));          // seg_ttft: (ms+500)/1000*1000 with seconds
  assert.ok(at(75_400).includes(` 1m15s\x1b[38;5;245m `));
  assert.ok(at(1200, resolveConf({ VL_SEGMENTS: "ttft", VL_ASCII: "1" })).includes(` ttft 1.2\x1b[38;5;245ms `));
  assert.deepEqual(render(c, { now: 0, width: 0, home: "/h", cwd: "/h" }), []);
});

test("balance: credit left on cost's ground and ink, hidden without data", () => {
  const c = resolveConf({ VL_SEGMENTS: "balance" });
  const [row] = render(c, { now: 0, width: 0, home: "/h", cwd: "/h", balance: 87.655 });
  assert.ok(row.includes(`\x1b[48;2;212;125;145m\x1b[38;5;231m $87.66 left `));   // VL_BG_COST, VL_FG_TEXT
  assert.ok(render(c, { now: 0, width: 0, home: "/h", cwd: "/h", balance: -1.2 })[0].includes(`\x1b[38;5;231m -$1.20 left `));
  assert.deepEqual(render(c, { now: 0, width: 0, home: "/h", cwd: "/h" }), []);
  const own = resolveConf({ VL_SEGMENTS: "balance", VL_BG_BALANCE: "30", VL_COST_DECIMALS: "0" });
  assert.ok(render(own, { now: 0, width: 0, home: "/h", cwd: "/h", balance: 5 })[0].includes(`\x1b[48;5;30m\x1b[38;5;231m $5 left `));
});

test("cache without a known lifetime draws no countdown or cold; toks matches seg_toks", () => {
  const c = resolveConf({ VL_SEGMENTS: "cache toks" });
  const [row] = render(c, { now: 0, width: 0, home: "/h", cwd: "/h", cacheHit: 75.4, toks: 1234.4 });
  const plain = row.replace(/\x1b\[[0-9;]*m/g, "");
  assert.match(plain, / ⛁ 75% (?!cold|↺)/);
  // seg_toks: value in VL_FG_OK, the unit in VL_FG_DIM, glyph + space, fmt_tok of the rate.
  assert.ok(row.includes(`\x1b[38;5;114m \u{F0E4} 1.2k \x1b[38;5;245mtok/s `));
  const a = resolveConf({ VL_SEGMENTS: "toks", VL_ASCII: "1" });
  assert.ok(render(a, { now: 0, width: 0, home: "/h", cwd: "/h", toks: 87.6 })[0].includes(`\x1b[38;5;114m 88 \x1b[38;5;245mtok/s `));
  assert.deepEqual(render(c, { now: 0, width: 0, home: "/h", cwd: "/h" }), []);   // no data: both hide
  // A floor (nothing timed yet this session) carries seg_toks's ≥.
  assert.ok(render(a, { now: 0, width: 0, home: "/h", cwd: "/h", toks: 416.4, toksFloor: true })[0].includes(`\x1b[38;5;114m ≥416 \x1b[38;5;245mtok/s `));
});

test("decodeRate: hidden reasoning, tool-call bursts and flushes are not timed", () => {
  // Request at 100, first delta at 700, end at 1100; 1000 output tokens.
  const base = { out: 1000, reasoning: undefined as unknown, countsReasoning: false, hidden: false, toolOpened: false, deltas: 50, firstDelta: 700, respStart: 100, end: 1100 };
  const rate = (o: Partial<typeof base>) => decodeRate({ ...base, ...o });
  assert.equal(rate({}), 2500);                                                                // first delta to end, all output
  assert.equal(rate({ reasoning: 0 }), 2500);                                                  // reasoning streamed: 0 is harmless
  // Measured live through BazaarLink: thinking streamed, a 299 ms pause, then 95 tool-call
  // tokens within 1 ms; the pause is the arguments' generation (request at 0 here).
  assert.equal(rate({ out: 235, reasoning: 140, firstDelta: 1575, end: 2728, respStart: 1 }), (235 * 1000) / 1153);
  // A flush (993 tokens within 1362 ms after a 10058 ms wait) has no decode window.
  assert.equal(rate({ out: 993, firstDelta: 10058, end: 11420, respStart: 1 }), undefined);
  // Right at the ratio the window still counts.
  assert.equal(rate({ firstDelta: 1700, end: 2100, respStart: 100 }), 2500);
  // A response the tool-call burst opens has no window.
  assert.equal(rate({ toolOpened: true }), undefined);
  // Hidden reasoning: subtract a reported count; 0 is pi's "not sent", so not timed.
  assert.equal(rate({ hidden: true, reasoning: 600 }), 1000);
  assert.equal(rate({ hidden: true, reasoning: 0 }), undefined);
  // ...unless this model has reported counts before: then the model did not reason (live:
  // 216 text tokens in 73 deltas over 1247 ms, after earlier responses reported 54 and 4).
  assert.equal(rate({ hidden: true, reasoning: 0, countsReasoning: true }), 2500);
  assert.equal(rate({ hidden: true, reasoning: 0, countsReasoning: true, toolOpened: true }), undefined);
  assert.equal(rate({ hidden: true }), undefined);
  assert.equal(rate({ hidden: true, reasoning: 1000 }), undefined);                            // reasoning == output: not usable
  // Nothing to time.
  assert.equal(rate({ deltas: 1 }), undefined);                                                // one delta: no span
  assert.equal(rate({ out: 0 }), undefined);
  assert.equal(rate({ firstDelta: 0 }), undefined);
  assert.equal(rate({ end: 701, respStart: 0 }), undefined);
  // The reported symptom, measured 2026-12-19 through BazaarLink: after a 13 s tool the
  // short reply (67 tokens, 270 ms of stream after a 2267 ms wait) used to read ≥26 tok/s
  // between 275 tok/s readings. It is not timed, so the footer keeps the last real rate.
  const reply = { ...base, out: 67, reasoning: 38, countsReasoning: true, firstDelta: 2267, end: 2537, respStart: 1 };
  const real = { toks: 275, floor: false }, flo = { toks: 40, floor: true };
  assert.deepEqual(nextToks(real, reply), real);
  assert.deepEqual(nextToks(real, base), { toks: 2500, floor: false });                       // timed: its own rate
  assert.deepEqual(nextToks(flo, base), { toks: 2500, floor: false });                        // a measurement replaces a floor
  // Nothing measured yet: the floor shows (and tracks each reply) until a measurement lands.
  assert.deepEqual(nextToks(undefined, reply), { toks: (67 * 1000) / 2536, floor: true });
  assert.deepEqual(nextToks(flo, reply), { toks: (67 * 1000) / 2536, floor: true });
  assert.deepEqual(nextToks(real, { ...base, deltas: 1 }), real);                             // one delta: keep
  assert.deepEqual(nextToks(flo, { ...reply, toolOpened: true, respStart: 0 }), flo);         // no request stamp: keep the floor
  assert.equal(nextToks(real, { ...base, firstDelta: 0 }), undefined);                         // nothing streamed: clear
  assert.equal(nextToks(real, { ...base, out: 0 }), undefined);                                // no output reported: clear
  assert.equal(rate({ out: 67, reasoning: 38, countsReasoning: true, firstDelta: 2267, end: 2537, respStart: 1 }), undefined);
});

test("VL_CTX_CACHE_TOKENS=0 and VL_DISPLAY_HOME match statusline.sh", () => {
  const c0 = resolveConf({ VL_SEGMENTS: "dir ctx", VL_CLOCK: "off", VL_ASCII: "1", VL_CTX_CACHE_TOKENS: "0", VL_DISPLAY_HOME: "/Users/alice/" });
  const row = render(c0, {
    now: 0, width: 0, home: "/profile/home", cwd: "/Users/alice/repo",
    ctxPct: 25, tok: { input: 12000, output: 3000, cacheRead: 9000, cacheWrite: 1000 },
  })[0];
  assert.ok(row.includes(" ~/repo "), row);
  assert.ok(row.includes("↑12.0k ↓3.0k "), row);
  assert.ok(!row.includes("cr:"), row);
  const sib = render(c0, { now: 0, width: 0, home: "/profile/home", cwd: "/Users/alice2/repo" })[0];
  assert.ok(sib.includes(" /Users/alice2/repo "), sib);
  // Platform-aware Windows separator normalization and case-insensitive matching; POSIX stays strict.
  assert.equal(shortDir("c:/users/alice/repo", "C:\\Users\\Alice\\", 4, true), "~/repo");
  assert.equal(shortDir("C:/Users/Alice", "c:\\users\\alice", 4, true), "~");
  assert.equal(shortDir("C:/Users/Alice2/repo", "C:\\Users\\Alice", 4, true), "C:/Users/Alice2/repo");
  assert.equal(shortDir("/Users/Alice/repo", "/Users/alice", 4, false), "/Users/Alice/repo");
  assert.equal(shortDir("/Users/a\\b/repo", "/Users/a\\b", 4, false), "~/repo");
});
