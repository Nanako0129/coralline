// coralline for pi — replaces pi's footer with the coralline bar.
// Install: pi install git:github.com/Nanako0129/coralline
// Reads the same ~/.claude/coralline.conf (and theme) as the Claude Code statusline.
//
// Data flow: event handlers gather State (git, usage totals, context, quota) and
// ask for a redraw; render() is synchronous and only formats what is cached, so
// the footer never forks or blocks a frame.

import { execFile } from "node:child_process";
import { existsSync, readFileSync, statSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { homedir } from "node:os";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { truncateToWidth } from "@earendil-works/pi-tui";
import { loadConf, resolveConf, type Conf } from "./config.ts";
import { createQuota } from "./quota.ts";
import { parseGitStatus, render, words, type State } from "./render.ts";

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

export default function coralline(pi: ExtensionAPI) {
  let conf: Conf = resolveConf({});
  let requestRender = () => {};
  let ticker: ReturnType<typeof setInterval> | undefined;
  let gitBusy = false, gitAgain = false;
  let startMs = 0;
  let provider: string | undefined;
  // render.ts works in "/" paths; native Windows hands over C:\Users\... (and often no HOME).
  const slash = (p: string) => (process.platform === "win32" ? p.replace(/\\/g, "/") : p);
  const st: Omit<State, "now" | "width"> = { home: slash(process.env.HOME || homedir()), cwd: "" };

  const quota = createQuota(() => requestRender());
  const listed = () => words([conf.VL_HEAD_SEGMENTS, conf.VL_SEGMENTS, conf.VL_SEGMENTS2, conf.VL_SEGMENTS3].join(" "));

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
    st.cost = cost;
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
      ticker = setInterval(requestRender, 1000);
      ticker.unref?.();
      return {
        dispose() { unsub(); if (ticker) clearInterval(ticker); requestRender = () => {}; },
        invalidate() {},
        render(width: number): string[] {
          const now = Date.now();
          const q = quota.get(provider);   // in-memory; fetches happen in event handlers
          const lines = render(conf, { ...st, ...q, now: now / 1000, width, durationMs: startMs ? now - startMs : undefined });
          // Other extensions' setStatus() texts, as pi's own footer shows them.
          const statuses = [...footerData.getExtensionStatuses().entries()]
            .sort(([a], [b]) => a.localeCompare(b))
            .map(([, t]) => t.replace(/[\r\n\t]/g, " ").replace(/ +/g, " ").trim());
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
  on("session_tree", refresh);
  on("agent_end", (ctx) => {
    refresh(ctx);
    void refreshGit(ctx.cwd);
    quota.refresh(ctx, conf.VL_PI_QUOTA === "1");
  });
  pi.on("session_shutdown", async () => { quota.dispose(); if (ticker) clearInterval(ticker); });
}

