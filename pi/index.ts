// coralline for pi — replaces pi's footer with the coralline bar.
// Install: pi install git:github.com/Nanako0129/coralline
// Reads the same ~/.claude/coralline.conf (and theme) as the Claude Code statusline.
//
// Data flow: event handlers gather State (git, usage totals, context, quota) and
// ask for a redraw; render() is synchronous and only formats what is cached, so
// the footer never forks or blocks a frame.

import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { homedir } from "node:os";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { truncateToWidth } from "@earendil-works/pi-tui";
import { loadConf, resolveConf, type Conf } from "./config.ts";
import { createQuota } from "./quota.ts";
import { decodeRate, parseGitStatus, render, renderSubRows, words, type State, type SubTask } from "./render.ts";

// Walk up from dir for the first non-empty pin file (statusline.sh runtime_node/_python).
function pinFile(dir: string, names: string[]): string | undefined {
  for (let d = dir; ; d = dirname(d)) {
    for (const n of names) {
      const p = join(d, n);
      try {
        if (existsSync(p) && statSync(p).isFile()) {
          const v = readFileSync(p, "utf8").split("\n")[0].trim();
          if (v) return v;
        }
      } catch { /* unreadable: keep walking */ }
    }
    if (dirname(d) === d) return;
  }
}

function runGit(cwd: string, args: string[]): Promise<string | undefined> {
  return new Promise((done) =>
    // core.fsmonitor=false: status never starts a hook program the repository's own config names.
    execFile("git", ["-c", "core.fsmonitor=false", "-C", cwd, ...args], { timeout: 5000, env: { ...process.env, GIT_OPTIONAL_LOCKS: "0" } },
      (err, out) => done(err ? undefined : out)));
}

// A response touched the prompt cache only if the provider read a prompt: a request that
// failed before streaming ends with all-zero usage.
const prompted = (u: any) => !!u && (u.input || 0) + (u.cacheRead || 0) + (u.cacheWrite || 0) > 0;

export default function coralline(pi: ExtensionAPI) {
  let conf: Conf = resolveConf({});
  let requestRender = () => {};
  let ticker: ReturnType<typeof setInterval> | undefined;
  let gitBusy = false, gitAgain = false;
  let startMs = 0;
  // cache: the end of the last live response that touched the prompt cache, epoch ms,
  // keyed by provider/model (each model has its own cache). toks: first streamed delta
  // of the response in flight, and the last measured rate.
  const liveTouch = new Map<string, number>();
  // provider/model keys that have reported a reasoning count above 0: their 0 is a real 0.
  const countsReasoning = new Set<string>();
  // A "warm" decision only starts the warming request; pi persists a cache_warm usage
  // entry once it succeeds, with no extension event for it. Between the two, the ticker
  // re-reads the session (refresh) until that entry lands or 60 s pass.
  let warmCtx: ExtensionContext | undefined;
  let warmSince = 0;
  let firstDelta = 0;
  let toks: number | undefined;
  let reqStart = 0;
  let respStart = 0;          // the request that produced the response in flight
  let sawThinking = false;    // its reasoning streamed as thinking deltas
  let toolOpened = false;     // its first delta was a tool call's
  let deltas = 0;             // its streamed *_delta events
  let toksFloor = false;      // toks is a lower bound (prefill-inclusive), drawn with ≥
  let ttft: number | undefined;
  let provider: string | undefined;
  const quotaOn = () => conf.VL_PI_QUOTA === "1";
  // render.ts works in "/" paths; native Windows hands over C:\Users\... (and often no HOME).
  const slash = (p: string) => (process.platform === "win32" ? p.replace(/\\/g, "/") : p);
  const st: Omit<State, "now" | "width"> = { home: slash(process.env.HOME || homedir()), cwd: "" };

  const quota = createQuota(() => requestRender());
  const listed = () => words([conf.VL_HEAD_SEGMENTS, conf.VL_SEGMENTS, conf.VL_SEGMENTS2, conf.VL_SEGMENTS3].join(" "));

  // Subagents: pi-subagents' in-process RPC (docs/extension-api.md, "In-process event-bus
  // RPC"). Its status reply carries data.fleet, the running children (foreground and
  // background) with agent, model, effort, start and tokens. Read once per session and
  // again when its events or the subagent tool report a change, at most one read per
  // 250 ms and one in flight, as its docs ask; without pi-subagents nothing answers.
  let subTasks: SubTask[] = [];
  let subCtx: ExtensionContext | undefined;
  // cost = the session's own spend + the children's. A foreground subagent's spend is
  // already in its subagent tool result's usage, which the cost RPC's childTotal also
  // counts. childTotal covers the current branch as it stood when the RPC was asked, so
  // the same branch's subagent tool results are summed at that moment (subSnap) and
  // swapped for it; results on other branches stay in the session sum. A failed or
  // unanswered RPC falls back to the session sum alone. ponytail: a renamed wait tool
  // (config.waitTool.name) is not recognized; its results would count twice.
  let parentCost: number | undefined, childCost: number | undefined, subSnap = 0;
  const SUB_TOOLS = new Set(["subagent", "bg_wait"]);
  const totalCost = () => parentCost === undefined ? undefined
    : childCost === undefined ? parentCost : parentCost - subSnap + childCost;
  const branchSubCost = () => {
    let c = 0;
    for (const e of (subCtx?.sessionManager.getBranch() ?? []) as any[]) {
      if (e.type === "message" && e.message?.role === "toolResult" && SUB_TOOLS.has(e.message.toolName)) c += e.message.usage?.cost?.total || 0;
    }
    return c;
  };
  const subOn = () => conf.VL_PI_SUB_ROWS === "1" || listed().includes("subagents");
  // A fleet model is "provider/id" or a bare id, possibly with pi's ":<thinking level>"
  // suffix (seen live: "bazaarlink/deepseek-v4.1-flash-1214:floor:high"). The registry
  // gives its name (as the main model pill shows it) and its context window for the gauge.
  function subModel(raw: string | undefined): { model?: string; cws?: number } {
    if (!raw || !subCtx) return { model: raw };
    const reg = subCtx.modelRegistry;
    const look = (id: string) => {
      const slash = id.indexOf("/");
      return (slash > 0 ? reg.find(id.slice(0, slash), id.slice(slash + 1)) : undefined) ?? reg.getAll().find((x) => x.id === id);
    };
    const m = look(raw) ?? look(raw.replace(/:(off|minimal|low|medium|high|xhigh|max)$/, ""));
    return m ? { model: m.name.replace(/^Claude /, ""), cws: m.contextWindow } : { model: raw };
  }
  function applyFleet(f: any) {
    const entries: any[] = Array.isArray(f?.entries) ? f.entries : [];
    subTasks = entries.map((e) => ({
      name: typeof e.agent === "string" ? e.agent : undefined,
      role: typeof e.role === "string" ? e.role : undefined,
      label: typeof e.goal === "string" ? e.goal : undefined,
      status: "running",   // the fleet lists only active children
      effort: typeof e.effort === "string" ? e.effort : undefined,
      tok: e.tokens?.window,
      startMs: e.startedAt,
      ...subModel(typeof e.model === "string" ? e.model : undefined),
    }));
    st.subagents = Number.isSafeInteger(f?.totalActive) ? f.totalActive : subTasks.length;
    requestRender();
  }
  // One RPC method, read at most once per 250 ms with one request in flight; a trigger
  // during a read queues one more after it. No reply in 5 s (no pi-subagents) ends it.
  // before() runs just before the request is sent and its value reaches apply() with the
  // reply; fail() runs when the reply is an error or never comes.
  function rpcReader<T>(method: string, apply: (data: any, snap: T) => void, wanted: () => boolean,
    before: () => T, fail: () => void = () => {}) {
    let timer: ReturnType<typeof setTimeout> | undefined, busy = false, again = false;
    const ask = () => {
      busy = true;
      const requestId = randomUUID();
      const snap = before();
      let finished = false, off: (() => void) | void;
      const finish = (ok: boolean) => {
        if (finished) return;
        finished = true;
        if (!ok) fail();
        clearTimeout(limit);
        if (typeof off === "function") off();
        busy = false;
        if (again) { again = false; read(); }
      };
      const limit = setTimeout(() => finish(false), 5000);
      limit.unref?.();
      off = pi.events.on(`subagents:rpc:v1:reply:${requestId}`, (reply: any) => {
        if (reply?.success) apply(reply.data, snap);
        finish(!!reply?.success);
      });
      pi.events.emit("subagents:rpc:v1:request", { version: 1, requestId, method, params: {} });
    };
    const read = () => {
      if (!live || !wanted()) return;
      if (busy) { again = true; return; }
      if (timer) return;
      timer = setTimeout(() => { timer = undefined; ask(); }, 250);
      timer.unref?.();
    };
    return read;
  }
  // A failed or unreadable status read clears the rows rather than leaving finished
  // children on screen with their elapsed still ticking.
  const clearFleet = () => { subTasks = []; st.subagents = undefined; requestRender(); };
  const readFleet = rpcReader("status", (d) => { if (d?.fleet?.version === 1) applyFleet(d.fleet); else clearFleet(); },
    subOn, () => undefined, clearFleet);
  // Children's spend for the cost pill: the cost method returns what /subagent-cost shows,
  // built from persisted subagent results and async completions, so it is read on turn
  // boundaries (agent_end, a subagent call ending, an async completion), not on a timer.
  // ponytail: unresolvedAsyncChildren > 0 makes it a lower bound, not marked as one.
  // costGen moves on every branch change: a reply describes the branch it was asked on,
  // so one that lands after navigation is dropped.
  let costGen = 0;
  const readCost = rpcReader("cost", (d, snap: { sub: number; gen: number }) => {
    if (snap.gen !== costGen) return;
    const v = d?.version === 1 ? d.childTotal?.cost : undefined;
    childCost = typeof v === "number" && Number.isFinite(v) && v >= 0 ? v : undefined;   // unreadable: session sum alone
    subSnap = snap.sub;
    st.cost = totalCost();
    requestRender();
  }, () => listed().includes("cost"), () => ({ sub: branchSubCost(), gen: costGen }),
  () => { childCost = undefined; st.cost = totalCost(); requestRender(); });
  for (const ev of ["subagents:rpc:v1:ready", "subagent:jobs-changed", "subagent:async-started", "subagent:async-complete",
    "subagent:child-status", "subagent:process-terminal"]) pi.events.on(ev, () => readFleet());
  for (const ev of ["subagents:rpc:v1:ready", "subagent:async-complete"]) pi.events.on(ev, () => readCost());
  for (const ev of ["tool_execution_start", "tool_execution_update", "tool_execution_end"]) {
    (pi.on as any)(ev, async (e: { toolName?: string }) => {
      if (e.toolName !== "subagent") return;
      readFleet();
      if (ev === "tool_execution_end") readCost();
    });
  }

  async function refreshGit(cwd: string) {
    if (!cwd || !listed().some((s) => s === "git" || s === "project")) return;   // as read_git: only when drawn
    if (gitBusy) { gitAgain = true; return; }   // one git at a time; rerun once it finishes
    gitBusy = true;
    try {
      const out = await runGit(cwd, ["status", "--porcelain=v2", "--branch"]);
      const g = out === undefined ? undefined : parseGitStatus(out);
      let root: string | undefined;
      if (g && listed().includes("project")) {
        const line = (o?: string) => o?.replace(/\n+$/, "");   // like $(...): keep other whitespace
        const dir = line(await runGit(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"]))
          || line(await runGit(cwd, ["rev-parse", "--show-toplevel"]));   // git < 2.31
        if (dir) root = dir.replace(/\/$/, "").replace(/\/\.git$/, "").split("/").pop();
      }
      st.git = g && { ...g, root };
    } finally {
      gitBusy = false;
      requestRender();
      if (gitAgain) { gitAgain = false; void refreshGit(st.cwd); }
    }
  }

  // Everything that scans the session or touches the disk happens here, not in render().
  function refresh(ctx: ExtensionContext) {
    st.cwd = slash(ctx.cwd);
    st.model = ctx.model?.name || ctx.model?.id;
    st.effort = ctx.model?.reasoning ? pi.getThinkingLevel() : undefined;
    st.ctxPct = ctx.getContextUsage()?.percent ?? null;
    // ↑/↓ are session totals (pi's footer); cr/cw are the latest response's, like
    // statusline.sh's context_window.current_usage.
    const t = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
    let cost = 0;
    for (const e of ctx.sessionManager.getEntries() as any[]) {
      // Same sources as pi's own footer totals (footer.js getSessionStats).
      const u = e.type === "usage" ? e.usage
        : e.type === "message" && (e.message?.role === "assistant" || e.message?.role === "toolResult") ? e.message.usage
        : (e.type === "branch_summary" || e.type === "compaction") ? e.usage : undefined;
      if (!u) continue;
      t.input += u.input || 0; t.output += u.output || 0;
      if (e.type === "message" && e.message.role === "assistant") { t.cacheRead = u.cacheRead || 0; t.cacheWrite = u.cacheWrite || 0; }
      cost += u.cost?.total || 0;
    }
    st.tok = t;
    parentCost = cost;
    st.cost = totalCost();
    // Hit ratio over the session's real responses (warming refreshes are left out), as
    // Claude Code's prompt_cache.hit_ratio: cacheRead / (cacheRead + cacheWrite + input).
    // The countdown follows the active model only: another model's responses and warms
    // touched a different cache.
    let cr = 0, all = 0, cacheTouched = 0;
    const key = `${ctx.model?.provider}/${ctx.model?.id}`;
    for (const e of ctx.sessionManager.getEntries() as any[]) {
      const u = e.type === "message" && e.message?.role === "assistant" ? e.message.usage : undefined;
      if (!u) continue;
      if (u.reasoning > 0) countsReasoning.add(`${e.message.provider}/${e.message.model}`);
      cr += u.cacheRead || 0;
      all += (u.cacheRead || 0) + (u.cacheWrite || 0) + (u.input || 0);
      // A stored response carries its request start; message_end below records the real
      // end live, so only a resumed session counts down from a few seconds early.
      if (prompted(u) && typeof e.message.timestamp === "number" && `${e.message.provider}/${e.message.model}` === key) {
        cacheTouched = Math.max(cacheTouched, e.message.timestamp);
      }
    }
    cacheTouched = Math.max(cacheTouched, liveTouch.get(key) ?? 0);
    // A cache_warm entry names the response model (possibly a dated variant of the id), but
    // pi only warms the last request's cache: credit it to the response before it.
    let lastKey = "";
    for (const e of ctx.sessionManager.getEntries() as any[]) {
      if (e.type === "message" && e.message?.role === "assistant") lastKey = `${e.message.provider}/${e.message.model}`;
      if (e.type !== "usage" || e.kind !== "cache_warm") continue;
      const t = Date.parse(e.timestamp);
      if (!Number.isFinite(t)) continue;
      if (t >= warmSince) warmCtx = undefined;
      if (lastKey === key) cacheTouched = Math.max(cacheTouched, t);
    }
    st.cacheHit = all > 0 ? (cr / all) * 100 : undefined;
    // Lifetime of the tier pi requests (PI_CACHE_RETENTION=long selects the long one);
    // unknown for models that declare none.
    const life = ctx.model?.promptCache?.[process.env.PI_CACHE_RETENTION === "long" ? "long" : "short"];
    st.cacheExp = typeof life === "number" && cacheTouched ? cacheTouched / 1000 + life : undefined;
    st.toks = toks;
    st.toksFloor = toksFloor;
    st.ttft = ttft;
    const segs = listed();
    st.node = segs.includes("node") ? pinFile(ctx.cwd, [".nvmrc", ".node-version"])?.replace(/^v/, "") : undefined;
    st.python = segs.includes("python")
      ? (process.env.VIRTUAL_ENV && basename(process.env.VIRTUAL_ENV))
        || (process.env.CONDA_DEFAULT_ENV && process.env.CONDA_DEFAULT_ENV !== "base" ? process.env.CONDA_DEFAULT_ENV : undefined)
        || pinFile(ctx.cwd, [".python-version"])
      : undefined;
    provider = ctx.model?.provider;
    requestRender();
  }

  function install(ctx: ExtensionContext) {
    if (!ctx.hasUI) return;
    startMs = Date.now();   // this run, not the session file's creation (a resume starts over)
    ctx.ui.setFooter((tui, _theme, footerData) => {
      requestRender = () => tui.requestRender();
      const unsub = footerData.onBranchChange(() => void refreshGit(st.cwd));
      // Clock, duration and countdowns move without any pi event; render() is pure formatting.
      ticker = setInterval(() => {
        if (warmCtx && Date.now() - warmSince > 60_000) warmCtx = undefined;
        if (warmCtx) refresh(warmCtx); else requestRender();
      }, 1000);
      ticker.unref?.();
      return {
        dispose() { unsub(); if (ticker) clearInterval(ticker); requestRender = () => {}; },
        invalidate() {},
        render(width: number): string[] {
          const now = Date.now();
          const q = quota.get(provider);   // in-memory; fetches happen in event handlers
          const lines = render(conf, { ...st, ...q, now: now / 1000, width, durationMs: startMs ? now - startMs : undefined });
          if (conf.VL_PI_SUB_ROWS === "1") lines.push(...renderSubRows(conf, subTasks, now / 1000));
          // Other extensions' setStatus() texts, as pi's own footer shows them.
          const statuses = [...footerData.getExtensionStatuses().entries()]
            .sort(([a], [b]) => a.localeCompare(b))
            .map(([, t]) => t.replace(/[\r\n\t]/g, " ").replace(/ +/g, " ").trim());
          if (conf.VL_PI_DEBUG === "1") {   // why a quota/balance pill is missing: a fixed code, never provider text
            statuses.push(`coralline quota ${provider ?? "-"}: ${(provider && quota.lastError(provider)) || "ok"}${quotaOn() ? "" : " (off)"}`);
          }
          if (statuses.length) lines.push(statuses.join(" "));
          return lines.map((l) => truncateToWidth(l, width, ""));
        },
      };
    });
  }

  // Print/JSON modes have no footer: do nothing there (no config shell, no git, no quota).
  let live = false;
  const on = (ev: string, fn: (ctx: ExtensionContext) => void) =>
    (pi.on as any)(ev, async (_e: unknown, ctx: ExtensionContext) => { if (live) fn(ctx); });

  pi.on("session_start", async (_e, ctx) => {
    live = ctx.hasUI;
    if (!live) return;
    conf = await loadConf();
    subCtx = ctx;
    subTasks = []; st.subagents = undefined; childCost = undefined;
    readFleet();
    readCost();
    if (ticker) clearInterval(ticker);
    install(ctx);
    refresh(ctx);
    void refreshGit(ctx.cwd);
    quota.refresh(ctx, conf.VL_PI_QUOTA === "1");
  });
  on("model_select", (ctx) => { refresh(ctx); quota.refresh(ctx, conf.VL_PI_QUOTA === "1"); });
  on("thinking_level_select", refresh);
  on("turn_end", refresh);
  on("session_compact", refresh);
  on("session_tree", (ctx) => {   // another branch: its own child spend, read afresh
    costGen++;
    childCost = undefined;
    refresh(ctx);
    readCost();
  });
  on("agent_end", (ctx) => {
    refresh(ctx);
    readCost();
    void refreshGit(ctx.cwd);
    quota.refresh(ctx, conf.VL_PI_QUOTA === "1");
  });
  // Decode rate: see decodeRate. Streaming handlers stay O(1): they only stamp times.
  // TTFT: the provider request leaving (each retry restarts it) to the first delta.
  on("before_provider_request", () => { reqStart = Date.now(); });
  on("message_start", () => { firstDelta = deltas = 0; sawThinking = toolOpened = false; });
  pi.on("message_update", async (e) => {
    if (!live || e.message.role !== "assistant") return;
    const t = e.assistantMessageEvent.type;
    if (!t.endsWith("_delta")) return;
    const now = Date.now();
    deltas++;
    if (t === "thinking_delta") sawThinking = true;
    if (!firstDelta) {
      firstDelta = now;
      toolOpened = t === "toolcall_delta";
      respStart = reqStart;
      if (reqStart && firstDelta >= reqStart) ttft = firstDelta - reqStart;
      reqStart = 0;
    }
  });
  pi.on("message_end", async (e, ctx) => {
    if (!live || e.message.role !== "assistant") return;
    const end = Date.now(), usage = (e.message as any).usage;
    const hidden = !sawThinking && !!ctx.model?.reasoning && pi.getThinkingLevel() !== "off";
    const mkey = `${(e.message as any).provider}/${(e.message as any).model}`;
    if (usage?.reasoning > 0) countsReasoning.add(mkey);
    const r = decodeRate({ out: usage?.output, reasoning: usage?.reasoning, countsReasoning: countsReasoning.has(mkey),
      hidden, toolOpened, deltas, firstDelta, respStart, end });
    // A response with no output to time (it failed before streaming, or was aborted before
    // reporting usage) clears the rate rather than leaving the previous response's as the
    // latest; a positive output too short to time (one delta) keeps it.
    if (r) { toks = r.toks; toksFloor = r.floor; }
    else if (!firstDelta || !(usage?.output > 0)) { toks = undefined; toksFloor = false; }
    if (!firstDelta) ttft = undefined;   // nothing streamed: no first token to time either
    firstDelta = 0;
    if (prompted(usage)) liveTouch.set(mkey, end);
    refresh(ctx);
  });
  // A warming refresh keeps the cache alive once it succeeds (see warmCtx). ponytail: pi's
  // own decision is read here; a later extension that overrides it to "stop" only costs
  // 60 s of one-per-second session reads.
  pi.on("cache_warming_decision", async (e, ctx) => {
    if (live && e.action === "warm") { warmCtx = ctx; warmSince = Date.now(); }
  });
  pi.on("session_shutdown", async () => { warmCtx = undefined; quota.dispose(); if (ticker) clearInterval(ticker); });
}

