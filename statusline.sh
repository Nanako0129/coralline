#!/usr/bin/env bash
# coralline — a configurable, Powerlevel10k-inspired statusline for Claude Code
# https://github.com/Nanako0129/coralline
# Visual style is a tribute to https://github.com/romkatv/powerlevel10k
#
# Design goals:
#   * Minimal process spawning per render — helpers return via globals
#     (printf -v) instead of $(...) subshells, so it stays cheap even under
#     Git Bash on Windows, where fork() is emulated and expensive.
#   * One jq call, one git call. Pure bash arithmetic (no bc). Exception, opt-in:
#     with `toks` or `ttft` listed, the render that closes a response (and at most
#     two retries while the transcript catches up) adds one tail and one jq.
#   * Works on macOS bash 3.2 and Linux/Windows (Git Bash) bash 4+/5.
#   * Everything themeable via ~/.claude/coralline.conf (sourced bash)
#
# Requires: jq, and a Nerd Font terminal unless VL_ASCII=1

# --subagent: speak Claude Code's subagentStatusLine protocol instead — one
# {"id","content"} JSON line per agent-panel row (see the branch after the
# render helpers). Everything else (config, theme, helpers) is shared.
SUBAGENT_MODE=0
[ "${1:-}" = "--subagent" ] && SUBAGENT_MODE=1

# -d '' reads until NUL (i.e. all of stdin, like cat) without forking.
# -t 5 prevents zombie bash on MSYS2 where pipe EOF may never arrive.
read -t 5 -r -d '' input || true

# ── Defaults (every value can be overridden by the config file) ──────────────
VL_STYLE="pill"                 # pill: powerline pills · lean: flat text · classic: lean on a dark bar
VL_LEAN_SEP=""                  # lean only — extra text between segments, e.g. "·"
VL_LEAN_BG=""                   # lean only — one uniform background behind the whole
                                # row ("R,G,B" or a 256 index); empty = none. Gives the
                                # p10k "classic" look: a dark bar with colored text.
VL_LEAN_CAP_R=""                # lean only — trailing cap glyph drawn in the VL_LEAN_BG
                                # colour to bevel the bar into the terminal (p10k's end
                                # separator, e.g. $''); needs VL_LEAN_BG, empty = flat
VL_LEAN_CAP_L=""                # lean only — leading cap glyph: the left-facing
                                # mirror of VL_LEAN_CAP_R at the bar's start; needs
                                # VL_LEAN_BG, empty = flat (stock p10k classic: flat)
VL_LEAN_FG=""                   # lean only — replaces VL_FG_TEXT (gauge/status inks keep
                                # theirs); empty = each segment's accent
VL_LAYOUT="fixed"               # fixed: one line per VL_SEGMENTS* var
                                # auto:  single line, wraps when the window is narrow
VL_MAX_LINES=3                  # auto only — wrap into at most this many lines
VL_WRAP_MARGIN=4                # auto only — keep this many columns free on the right.
                                # 4 covers Claude Code's full-width L/R padding (2 cols each)
VL_SEGMENTS="dir git model ctx limit5h limit7d cost clock"
VL_SEGMENTS2=""                 # fixed only — optional second line
VL_SEGMENTS3=""                 # fixed only — optional third line
VL_HEAD_SEGMENTS=""             # either layout — segments drawn on a line of their own
                                # above the rest (e.g. "relay"); not counted in
                                # VL_MAX_LINES, and skipped when all of them hide
VL_BAR_WIDTH=5
VL_BAR_FILL="▰"
VL_BAR_EMPTY="▱"
# Segment glyphs. These four are plain Unicode, not Nerd Font PUA icons, so a
# font that lacks them leaves the substitution to the terminal's own fallback —
# which may land on a glyph wider than one cell and shove the rest of the row
# out of alignment (#47). Override with characters your terminal font carries.
VL_CTX_GLYPH="⬡"                # glyph for the ctx segment (main bar and subagent rows)
VL_PROJECT_GLYPH="⬢"            # glyph for the project segment
VL_CACHE_GLYPH="⛁"              # glyph for the cache segment
VL_CLOCK="12h"                  # 12h | 24h | off
VL_CLOCK_SECONDS=1
VL_PATH_DEPTH=4                 # collapse paths deeper than this
VL_DISPLAY_HOME=""              # dir segment: shorten this path prefix to ~ instead of $HOME (empty = $HOME)
VL_NAME_MAX=0                   # max chars for project/git names before … truncation (0 = off)
VL_COST_DECIMALS=2
VL_CTX_ALWAYS_SHOW=0            # 1 = show an empty valid context window as 0%
VL_CTX_CACHE_TOKENS=1           # 0 = hide cr:/cw: cache token counts in the ctx pill
VL_COST_ALWAYS_SHOW=0            # 1 = show a missing valid cost as $0.00
VL_MODEL_STRIP_EFFORT=0         # 1 = strip trailing " (low|medium|high|xhigh|max)" from model name
VL_WARN_PCT=50                  # percentage thresholds for bar colors
VL_HOT_PCT=75
VL_ASCII=0                      # 1 = no Nerd Font glyphs (plain colored blocks)
VL_FLOAT=0                      # 1 = also write a plain-text readout to VL_FLOAT_FILE (bring your own carrier)
VL_FLOAT_SEGMENTS="model ctx cost"  # segments rendered into the float line (plain text: keep color-driven limit warnings inline)
VL_FLOAT_SEP="  ·  "            # separator between float segments (plain text, no color)
# Base for every cross-session store below. Follows CLAUDE_CONFIG_DIR so two
# Claude config dirs keep separate burn/limit state instead of overwriting each
# other; unset (the common case) it is the historical $HOME/.claude/coralline.
CORALLINE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/coralline"
VL_FLOAT_FILE="$CORALLINE_DIR/float.txt"
VL_NOCOLOR=0                    # internal: fg()/bg() emit nothing when 1 (plain-text path)

# ── Subagent panel rows (--subagent mode) ────────────────────────────────────
VL_SUB_SEGMENTS="name model ctx elapsed"  # panel-row segment list (subseg_*)
VL_BG_SUB_MODEL=""              # panel-row colors; empty → fall back to the
VL_BG_SUB_CTX=""                #   main-bar counterparts (model/ctx/duration)
VL_BG_SUB_ELAPSED=""
VL_BG_SUB_EFFORT=""            #   (effort → VL_BG_EFFORT)
# subseg_name tints the label by task status out of the main VL_FG_* palette,
# which is tuned for the gauge segments' dark backgrounds. On a light name pill
# those colors wash out (down to 1.0:1), so the pill takes that same dark ground
# and the statuses get their own inks:
#   VL_BG_SUB_NAME   name pill ground      VL_FG_SUB_TEXT  running
#   VL_FG_SUB_OK     completed             VL_FG_SUB_HOT   failed
#   VL_FG_SUB_DIM    queued / unknown
# They are left unset here rather than blank on purpose: the stock defaults are
# applied after the config loads, and only when the palette is still the built-in
# one (see below), so a custom theme that predates these knobs keeps falling back
# to its own colors. Empty → the VL_BG_DIR / VL_FG_* counterpart, the light pill.
# Unset rather than blank means an inherited environment value would read as a
# deliberate config, so clear them (and the theme-candidate names) first. Every
# other VL_* above is assigned outright, which already isolates it from the env.
unset VL_BG_SUB_NAME VL_FG_SUB_TEXT VL_FG_SUB_OK VL_FG_SUB_HOT VL_FG_SUB_DIM \
      _VL_SUB_BG_NAME _VL_SUB_FG_TEXT _VL_SUB_FG_OK _VL_SUB_FG_HOT _VL_SUB_FG_DIM \
      _VL_SUB_FP _VL_SUB_BAR

# ── Burn-rate segment (range-to-empty) ───────────────────────────────────────
# Opt in by adding `burn` to VL_SEGMENTS*; the sampler below runs only then.
CORALLINE_BURN_WINDOW=600       # recent-slope lookback for 5h, seconds
VL_BURN_GLYPH="↗"               # plain-Unicode, arrow family (kept in VL_ASCII)
VL_BG_BURN=""                   # empty → inherits VL_BG_5H at the use site
BURN_FILE="${CORALLINE_BURN_FILE:-$CORALLINE_DIR/burn-5h.tsv}"
BURN_TRIM=1500                  # internal: max rows kept in the sample file
BURN_SLACK=500                  # internal: rows past BURN_TRIM tolerated before a trim rewrite.
                                # Batches the steady-state trim: at the cap, appends land for
                                # ~BURN_SLACK seconds before one render rewrites, instead of every
                                # render rewriting every second. 3000+1000 (both maxima) stays below
                                # the reader's 4096-row parse window, so a store past that window
                                # always satisfies the trim condition and is healed from its tail.

# Cross-session limit sync (opt-in). Claude Code only re-renders a session's
# statusline on activity, and the rate-limit % in each render's JSON is that
# session's last-seen snapshot, so a session that has not caught up to the next
# window shows a stale one. With this on, every render records its 5h/7d
# (reset, pct) to a small per-host store, and a session that has no valid reading
# of its own — no rate_limits in the payload, or a window that has already
# elapsed — displays the newest window any session recorded. A session WITH a
# valid reading always shows its own: the percentage can legitimately fall inside
# one window (upstream reset, plan upgrade) and no other session's snapshot is
# better evidence about it. It cannot refresh a session that is not redrawing at
# all (that is a Claude Code limit).
# The store is a directory-set (see rl_sample/rl_latest), race-free by design.
VL_LIMIT_SYNC=0
RL5H_FILE="${CORALLINE_RL5H_FILE:-$CORALLINE_DIR/limit-5h.tsv}"
RL7D_FILE="${CORALLINE_RL7D_FILE:-$CORALLINE_DIR/limit-7d.tsv}"
# Per-window ceilings for the sentinel guard (#32): a reset further out than its
# window can possibly be is corrupt (e.g. sample-input.json's 2030 value) and must
# never become the high-water. Kept per window because a stale 5h value a couple of
# days out would clear a shared 7d-sized bound, so the 5h path needs its own.
RL_MAX_5H=$(( 6 * 3600 ))       # internal: 5h window resets within ~5h (6h = +1h skew margin)
RL_MAX_7D=$(( 8 * 86400 ))      # internal: 7d window resets within 7d (8d = +1d skew margin)

# Powerline glyphs (printf -v keeps these fork-free; cleared when VL_ASCII=1)
printf -v VL_CAP_L '\xee\x82\xb6'   # U+E0B6 left rounded cap
printf -v VL_CAP_R '\xee\x82\xb4'   # U+E0B4 right rounded cap
printf -v VL_SEP   '\xee\x82\xb0'   # U+E0B0 segment separator

# Default theme: claude-coral (steel blue · mauve · Claude coral)
VL_BG_DIR="81,166,199"
VL_BG_PROJECT=""               # optional; falls back to VL_BG_DIR when empty
VL_BG_GIT_OK=65
VL_BG_STASH=""                 # optional; falls back to VL_BG_GIT_OK when empty
VL_BG_RELAY=""                 # optional; falls back to VL_BG_STYLE when empty (not
                               # VL_BG_MODEL or VL_BG_EFFORT: relay sits between them)
VL_BG_FABLE=""                 # optional; falls back to VL_BG_7D when empty
VL_RELAY_PREVIEW=""            # internal: provider the wizard preview shows for relay
VL_FABLE_PREVIEW=""            # internal: percent the wizard preview shows for fable
VL_RELAY_LIMITS=0              # 1 = limit5h/limit7d take this session's own windows
                               # from model-relay's limits file while the payload
                               # has none yet (a session just started or resumed)
VL_RELAY_MODEL=0               # 1 = model/effort show model-relay's active model and
                               # effort for non-Claude routes (Bash renderer only)
VL_RELAY_ISOLATE=0             # 1 = on non-Claude model-relay routes, hide Claude's
                               # client-side cost and isolate limit5h/limit7d/fable/burn
                               # from Claude's windows (acp-gemini*/agy-gemini* reads the
                               # agy-gemini synced stores; other providers hide)
VL_BG_GIT_DIRTY=130
VL_BG_MODEL=173
VL_BG_CTX=238
VL_BG_5H=237
VL_BG_7D=236
VL_BG_COST="212,125,145"
VL_BG_CLOCK="70,80,110"
VL_BG_LINES=240
VL_BG_STYLE=96
VL_BG_DURATION=60
VL_BG_EFFORT=141
VL_BG_NODE=""                   # optional; falls back to VL_BG_MODEL when empty
VL_BG_PYTHON=""                 # optional; falls back to VL_BG_MODEL when empty
VL_BG_CACHE=""                  # optional; falls back to VL_BG_CTX when empty
VL_BG_TOKS=""                   # optional; falls back to VL_BG_CTX when empty
VL_BG_TTFT=""                   # optional; falls back to VL_BG_CTX when empty
VL_BG_SUBAGENTS=""              # optional; falls back to VL_BG_DURATION when empty
VL_VIM_STYLE="short"            # vim segment label: short (N/I/V) | full (NORMAL/INSERT/VISUAL)
VL_BG_VIM_NORMAL=""             # optional; falls back to VL_BG_DIR when empty
VL_BG_VIM_INSERT=""             # optional; falls back to VL_BG_GIT_OK when empty
VL_BG_VIM_VISUAL=""             # optional; falls back to VL_BG_COST when empty (VL_BG_STYLE is also relay's)
VL_BG_BAR=""                   # classic style only — the uniform bar behind the whole
                               # row ("R,G,B" or a 256 index); empty → p10k's 238.
                               # An explicit VL_LEAN_BG overrides it.
printf -v VL_NODE_GLYPH '\xee\x9c\x98'   # U+E718 Nerd Font node glyph (word in VL_ASCII)
printf -v VL_PY_GLYPH   '\xee\x9c\xbc'   # U+E73C Nerd Font python glyph (word in VL_ASCII)
printf -v VL_TOKS_GLYPH '\xef\x83\xa4'   # U+F0E4 Nerd Font tachometer (dropped in VL_ASCII)
printf -v VL_TTFT_GLYPH '\xef\x89\x91'   # U+F251 Nerd Font hourglass-start (word in VL_ASCII)
VL_RUNTIME_PROBE=0              # node/python: 1 = also detect via `node`/`python3`
                               # on PATH when no pin file (forks per render; off by default)
VL_GIT_CACHE_TTL=0              # seconds to reuse `git status` per cwd (0 = off: one git fork
                               # per render). Cached in CORALLINE_DIR/git/; marks lag the
                               # working tree by up to this many seconds.

VL_FG_TEXT=231
VL_FG_DIM=245
VL_FG_OK=114
VL_FG_WARN=179
VL_FG_HOT=167

# Canonical integer-knob parse (mirrors PS1's Get-BoundedInt): the raw value
# must match ^[0-9]{1,L}$ (no sign, no whitespace, no exponent), is read as
# decimal (10# forces base 10 so a leading zero never reads as octal), and
# must lie in [min, max]; anything else takes the fallback. printf -v writes
# through a caller-named global — no $(...) subshell, no fork.
knob_bounded() {  # $1=raw $2=maxlen $3=min $4=max $5=fallback $6=out-var
  local raw="$1" len="$2" min="$3" max="$4" fb="$5" var="$6" n
  case "$raw" in
    # Listed, not a 0-9 range: a range follows the locale's collation, and a
    # non-ASCII digit reaching 10# below aborts the whole render.
    (''|*[!0123456789]*) printf -v "$var" '%s' "$fb"; return ;;
  esac
  if [ "${#raw}" -gt "$len" ]; then printf -v "$var" '%s' "$fb"; return; fi
  n=$((10#$raw))
  if [ "$n" -lt "$min" ] || [ "$n" -gt "$max" ]; then printf -v "$var" '%s' "$fb"
  else printf -v "$var" '%s' "$n"; fi
}

# Applies knob_bounded to every integer knob, then the HOT<WARN reset — called
# once, right after the config (and any theme it sources) has run and before
# any consumer reads these knobs. Replaces the three ad-hoc checks that used
# to live inside state_gate (BURN_WINDOW, BURN_TRIM, BURN_SLACK), which only
# ran when a burn/limit segment was active. A single function (rather than
# bare top-level statements) so tests can extract and drive it directly.
knob_validate_all() {
  knob_bounded "$VL_BAR_WIDTH"          2 0   64    5 VL_BAR_WIDTH
  knob_bounded "$VL_PATH_DEPTH"         3 1   256   4 VL_PATH_DEPTH
  knob_bounded "$VL_NAME_MAX"           4 0   4096  0 VL_NAME_MAX
  knob_bounded "$VL_COST_DECIMALS"      1 0   9     2 VL_COST_DECIMALS
  knob_bounded "$VL_WARN_PCT"           3 0   100   50 VL_WARN_PCT
  knob_bounded "$VL_HOT_PCT"            3 0   100   75 VL_HOT_PCT
  knob_bounded "$VL_MAX_LINES"          2 1   64    3 VL_MAX_LINES
  knob_bounded "$VL_GIT_CACHE_TTL"      4 0   3600  0 VL_GIT_CACHE_TTL
  knob_bounded "$VL_WRAP_MARGIN"        5 0   32767 4 VL_WRAP_MARGIN
  knob_bounded "$CORALLINE_BURN_WINDOW" 5 60  86400 600  CORALLINE_BURN_WINDOW
  knob_bounded "$BURN_TRIM"             4 1   3000  1500 BURN_TRIM
  knob_bounded "$BURN_SLACK"            4 0   1000  500  BURN_SLACK
  # Same cross-knob rule as PS1 (statusline.ps1, right after its own
  # Get-BoundedInt calls): an inverted pair resets both to their defaults,
  # not just one.
  if [ "$VL_HOT_PCT" -lt "$VL_WARN_PCT" ]; then
    VL_WARN_PCT=50
    VL_HOT_PCT=75
  fi
}

# ── Load user config ─────────────────────────────────────────────────────────
VL_CONF="${CORALLINE_CONFIG:-$HOME/.claude/coralline.conf}"
# Fingerprint of the palette subseg_name draws with, so a config that retinted any
# of it is not mistaken for the stock one. The bar knobs are checked separately
# below, because they only matter in the styles that actually paint a bar.
_VL_STOCK="$VL_BG_DIR|$VL_FG_TEXT|$VL_FG_OK|$VL_FG_HOT|$VL_FG_DIM"
_VL_STOCK_BAR="$VL_BG_BAR|$VL_LEAN_BG"
[ -f "$VL_CONF" ] && . "$VL_CONF"
knob_validate_all

# Subagent name pill. Its colors have to be resolved here, after the whole config
# has run, because they are only safe while the palette they were solved against
# is still intact. A theme publishes candidates as _VL_SUB_* plus _VL_SUB_FP, the
# palette fingerprint as that theme left it; with no theme sourced the built-in
# palette is claude-coral's, so _VL_STOCK and claude-coral's candidates apply.
# Either way, adopt them only if nothing later retinted the palette. Retinting it
# (a p10k import appends VL_BG_* overrides after sourcing a theme, and configs
# survive upgrades) would strand a dark ink on the dark pill: `. claude-coral.conf`
# followed by VL_FG_OK="0,0,0" renders completed at 2.16:1, where the light pill
# it replaced was fine. When that holds these stay unset and subseg_name falls
# back to the config's own VL_BG_DIR / VL_FG_*, exactly as before this knob
# existed. An explicit value always wins, and an explicit empty string restores
# the light pill.
#
# Four more ways the ground stops being the one they were solved against, each
# bowing out for the same reason:
#   * bare lean (VL_STYLE="lean", no VL_LEAN_BG) paints no segment background at
#     all, so the label takes the segment's accent on the terminal's own
#     background, which no palette can predict
#   * lean/classic paint the row on the uniform bar rather than the pill, so a bar
#     the candidates were not tuned for disqualifies them; in pill style the bar
#     is inert and is not consulted, so a leftover VL_BG_BAR cannot disable this
#   * VL_LEAN_FG forces the row's text colour, and that request outranks a
#     status ink resolved here (the lean block below assigns it to VL_FG_TEXT)
#   * an explicit VL_BG_SUB_NAME is a ground of the user's choosing, so the inks
#     go back to the main palette rather than assuming this one
_VL_SUB_OK=1
[ -n "${VL_BG_SUB_NAME+s}" ] && _VL_SUB_OK=""
[ -n "${VL_LEAN_FG:-}" ] && _VL_SUB_OK=""
case "$VL_STYLE" in
  (lean)
    [ -z "$VL_LEAN_BG" ] && _VL_SUB_OK=""
    [ "$VL_BG_BAR|$VL_LEAN_BG" = "${_VL_SUB_BAR-$_VL_STOCK_BAR}" ] || _VL_SUB_OK=""
  ;;
  (classic)
    [ "$VL_BG_BAR|$VL_LEAN_BG" = "${_VL_SUB_BAR-$_VL_STOCK_BAR}" ] || _VL_SUB_OK=""
  ;;
esac
if [ -n "$_VL_SUB_OK" ] \
   && [ "$VL_BG_DIR|$VL_FG_TEXT|$VL_FG_OK|$VL_FG_HOT|$VL_FG_DIM" = "${_VL_SUB_FP-$_VL_STOCK}" ]; then
  VL_BG_SUB_NAME="${VL_BG_SUB_NAME-${_VL_SUB_BG_NAME-68,68,68}}"    # VL_BG_CTX 238 as RGB
  VL_FG_SUB_TEXT="${VL_FG_SUB_TEXT-${_VL_SUB_FG_TEXT-255,255,255}}" # running (9.74)
  VL_FG_SUB_OK="${VL_FG_SUB_OK-${_VL_SUB_FG_OK-}}"                  # completed (5.61, falls through)
  VL_FG_SUB_HOT="${VL_FG_SUB_HOT-${_VL_SUB_FG_HOT-231,157,157}}"    # failed (4.50)
  VL_FG_SUB_DIM="${VL_FG_SUB_DIM-${_VL_SUB_FG_DIM-177,177,177}}"    # queued / unknown (4.54)
fi

if [ "$VL_ASCII" = "1" ]; then
  VL_CAP_L="" ; VL_CAP_R="" ; VL_SEP=""
  VL_BAR_FILL="#" ; VL_BAR_EMPTY="-"
  VL_NODE_GLYPH="node" ; VL_PY_GLYPH="py"
  VL_TOKS_GLYPH=""                # the pill already says tok/s; no word needed
  VL_TTFT_GLYPH="ttft"            # a bare "2.4s" would not say what it measures
fi

# Classic style: Powerlevel10k's stock "Classic" preset — lean rendering on one
# uniform dark bar (VL_BG_BAR, default p10k 238) with a solid trailing cap (VL_SEP,
# p10k's U+E0B0). It is lean plus those two structural defaults, so resolve it here.
# Placement matters: after the VL_ASCII block (so in ASCII mode VL_SEP is already
# cleared → the cap stays empty but the bar still paints) and before the lean block
# (so lean rendering then fires). The := chain lets an explicit VL_LEAN_BG /
# VL_LEAN_CAP_R win. Pure parameter expansion, run once — the render path stays
# fork-free.
if [ "$VL_STYLE" = "classic" ]; then
  VL_STYLE="lean"
  : "${VL_LEAN_BG:=${VL_BG_BAR:-238}}"
  : "${VL_LEAN_CAP_R:=$VL_SEP}"
fi

# Lean style: no caps and no per-segment pills; each segment's VL_BG_* becomes its
# text accent color (an empty VL_FG_TEXT lets text inherit that accent). VL_LEAN_BG
# can still paint one uniform background behind the row (the p10k "classic" look).
if [ "$VL_STYLE" = "lean" ]; then
  VL_CAP_L="" ; VL_CAP_R=""
  VL_FG_TEXT="${VL_LEAN_FG:-}"
fi

# Current epoch, computed once. printf %(...)T is a fork-free builtin on
# bash 4.2+ (incl. Git Bash); fall back to a single date call on macOS 3.2, which
# also brings the clock texts now_strftime needs there.
_NOW_24="" _NOW_12=""
printf -v NOW '%(%s)T' -1 2>/dev/null || {
  NOW=$(LC_ALL=C exec date '+%s|%H:%M:%S|%I:%M:%S %p')
  _NOW_12="${NOW##*|}"; _NOW_24="${NOW#*|}"; _NOW_24="${_NOW_24%|*}"; NOW="${NOW%%|*}"
}

# ── ANSI primitives ──────────────────────────────────────────────────────────
R=$'\033[0m'
BOLD=$'\033[1m'
NORM=$'\033[22m'

# fg/bg set $_FG / $_BG to an ANSI escape (no subshell). Accept a 256-color
# index, a "R,G,B" true-color triple, or empty (→ empty string, inherit color).
fg() {
  if [ "$VL_NOCOLOR" = "1" ]; then _FG=""; return; fi
  if [ -z "$1" ]; then _FG=""; return; fi
  if [ "${1#*,}" != "$1" ]; then
    local IFS=','; set -- $1; printf -v _FG '\033[38;2;%s;%s;%sm' "$1" "$2" "$3"
  else printf -v _FG '\033[38;5;%sm' "$1"; fi
}
bg() {
  if [ "$VL_NOCOLOR" = "1" ]; then _BG=""; return; fi
  if [ -z "$1" ]; then _BG=""; return; fi
  if [ "${1#*,}" != "$1" ]; then
    local IFS=','; set -- $1; printf -v _BG '\033[48;2;%s;%s;%sm' "$1" "$2" "$3"
  else printf -v _BG '\033[48;5;%sm' "$1"; fi
}

# ── Helpers (all return via a global, never via $() ) ─────────────────────────
make_bar() {  # → _BAR ; $1=pct $2=width
  local pct="${1:-0}" width="${2:-$VL_BAR_WIDTH}" i filled
  _BAR=""
  [ "$pct" -lt 0 ] 2>/dev/null && pct=0
  filled=$(( (pct * width + 50) / 100 ))
  [ "$filled" -lt 0 ] && filled=0
  [ "$filled" -gt "$width" ] && filled=$width
  for ((i=0; i<filled; i++));     do _BAR="${_BAR}${VL_BAR_FILL}";  done
  for ((i=filled; i<width; i++)); do _BAR="${_BAR}${VL_BAR_EMPTY}"; done
}

# 1234 → 1.2k · 1234567 → 1.2M (integer math only) → _TOK
fmt_tok() {
  local n="${1:-0}"
  case "$n" in (''|*[!0-9]*) _TOK="$n"; return ;; esac
  if   [ "$n" -ge 1000000 ]; then printf -v _TOK '%d.%dM' $((n/1000000)) $(((n%1000000)/100000))
  elif [ "$n" -ge 1000 ];    then printf -v _TOK '%d.%dk' $((n/1000))    $(((n%1000)/100))
  else _TOK="$n"; fi
}

# Canonical UTC ISO timestamp → _EP, using pure integer date math. Returns 1 for
# every non-canonical or calendar-invalid value; callers decide whether to fall
# back to the platform date command.
iso_epoch() {
  local t="$1" s tm Y Mo D H Mi S yy era yoe doy doe days dim
  case "$t" in (*T*) ;; (*) return 1 ;; esac
  tm="${t#*T}"
  case "$tm" in (*[+-]*) return 1 ;; esac
  s="${t%Z}" ; s="${s%%.*}"              # drop trailing Z and any fraction
  case "$s" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]) ;;
    *) return 1 ;;
  esac
  # Fixed offsets are safe now that the exact shape is confirmed. 10# forces
  # base-10 so a leading zero (08, 09) is not read as octal.
  Y=$((10#${s:0:4})); Mo=$((10#${s:5:2})); D=$((10#${s:8:2}))
  H=$((10#${s:11:2})); Mi=$((10#${s:14:2})); S=$((10#${s:17:2}))
  dim=31                                    # days in month, for range validation
  case $Mo in
    4|6|9|11) dim=30 ;;
    2) dim=$(( (Y % 4 == 0 && (Y % 100 != 0 || Y % 400 == 0)) ? 29 : 28 )) ;;
  esac
  [ "$Mo" -ge 1 ] && [ "$Mo" -le 12 ] && [ "$D" -ge 1 ] && [ "$D" -le "$dim" ] \
    && [ "$H" -le 23 ] && [ "$Mi" -le 59 ] && [ "$S" -le 59 ] || return 1
  yy=$(( Y - (Mo <= 2) ))                   # days-from-civil (Howard Hinnant), UTC
  era=$(( (yy >= 0 ? yy : yy - 399) / 400 ))
  yoe=$(( yy - era * 400 ))
  doy=$(( (153 * (Mo + (Mo > 2 ? -3 : 9)) + 2) / 5 + D - 1 ))
  doe=$(( yoe * 365 + yoe / 4 - yoe / 100 + doy ))
  days=$(( era * 146097 + doe - 719468 ))
  _EP=$(( days * 86400 + H * 3600 + Mi * 60 + S ))
}

# Accepts epoch seconds (with or without decimals) or an ISO 8601 timestamp → _EP.
# Claude Code sends rate-limit resets_at as ISO UTC ("…Z"). The common shape is
# parsed fork-free by iso_epoch; non-standard or impossible values retain the old
# platform-date fallback so main-statusline behavior stays byte-compatible.
to_epoch() {
  local t="$1" s
  [ -z "$t" ] && return 1
  case "$t" in
    *T*)
      iso_epoch "$t" && return 0
      _EP=$(date -u -d "$t" +%s 2>/dev/null) && return 0
      s="${t%%[.+]*}" ; s="${s%Z}"
      _EP=$(date -ju -f '%Y-%m-%dT%H:%M:%S' "$s" +%s 2>/dev/null) && return 0
      return 1 ;;
    *[0-9]*) _EP="${t%%.*}" ; return 0 ;;
    *) return 1 ;;
  esac
}

fmt_countdown() {  # → _CD ("" if no/expired input handled by caller); $1=resets_at
  local diff d h m
  _CD=""
  to_epoch "$1" || return 0
  diff=$(( _EP - NOW ))
  if [ "$diff" -le 0 ]; then _CD="now"; return; fi
  d=$(( diff / 86400 )); h=$(( (diff % 86400) / 3600 )); m=$(( (diff % 3600) / 60 ))
  if   [ "$d" -gt 0 ]; then printf -v _CD '%dd%02dh' "$d" "$h"
  elif [ "$h" -gt 0 ]; then printf -v _CD '%dh%02dm' "$h" "$m"
  else                      printf -v _CD '%dm' "$m"; fi
}

fmt_duration() {  # → _DUR ; $1=ms $2=include seconds
  local ms="${1:-0}" s h m sec
  s=$(( ms / 1000 )); h=$(( s / 3600 )); m=$(( (s % 3600) / 60 )); sec=$(( s % 60 ))
  if [ "${2:-0}" = "1" ]; then
    if   [ "$h" -gt 0 ]; then printf -v _DUR '%dh%02dm%02ds' "$h" "$m" "$sec"
    elif [ "$m" -gt 0 ]; then printf -v _DUR '%dm%02ds' "$m" "$sec"
    else                      printf -v _DUR '%ds' "$s"; fi
  elif [ "$h" -gt 0 ]; then printf -v _DUR '%dh%02dm' "$h" "$m"
  elif [ "$m" -gt 0 ]; then printf -v _DUR '%dm' "$m"
  else                      printf -v _DUR '%ds' "$s"; fi
}

fmt_eta() {  # → _ETA ; $1=seconds (mirrors fmt_countdown's d/h/m formatting)
  local s="${1:-0}" d h m
  d=$(( s / 86400 )); h=$(( (s % 86400) / 3600 )); m=$(( (s % 3600) / 60 ))
  if   [ "$d" -gt 0 ]; then printf -v _ETA '%dd%02dh' "$d" "$h"
  elif [ "$h" -gt 0 ]; then printf -v _ETA '%dh%02dm' "$h" "$m"
  else                      printf -v _ETA '%dm' "$m"; fi
}

# ── Mutable Bash burn / limit state ───────────────────────────────────────────
# Bash owns the validated TSV history and compact limit directory sets. The
# native immutable burn directory remains a separate, ignored namespace.
state_pct() {  # → _SP_MILLI _SP_CANON; strict raw decimal, ties-to-even at .001
  local raw="$1" whole frac six keep rest milli LC_ALL=C
  _SP_MILLI=""; _SP_CANON=""
  [ "${#raw}" -le 10 ] || return 1
  [[ "$raw" =~ ^(0|[1-9][0-9]?|100)(\.([0-9]{1,6}))?$ ]] || return 1
  whole="${BASH_REMATCH[1]}"; frac="${BASH_REMATCH[3]}"
  if [ "$whole" = 100 ]; then
    case "$frac" in (*[!0]*) return 1 ;; esac
  fi
  six="${frac}000000"; six="${six:0:6}"
  keep=${six:0:3}; rest=${six:3:3}
  milli=$(( 10#$whole * 1000 + 10#$keep ))
  if [ $(( 10#$rest )) -gt 500 ] || { [ $(( 10#$rest )) -eq 500 ] && [ $(( milli % 2 )) -eq 1 ]; }; then
    milli=$(( milli + 1 ))
  fi
  [ "$milli" -le 100000 ] || return 1
  _SP_MILLI=$milli
  printf -v _SP_CANON '%03d.%03d' $(( milli / 1000 )) $(( milli % 1000 ))
}

state_epoch() {  # → _SE_VALUE _SE_PAD; $1=strict epoch $2=width (10 or 12)
  local raw="$1" width="$2" value
  _SE_VALUE=""; _SE_PAD=""
  case "$width" in (10|12) ;; (*) return 1 ;; esac
  [ "${#raw}" -le "$width" ] || return 1
  case "$raw" in (0|[1-9][0-9]*) ;; (*) return 1 ;; esac
  case "$raw" in (*[!0-9]*) return 1 ;; esac
  value=$(( 10#$raw ))
  [ "$value" -ge 0 ] && [ "$value" -le 253402300799 ] || return 1
  [ "$width" != 10 ] || [ "$value" -le 9999999999 ] || return 1
  _SE_VALUE=$value
  printf -v _SE_PAD "%0${width}d" "$value"
}

state_payload_epoch() {  # → _SE_*; canonical ISO UTC or strict epoch only
  local raw="$1" width="$2" LC_ALL=C
  [ "${#raw}" -le 27 ] || return 1
  case "$raw" in
    (*T*)
      [[ "$raw" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?Z$ ]] || return 1
      iso_epoch "$raw" || return 1
      state_epoch "$_EP" "$width"
      ;;
    (*) state_epoch "$raw" "$width" ;;
  esac
}

state_round_even() {  # → _RE; exact nonnegative rational midpoint-to-even
  local n="$1" d="$2" q r twice
  _RE=0
  [ "$d" -gt 0 ] || return 1
  q=$(( n / d )); r=$(( n % d )); twice=$(( r * 2 ))
  if [ "$twice" -gt "$d" ] || { [ "$twice" -eq "$d" ] && [ $(( q % 2 )) -eq 1 ]; }; then
    q=$(( q + 1 ))
  fi
  _RE=$q
}

state_rate10() {  # → _RATE10; $1=scaled numerator $2=denominator
  local scaled
  state_round_even "$1" "$2" || { _RATE10="0.0000000000"; return 1; }
  scaled=$_RE
  printf -v _RATE10 '%d.%010d' $(( scaled / 10000000000 )) $(( scaled % 10000000000 ))
}

state_drive_lower() {  # → _SDL
  case "$1" in
    (A|a) _SDL=a ;; (B|b) _SDL=b ;; (C|c) _SDL=c ;; (D|d) _SDL=d ;;
    (E|e) _SDL=e ;; (F|f) _SDL=f ;; (G|g) _SDL=g ;; (H|h) _SDL=h ;;
    (I|i) _SDL=i ;; (J|j) _SDL=j ;; (K|k) _SDL=k ;; (L|l) _SDL=l ;;
    (M|m) _SDL=m ;; (N|n) _SDL=n ;; (O|o) _SDL=o ;; (P|p) _SDL=p ;;
    (Q|q) _SDL=q ;; (R|r) _SDL=r ;; (S|s) _SDL=s ;; (T|t) _SDL=t ;;
    (U|u) _SDL=u ;; (V|v) _SDL=v ;; (W|w) _SDL=w ;; (X|x) _SDL=x ;;
    (Y|y) _SDL=y ;; (Z|z) _SDL=z ;; (*) return 1 ;;
  esac
}

state_abs_path() {  # → _SAP; lexical absolute path, including MSYS drive forms
  local p="$1" drive rest part out=""
  _SAP=""
  [ -n "$p" ] && [ "${#p}" -le 4096 ] || return 1
  # Already canonical (what every caller after the first pass hands back): the
  # walk below would rebuild the same string, so skip it. Anything with an empty,
  # "." or ".." component, a backslash or a drive letter takes the walk.
  case "$p" in
    (/?*) case "$p/" in (*//*|*/./*|*/../*|*\\*) ;; (*) _SAP="$p"; return 0 ;; esac ;;
  esac
  p="${p//\\//}"
  case "$p" in
    (//*) return 1 ;;
    ([abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ]:/*)
      drive=${p:0:1}; state_drive_lower "$drive" || return 1
      p="/${_SDL}/${p:3}" ;;
    (/*) ;;
    (*) p="$PWD/$p" ;;
  esac
  rest="${p#/}"
  while :; do
    part="${rest%%/*}"
    case "$part" in
      (''|.) ;;
      # ${out%/*} leaves a single component as it is, so pop it by hand
      (..) [ -n "$out" ] || return 1; case "$out" in (*/*) out="${out%/*}" ;; (*) out="" ;; esac ;;
      (*) out="${out:+$out/}$part" ;;
    esac
    [ "$rest" = "$part" ] && break
    rest="${rest#*/}"
  done
  _SAP="/${out}"
}

state_no_symlink_path() {  # → _SNP; every existing ancestor and target is non-link
  local path="$1" rest part cur="" tail
  _SNP=""
  state_abs_path "$path" || return 1
  path="$_SAP"; rest="${path#/}"
  while [ -n "$rest" ]; do
    part="${rest%%/*}"; tail="${rest#*/}"
    cur="$cur/$part"
    [ -L "$cur" ] && return 1
    if [ "$tail" != "$rest" ] && [ -e "$cur" ] && [ ! -d "$cur" ]; then return 1; fi
    [ "$tail" = "$rest" ] && break
    rest="$tail"
  done
  _SNP="$path"
}

state_store_path() {  # → _SS_BASE _SS_ROOT from configured base
  state_abs_path "$1" || return 1
  _SS_BASE="$_SAP"
  _SS_ROOT="${_SS_BASE%.tsv}.d"
  [ "$_SS_ROOT" != "$_SS_BASE" ] || _SS_ROOT="${_SS_BASE}.d"
}

state_same_path() {  # true for proven or platform-conservative path identity
  local left="$1" right="$2" had_nocase=0 same=1
  [ "$left" = "$right" ] && return 0
  if [ -e "$left" ] && [ -e "$right" ] && [ "$left" -ef "$right" ]; then return 0; fi
  case "${OSTYPE:-}" in
    (darwin*|mingw*|msys*)
      shopt -q nocasematch && had_nocase=1
      shopt -s nocasematch
      [[ "$left" == "$right" ]] && same=0
      [ "$had_nocase" = 1 ] || shopt -u nocasematch
      return "$same"
      ;;
  esac
  return 1
}

state_limit_name() {  # → _SLN_RST _SLN_PCT for one strict limit basename
  local name="$1" pr pc LC_ALL=C
  _SLN_RST=""; _SLN_PCT=""
  [ "${#name}" -eq 18 ] || return 1
  [[ "$name" =~ ^([0-9]{10})_((0[0-9]{2}|100)\.[0-9]{3})$ ]] || return 1
  pr="${BASH_REMATCH[1]}"; pc="${BASH_REMATCH[2]}"
  _SLN_RST=$(( 10#$pr ))
  _SLN_PCT=$(( 10#${pc:0:3} * 1000 + 10#${pc:4:3} ))
  [ "$_SLN_PCT" -le 100000 ] || return 1
}

state_path_leaf() {  # $1=canonical path $2=f|d; caller validated ancestors
  local path="$1" kind="$2"
  [ ! -L "$path" ] || return 1
  if [ -e "$path" ]; then
    case "$kind" in (f) [ -f "$path" ] ;; (d) [ -d "$path" ] ;; (*) return 1 ;; esac
  fi
}

state_path_parent() {  # every existing ancestor of one canonical path is non-link
  local parent="${1%/*}"
  [ -n "$parent" ] || parent=/
  state_no_symlink_path "$parent" && [ "$_SNP" = "$parent" ]
}

state_path_object() {  # $1=canonical path $2=f|d; absent is allowed
  state_path_parent "$1" && state_path_leaf "$1" "$2"
}

state_paths_validate() {  # six canonical paths are safe, distinct state objects
  local bbase="$1" broot="$2" fbase="$3" froot="$4" sbase="$5" sroot="$6"
  local bp="${bbase%/*}" fp="${fbase%/*}" sp="${sbase%/*}" i j collision=0 had_nocase=0
  local paths=("$bbase" "$broot" "$fbase" "$froot" "$sbase" "$sroot") kinds=(f d f d f d)
  [ -n "$bp" ] || bp=/; [ -n "$fp" ] || fp=/; [ -n "$sp" ] || sp=/
  state_path_parent "$bbase" || return 1
  [ "$fp" = "$bp" ] || state_path_parent "$fbase" || return 1
  if [ "$sp" != "$bp" ] && [ "$sp" != "$fp" ]; then state_path_parent "$sbase" || return 1; fi
  for ((i=0; i<6; i++)); do state_path_leaf "${paths[$i]}" "${kinds[$i]}" || return 1; done
  case "${OSTYPE:-}" in
    (darwin*|mingw*|msys*)
      shopt -q nocasematch && had_nocase=1
      shopt -s nocasematch
      for ((i=0; i<6 && collision==0; i++)); do
        for ((j=i+1; j<6; j++)); do [[ "${paths[$i]}" == "${paths[$j]}" ]] && { collision=1; break; }; done
      done
      [ "$had_nocase" = 1 ] || shopt -u nocasematch
      ;;
    (*)
      for ((i=0; i<6 && collision==0; i++)); do
        for ((j=i+1; j<6; j++)); do [ "${paths[$i]}" = "${paths[$j]}" ] && { collision=1; break; }; done
      done
      ;;
  esac
  [ "$collision" = 0 ] || return 1
  for ((i=0; i<6; i++)); do
    for ((j=i+1; j<6; j++)); do
      if [ -e "${paths[$i]}" ] && [ -e "${paths[$j]}" ] && [ "${paths[$i]}" -ef "${paths[$j]}" ]; then return 1; fi
    done
  done
}

state_paths_check() {  # → _SPC_*; configured namespaces canonical, distinct, non-link
  state_store_path "$_STATE_BURN_CFG" || return 1
  _SPC_BBASE=$_SS_BASE; _SPC_BROOT=$_SS_ROOT
  state_store_path "$_STATE_RL5_CFG" || return 1
  _SPC_5BASE=$_SS_BASE; _SPC_5ROOT=$_SS_ROOT
  state_store_path "$_STATE_RL7_CFG" || return 1
  _SPC_7BASE=$_SS_BASE; _SPC_7ROOT=$_SS_ROOT
  state_paths_validate "$_SPC_BBASE" "$_SPC_BROOT" "$_SPC_5BASE" "$_SPC_5ROOT" "$_SPC_7BASE" "$_SPC_7ROOT"
}

state_paths_revalidate() {  # every mutation rechecks the cached canonical identities
  [ "${_STATE_PATHS_OK:-0}" = 1 ] || return 1
  state_paths_validate "$_SB_BASE" "$_SB_ROOT" "$_SL5_BASE" "$_SL5_ROOT" "$_SL7_BASE" "$_SL7_ROOT"
}

state_gate() {  # canonicalize one render's values and state namespaces
  _STATE_MUTATE=1; [ "${CORALLINE_NO_SAMPLE:-0}" = 1 ] && _STATE_MUTATE=0
  # CORALLINE_BURN_WINDOW / BURN_TRIM / BURN_SLACK are validated once, right
  # after the config loads (see knob_bounded above), not here.

  _CUR5_VALID=0; _CUR7_VALID=0; _CUR_BURN_VALID=0; _CUR5_NONE=0
  _CUR5_PCT=0; _CUR5_CANON=""; _CUR5_TSV=""; _CUR5_RST=0
  _CUR7_PCT=0; _CUR7_CANON=""; _CUR7_TSV=""; _CUR7_RST=0
  _CUR_BURN_SAMP=0; _CUR_BURN_PCT=0; _CUR_BURN_TSV=""; _CUR_BURN_RST=0
  if state_pct "$fh_pct"; then
    _CUR5_PCT=$_SP_MILLI; _CUR5_CANON=$_SP_CANON
    printf -v _CUR5_TSV '%d.%03d' $(( _CUR5_PCT / 1000 )) $(( _CUR5_PCT % 1000 ))
    if state_payload_epoch "$fh_rst" 10; then
      _CUR5_RST=$_SE_VALUE
      [ "$_CUR5_RST" -gt "$NOW" ] && [ "$_CUR5_RST" -le $(( NOW + RL_MAX_5H )) ] && _CUR5_VALID=1
    fi
  fi
  if state_pct "$wd_pct"; then
    _CUR7_PCT=$_SP_MILLI; _CUR7_CANON=$_SP_CANON
    printf -v _CUR7_TSV '%d.%03d' $(( _CUR7_PCT / 1000 )) $(( _CUR7_PCT % 1000 ))
    if state_payload_epoch "$wd_rst" 10; then
      _CUR7_RST=$_SE_VALUE
      [ "$_CUR7_RST" -gt "$NOW" ] && [ "$_CUR7_RST" -le $(( NOW + RL_MAX_7D )) ] && _CUR7_VALID=1
    fi
  fi
  # A live 7d window with an empty five_hour reading: no 5h window (see rl_choose).
  # Claude Code's builder emits five_hour only for a live window, always numeric. The
  # gauge (rl_choose) and the projection (burn_estimate) both read this one flag.
  # agy under VL_LIMIT_SYNC=1 is the exception: every agy account has a 5h window,
  # and an unopened one (or this session's stale fetch) says nothing about whether
  # another session has since recorded a live one, so it borrows like a payload
  # with no reading. With sync off the unopened window stays hidden, burn included.
  [ -z "${fh_pct:-}" ] && [ "$_CUR7_VALID" = 1 ] \
    && { [ -z "${agy:-}" ] || [ "$VL_LIMIT_SYNC" != 1 ]; } && _CUR5_NONE=1
  if [ "$_CUR5_VALID" = 1 ] && state_epoch "$NOW" 12; then
    _CUR_BURN_SAMP=$_SE_VALUE; _CUR_BURN_RST=$_CUR5_RST
    _CUR_BURN_PCT=$_CUR5_PCT; _CUR_BURN_TSV=$_CUR5_TSV; _CUR_BURN_VALID=1
  fi

  _STATE_BURN_CFG="$BURN_FILE"; _STATE_RL5_CFG="$RL5H_FILE"; _STATE_RL7_CFG="$RL7D_FILE"
  _SB_BASE=""; _SB_ROOT=""; _SL5_BASE=""; _SL5_ROOT=""; _SL7_BASE=""; _SL7_ROOT=""
  _STATE_PATHS_OK=0; _STATE_BURN_SAFE=0; _STATE_RL5_SAFE=0; _STATE_RL7_SAFE=0
  if state_paths_check; then
    _SB_BASE=$_SPC_BBASE; _SB_ROOT=$_SPC_BROOT
    _SL5_BASE=$_SPC_5BASE; _SL5_ROOT=$_SPC_5ROOT
    _SL7_BASE=$_SPC_7BASE; _SL7_ROOT=$_SPC_7ROOT
    _STATE_PATHS_OK=1; _STATE_BURN_SAFE=1; _STATE_RL5_SAFE=1; _STATE_RL7_SAFE=1
  fi
  _STATE_RL5_VALID=0; _STATE_RL5_RST=0; _STATE_RL5_PCT=0
  _STATE_RL7_VALID=0; _STATE_RL7_RST=0; _STATE_RL7_PCT=0
  _STATE_READY=1
}

# Per-(second, window, pct) burn-write election. N concurrent sessions on one
# account share one current 5h window and would otherwise each append a
# near-identical row every second, keeping the file permanently past BURN_TRIM
# so that every render pays a whole-file rewrite; measured at n=16 that write
# path alone is ~600ms CPU/s aggregate. The reader keeps only the MAX pct per
# (reset, sample) row (add_obs), so a reading at or below a pct already
# claimed for this (second, window) is exactly the row dedup would discard: a
# session appends only when it carries new information. Same-pct sessions (the
# storm case) collapse to one writer; a session with a HIGHER reading — e.g.
# the one actively burning while another idles on a stale snapshot — always
# still lands, and a session on a DIFFERENT window claims a different token,
# so the persisted series is exactly what every-session writes produce.
# Limit-store publishing (rl_sample) is deliberately NOT elected: those
# entries are idempotent bounded mkdirs with no rewrite cost, and any session
# may hold a newer window that must be able to reach the store.
# Tokens live beside the burn file and carry its name as prefix
# (<burnfile>.<epoch>.<reset>.<pctmilli>.tick), mirroring burn_tmp_sweep's
# provenance rule: in a shared parent directory only files that name THIS
# store are ever considered ours, so the sweep cannot touch foreign files.
# The claim is a noclobber `:` redirect (O_CREAT|O_EXCL, no fork). Losing, and
# every guard failure around the claim, leaves the store untouched; only a
# claim that fails while the token is genuinely absent (e.g. parent not yet
# created) fails OPEN to today's every-session-writes behavior, because the
# mutations downstream re-run their own TOCTOU guards and a fresh store must
# keep sampling from its first render.
state_burn_lead() {  # → 0 iff this render must run the burn write path
  case "${_BURN_LEAD:-}" in 1) return 0 ;; 0) return 1 ;; esac
  _BURN_LEAD=0
  [ "${_STATE_BURN_SAFE:-0}" = 1 ] || return 1
  local slot tok had_c=0 won=0 f n e r p c=0 best=-1 due=0
  # Same discipline as every store mutation: revalidate immediately before
  # touching the path. If revalidation cannot pass, fail open without creating
  # or deleting anything here.
  if ! state_paths_revalidate; then _BURN_LEAD=1; return 0; fi
  if [ "${_CUR_BURN_VALID:-0}" = 1 ]; then
    slot="$_SB_BASE.${NOW}.${_CUR_BURN_RST}"
    tok="$slot.${_CUR_BURN_PCT}.tick"
    # Lose only to a claim that already covers this reading: the highest pct
    # claimed for this (second, window) at or above ours makes our row
    # redundant.
    for f in "$slot".*.tick; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      p=${f#"$slot".}; p=${p%.tick}
      # Length caps mirror state_epoch's width rule: a planted name with an
      # oversized digit run must not reach [ -gt ] (integer overflow would
      # leak an error line onto the render's stderr).
      case "$p" in (''|*[!0-9]*) continue ;; esac
      [ "${#p}" -le 6 ] || continue
      [ "$p" -gt "$best" ] && best=$p
    done
    # A covering claim (pct at or above ours) is the one loss reason a
    # follower may trust: it proves a winner is computing this second, so the
    # published estimate is safe to adopt (_BURN_LOST gates burn_est_adopt).
    [ "$_CUR_BURN_PCT" -gt "$best" ] || { _BURN_LOST=1; return 1; }
  else
    # No reading of our own: maintenance-only claim under the reserved
    # window/pct 0.0, so trim, healing, and the tmp sweep never starve while
    # every rendering session happens to lack a current 5h payload. Any
    # same-second claimant (any window) makes maintenance redundant — a real
    # claimant runs the same mutate path — and burn_sample's own gate keeps a
    # maintenance winner from ever appending a row.
    for f in "$_SB_BASE.${NOW}".*.tick; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      return 1
    done
    tok="$_SB_BASE.${NOW}.0.0.tick"
  fi
  # A pre-existing symlink (or other oddity) planted at the token name is not
  # followed and not deleted; this render just loses the tick.
  state_no_symlink_path "$tok" && [ "$_SNP" = "$tok" ] || return 1
  case $- in *C*) had_c=1 ;; esac
  set -C
  if : 2>/dev/null > "$tok"; then won=1; fi
  [ "$had_c" = 1 ] || set +C
  if [ "$won" != 1 ]; then
    # EEXIST from a regular file: another session claimed this exact reading,
    # which also counts as a covering claim for adoption purposes.
    if [ -f "$tok" ] && [ ! -L "$tok" ]; then _BURN_LOST=1; return 1; fi
    # A non-file object raced in: lose without trusting it.
    if [ -e "$tok" ] || [ -L "$tok" ]; then return 1; fi
    # Anything else (missing parent on a fresh store, transient fs error):
    # fail open so sampling never silently stops.
    _BURN_LEAD=1; return 0
  fi
  _BURN_LEAD=1
  # Winner duty: clear other seconds' tokens. A token is swept only once it is
  # at least 8s in the past: a render's NOW is fixed at startup, so a straggler
  # still finishing second T must find T's token intact while the second-T+1
  # winner runs, or it would reclaim T and double-write (observed in the n=16
  # concurrency regression; 8s outlives any render that is not already
  # pathological). Expired tokens are removed in batches of 8, so steady 1 Hz
  # rendering forks one rm every 8 renders instead of one per render; an expired
  # token names a past second and can block nobody meanwhile. Future-dated tokens
  # (backwards clock step) would block theirs, so they drain immediately.
  # Same-NOW tokens stay. Only plain non-symlink files prefixed by this store's
  # own name with a strictly numeric epoch.window.pct shape are ever deleted, and
  # the identities are revalidated again before the batched rm (mirrors
  # burn_tmp_sweep's cap-and-batch pattern).
  state_paths_revalidate || return 0
  set --
  for f in "$_SB_BASE".*.tick; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    n=${f#"$_SB_BASE".}; n=${n%.tick}
    e=${n%%.*}
    case "$e" in (''|*[!0-9]*) continue ;; esac
    [ "${#e}" -le 12 ] || continue
    n=${n#*.}
    case "$n" in *.*) ;; *) continue ;; esac
    r=${n%%.*}; p=${n#*.}
    case "$r" in (''|*[!0-9]*) continue ;; esac
    [ "${#r}" -le 12 ] || continue
    case "$p" in (''|*[!0-9]*) continue ;; esac
    [ "${#p}" -le 6 ] || continue
    if [ "$e" -gt "$NOW" ]; then due=1
    elif [ "$e" -ge $(( NOW - 8 )) ]; then continue; fi
    set -- "$@" "$f"; c=$(( c + 1 ))
    [ "$c" -ge 8 ] && { due=1; break; }
  done
  [ "$due" = 1 ] && rm -f "$@" 2>/dev/null
  return 0
}

burn_sample() {  # append one canonical validated 5h row; $1=sample $2=pct $3=reset
  local parent
  _BURN_APPENDED=0
  [ "${_STATE_MUTATE:-0}" = 1 ] && [ "${_STATE_BURN_SAFE:-0}" = 1 ] \
    && [ "${_CUR_BURN_VALID:-0}" = 1 ] || return 0
  state_burn_lead || return 0
  [ "$1" = "$_CUR_BURN_SAMP" ] && [ "$2" = "$_CUR_BURN_TSV" ] && [ "$3" = "$_CUR_BURN_RST" ] || return 0
  parent="${_SB_BASE%/*}"; [ -n "$parent" ] || parent=/
  if [ ! -d "$parent" ]; then
    state_paths_revalidate || return 0
    mkdir -p "$parent" 2>/dev/null || return 0
  fi
  state_paths_revalidate || return 0
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$_SB_BASE" 2>/dev/null && _BURN_APPENDED=1
}

rl_dir() {  # → _RLD from a canonical configured base
  state_store_path "$1" || { _RLD=""; return 1; }
  _RLD=$_SS_ROOT
}

state_limit_root_ok() {  # $1=canonical base $2=canonical root; read-only local check
  [ "${_STATE_PATHS_OK:-0}" = 1 ] || return 1
  if [ "$1" = "$_SL5_BASE" ] && [ "$2" = "$_SL5_ROOT" ]; then :
  elif [ "$1" = "$_SL7_BASE" ] && [ "$2" = "$_SL7_ROOT" ]; then :
  else return 1; fi
  state_path_parent "$1" && state_path_leaf "$1" f && state_path_leaf "$2" d
}

state_dir_empty() {  # exact limit entries are empty directories
  local child
  for child in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    [ -e "$child" ] || [ -L "$child" ] || continue
    return 1
  done
  return 0
}

state_limit_entry_ok() {  # $1=base $2=root $3=path $4=name
  [ "$3" = "$2/$4" ] || return 1
  state_limit_root_ok "$1" "$2" || return 1
  state_limit_name "$4" || return 1
  state_no_symlink_path "$3" || return 1
  [ "$_SNP" = "$3" ] && [ -d "$3" ] && [ ! -L "$3" ] && state_dir_empty "$3"
}

rl_sample() {  # $1=canonical base $2=pct_milli $3=reset
  local base="$1" pct="$2" rst="$3" root name path other seen=0 max LC_ALL=C
  [ "${_STATE_MUTATE:-0}" = 1 ] || return 0
  if [ "$base" = "${_SL5_BASE:-}" ]; then
    [ "${_STATE_RL5_SAFE:-0}" = 1 ] && [ "${_CUR5_VALID:-0}" = 1 ] \
      && [ "$pct" = "$_CUR5_PCT" ] && [ "$rst" = "$_CUR5_RST" ] || return 0
    root=$_SL5_ROOT; max=$RL_MAX_5H
  elif [ "$base" = "${_SL7_BASE:-}" ]; then
    [ "${_STATE_RL7_SAFE:-0}" = 1 ] && [ "${_CUR7_VALID:-0}" = 1 ] \
      && [ "$pct" = "$_CUR7_PCT" ] && [ "$rst" = "$_CUR7_RST" ] || return 0
    root=$_SL7_ROOT; max=$RL_MAX_7D
  else return 0; fi
  state_limit_root_ok "$base" "$root" || return 0
  if [ ! -d "$root" ]; then
    state_paths_revalidate || return 0
    mkdir -p "$root" 2>/dev/null || return 0
    state_limit_root_ok "$base" "$root" || return 0
  fi
  printf -v name '%010d_%03d.%03d' "$rst" $(( pct / 1000 )) $(( pct % 1000 ))
  state_limit_name "$name" || return 0
  path="$root/$name"
  state_no_symlink_path "$path" && [ "$_SNP" = "$path" ] || return 0
  if [ -e "$path" ] || [ -L "$path" ]; then
    state_limit_entry_ok "$base" "$root" "$path" "$name" >/dev/null 2>&1 || true
    return 0
  fi
  # An entry below the latest one is removed by rl_latest's GC in this same
  # render, and since a session's own reading always wins its own window nobody
  # reads it: skip it instead of paying a mkdir and an rmdir on every render.
  # Only an entry rl_latest would itself take as the winner counts (a real, empty
  # directory with a reset inside the horizon), so a stray file or a planted
  # far-future name cannot silence the store. Names are fixed-width digits, so
  # the string order is the numeric one, and it is rl_latest's order (reset,
  # then pct): change one and the other has to follow. Bounded like its scan.
  for other in "$root"/*; do
    seen=$(( seen + 1 )); [ "$seen" -le 512 ] || break
    other="${other##*/}"
    [[ "$other" > "$name" ]] || continue
    state_limit_entry_ok "$base" "$root" "$root/$other" "$other" && [ "$_SLN_RST" -le $(( NOW + max )) ] && return 0
  done
  state_paths_revalidate || return 0
  state_no_symlink_path "$path" && [ "$_SNP" = "$path" ] && [ ! -e "$path" ] && [ ! -L "$path" ] || return 0
  mkdir "$path" 2>/dev/null || true
}

rl_latest() {  # $1=canonical base $2=max secs ahead $3=mutate $4=reset to match → _LL_*
  local base="$1" max="$2" mutate="${3:-0}" want="${4:-}" root path name raw=0 complete=1 hi="" i cut gc=0 LC_ALL=C
  local names=() paths=() resets=() pcts=()
  _LL_VALID=0; _LL_PCT=""; _LL_PCT_MILLI=0; _LL_RST=""; _LL_MATCH_MILLI=""
  case "$max" in (''|*[!0-9]*) return 0 ;; esac
  [ "${#max}" -le 6 ] && [ "$max" -ge 1 ] 2>/dev/null || return 0
  rl_dir "$base" || return 0; root=$_RLD
  state_limit_root_ok "$base" "$root" || return 0
  [ -d "$root" ] || return 0
  cut=$(( NOW + max ))
  for path in "$root"/*; do
    [ -e "$path" ] || [ -L "$path" ] || continue
    raw=$(( raw + 1 )); if [ "$raw" -gt 512 ]; then complete=0; break; fi
    name=${path##*/}
    state_limit_name "$name" || continue
    [ -d "$path" ] && [ ! -L "$path" ] && state_dir_empty "$path" || continue
    i=${#names[@]}; names[$i]="$name"; paths[$i]="$path"; resets[$i]=$_SLN_RST; pcts[$i]=$_SLN_PCT
    if [ "$_SLN_RST" -gt "$NOW" ] && [ "$_SLN_RST" -le "$cut" ]; then
      [ -n "$hi" ] && [[ "$name" < "$hi" ]] || hi="$name"
      # $4 (rl_choose's own-file reset): the highest stored reading for that very
      # window, taken here because the latest entry may be a later window and the
      # GC below removes every other one.
      if [ "$_SLN_RST" = "$want" ] && { [ -z "$_LL_MATCH_MILLI" ] || [ "$_SLN_PCT" -gt "$_LL_MATCH_MILLI" ]; }; then
        _LL_MATCH_MILLI=$_SLN_PCT
      fi
    fi
  done
  [ "$complete" = 1 ] || { _LL_MATCH_MILLI=""; return 0; }
  if [ -n "$hi" ]; then
    for ((i=0; i<${#names[@]}; i++)); do
      if [ "${names[$i]}" = "$hi" ] && state_limit_entry_ok "$base" "$root" "${paths[$i]}" "$hi"; then
        _LL_VALID=1; _LL_RST=${resets[$i]}; _LL_PCT_MILLI=${pcts[$i]}
        printf -v _LL_PCT '%03d.%03d' $(( _LL_PCT_MILLI / 1000 )) $(( _LL_PCT_MILLI % 1000 ))
        break
      fi
    done
  fi
  [ "$mutate" = 1 ] || return 0
  # The GC keeps $4's entries too: rl_choose needs that window's reading again on
  # the next render. Another session's GC (which matches nothing) still removes
  # them; the file's own reading shows then, never another account's.
  for ((i=0; i<${#names[@]}; i++)); do
    [ "${names[$i]}" = "$hi" ] || { [ -n "$want" ] && [ "${resets[$i]}" = "$want" ]; } || { gc=1; break; }
  done
  [ "$gc" = 1 ] || return 0
  state_paths_revalidate && state_limit_root_ok "$base" "$root" || return 0
  for ((i=0; i<${#names[@]}; i++)); do
    [ "${names[$i]}" = "$hi" ] && continue
    [ -n "$want" ] && [ "${resets[$i]}" = "$want" ] && continue
    state_limit_entry_ok "$base" "$root" "${paths[$i]}" "${names[$i]}" || continue
    rmdir "${paths[$i]}" 2>/dev/null || true
  done
}

# This session's own reading wins its own window. The store used to win on a
# higher pct for the same reset, which assumed usage inside a window only ever
# rises. That assumption breaks whenever the percentage legitimately DROPS while
# resets_at stays put: an upstream limit reset, a subscription upgrade (same
# usage, larger allowance), or any server-side adjustment. The recorded maximum
# then became unbeatable for the rest of the window — up to five hours for 5h and
# a full week for 7d — so the bar kept reporting a value no session was seeing.
# Nothing in the payload timestamps an observation, so a stale high reading is
# indistinguishable from a current one and cannot be aged out; the only reliable
# evidence for this session's own window is this session's own snapshot.
# The store is the sole source only when this session has no valid reading at all.
# It used to win with a NEWER reset too, on the theory that another session had
# already rolled into the next window. One account cannot do that while this
# session's own reset is still ahead (windows do not overlap; a roll-over makes the
# own reading invalid first), so a newer stored reset almost always meant ANOTHER
# account: windows of one CLAUDE_CONFIG_DIR served by a relay's fallback account,
# or a /login switch. Measured 2026-11-10: a team-1 window whose payload said 5h 61%
# / 7d 10% rendered 0% / 0%, the team-2 windows another session had stored with
# later resets. Cost: after an upstream early reset, an idle session keeps its
# pre-reset reading until its next response or its old reset passes.
rl_choose() {  # $1=5|7; this session's valid reading wins; the store fills in only without one
  local which="$1" valid="$_LL_VALID" rst="${_LL_RST:-0}" pct="$_LL_PCT_MILLI" crst cpct cvalid
  if [ "$which" = 5 ]; then cvalid=$_CUR5_VALID; crst=$_CUR5_RST; cpct=$_CUR5_PCT
  else cvalid=$_CUR7_VALID; crst=$_CUR7_RST; cpct=$_CUR7_PCT; fi
  # A payload that carries a live 7d window but no five_hour has already received
  # an API response, so it is not a session waiting for its first one: the account
  # has no 5h window (reported 2026-11 for the Ultra plan; on this host every
  # session stopped writing 5h readings at once). Borrowing the store's 5h entry,
  # written while the account still had one, kept a stale gauge on screen until
  # that entry's reset passed, up to five hours later. Mixed accounts in one config
  # dir make it persistent: another account keeps re-publishing a live 5h window.
  # Claude Code drops a window from the payload once its reset passes (Qt/Ve in the
  # 2.1.319 builder), so a session idle past its own 5h reset looks the same and
  # shows no 5h gauge until its next response, as before #64; accepted, since
  # that session cannot tell the store's window is its own account's.
  # The test is _CUR5_NONE (state_gate), which burn_estimate reads too.
  [ "$which" = 5 ] && [ "${_CUR5_NONE:-0}" = 1 ] && valid=0
  if [ "$cvalid" = 1 ]; then
    valid=1; rst=$crst; pct=$cpct
  elif [ "${_OWN_LIMITS:-0}" = 1 ]; then
    # The payload carries no window at all (a session just started or resumed),
    # and VL_RELAY_LIMITS asked for the relay's file for this session: its own
    # windows beat the shared store, which cannot say whose its entries are. One
    # exception: a store entry for the very same reset with a higher percent is
    # the same window, read later by another session, so the store keeps that.
    # Only for a payload with no window: one that has 7d but no 5h has no 5h
    # window (_CUR5_NONE), and burn makes no 5h projection for it either.
    if [ "$which" = 5 ]; then crst=${own5_rst:-}; cpct=${own5_pct:-}; else crst=${own7_rst:-}; cpct=${own7_pct:-}; fi
    # rl_latest matched that reset over the whole store (_LL_MATCH_MILLI), not
    # only against its latest entry, which may be another account's later window.
    if [ -n "$cpct" ]; then
      valid=1; rst=$crst; pct=$(( cpct * 1000 ))
      [ -n "${_LL_MATCH_MILLI:-}" ] && [ "$_LL_MATCH_MILLI" -gt "$pct" ] && pct=$_LL_MATCH_MILLI
    fi
  fi
  if [ "$which" = 5 ]; then _STATE_RL5_VALID=$valid; _STATE_RL5_RST=$rst; _STATE_RL5_PCT=$pct
  else _STATE_RL7_VALID=$valid; _STATE_RL7_RST=$rst; _STATE_RL7_PCT=$pct; fi
}

# A killed render leaves its trim temporary behind: awk writes <base>.<pid>.tmp in
# full and the mv that would have consumed it never runs. Nothing ever retired
# those, so one busy host accumulated 1012 of them (38 MB) in three days. Sweep on
# the mutating path only, and without a fork per file: the name must be exactly
# <base>.<digits>.tmp, the object a regular non-symlink file, and older than the
# store it was derived from — a temporary a live render is still writing is never
# older than the base it is about to replace. Losing that race costs one trim (mv
# finds no file, the base stays intact), never data. One batched rm, capped so a
# pathological directory cannot build an unbounded argument list; what is left
# over is swept by the next render.
# The glob is eager: bash expands and sorts every match before the loop runs, so
# the cap bounds deletions and stat calls but not the expansion. That is accepted
# rather than fixed, because bash has no fork-free lazy directory walk and find is
# barred from the state path by both the fork budget and a regression test. The
# cost was measured on the real backlog that motivated this: a clean store is
# indistinguishable from bare interpreter startup (24 ms either way), and 1020
# orphans cost 137 ms on the worst render and drain in nine, after which they
# cannot come back, since 128 per render outruns accumulation by three orders of
# magnitude (about 48 per hour observed). Raising the cap to drain in one render
# is worse, not better: 1024 per pass measured 4385 ms, well past the one-second
# refresh, because the argument list grows with it.
burn_tmp_sweep() {  # remove trim temporaries orphaned by killed renders
  local f n c=0
  set --
  for f in "$_SB_BASE".*.tmp; do
    [ -e "$f" ] || continue
    n=${f#"$_SB_BASE".}; n=${n%.tmp}
    case "$n" in (''|*[!0-9]*) continue ;; esac
    [ -f "$f" ] && [ ! -L "$f" ] && [ "$f" -ot "$_SB_BASE" ] || continue
    set -- "$@" "$f"; c=$(( c + 1 ))
    [ "$c" -ge 128 ] && break
  done
  [ "$c" -gt 0 ] && rm -f "$@" 2>/dev/null
  return 0
}

# The single parser for one "state span delta latest ttr" estimator line.
# burn_eta_5h feeds it the awk's stdout; burn_est_adopt feeds it a line
# reconstructed from a published estimate. Exactly one validator existing is a
# deliberate security property: _B5_ETA and _B5_TTR flow into bash arithmetic
# downstream, so every producer must pass this same gate.
burn_b5_line() {  # → _B5_* from one estimator line; 1 = line rejected
  local state span delta latest ttr
  read -r state span delta latest ttr <<EOF
$1
EOF
  case "$state" in
    (active)
      case "$span$delta$latest$ttr" in (''|*[!0-9]*) return 1 ;; esac
      [ "$span" -gt 0 ] && [ "$delta" -gt 0 ] || return 1
      state_rate10 $(( delta * 10000000000 )) "$span"; _B5_RATE=$_RATE10
      state_round_even $(( (100000 - latest) * span )) $(( delta * 1000 )) || return 1
      _B5_STATE=active; _B5_ETA=$_RE; _B5_TTR=$ttr
      ;;
    (idle|warming)
      case "$ttr" in (''|*[!0-9]*) ttr=0 ;; esac
      _B5_STATE=$state; _B5_TTR=$ttr
      ;;
    (*) return 1 ;;
  esac
}

burn_eta_5h() {  # → _B5_* from canonical TSV; $1=allow trim/heal mutation
  local mutate="${1:-0}" src=/dev/null tmp="" write_tmp=0 out="" rc
  _B5_STATE=warming; _B5_ETA=inf; _B5_RATE="0.0000000000"; _B5_TTR=0; _B5_RAW=""
  if [ "${_STATE_BURN_SAFE:-0}" = 1 ] && state_path_object "$_SB_BASE" f; then src=$_SB_BASE; fi
  if [ "$mutate" = 1 ] && [ "$src" != /dev/null ]; then
    burn_tmp_sweep
    tmp="$_SB_BASE.$$.tmp"
    if state_paths_revalidate && state_no_symlink_path "$tmp" && [ "$_SNP" = "$tmp" ] \
       && [ ! -e "$tmp" ] && [ ! -L "$tmp" ]; then write_tmp=1; fi
  fi
  # The rewrite replaces the store, so its file must not be more readable than a
  # store the user has restricted.
  out=$(umask 077; LC_ALL=C exec awk -F '\t' -v BINMODE=3 -v now="$NOW" -v win="$CORALLINE_BURN_WINDOW" \
    -v trim="$BURN_TRIM" -v slack="$BURN_SLACK" \
    -v maxahead="$RL_MAX_5H" -v mutate="$write_tmp" -v tmp="$tmp" \
    -v curvalid="${_CUR_BURN_VALID:-0}" -v csamp="${_CUR_BURN_SAMP:-0}" \
    -v cpct="${_CUR_BURN_PCT:-0}" -v crst="${_CUR_BURN_RST:-0}" '
    function epoch(raw, value) {
      if (length(raw) < 1 || length(raw) > 12 || raw !~ /^(0|[1-9][0-9]*)$/) return -1
      if (length(raw) == 12 && raw > "253402300799") return -1
      value = raw + 0
      if (value < 0 || value > 253402300799) return -1
      return value
    }
    function pct_milli(raw, parts, whole, frac, six, keep, rest, milli) {
      if (length(raw) < 1 || length(raw) > 10) return -1
      if (raw ~ /^[0-9][0-9][0-9]\.[0-9][0-9][0-9]$/) {
        whole = substr(raw, 1, 3) + 0; frac = substr(raw, 5, 3)
        if (whole > 100 || (whole == 100 && frac ~ /[1-9]/)) return -1
      } else {
        if (raw !~ /^(0|[1-9][0-9]?|100)(\.[0-9]{1,6})?$/) return -1
        parts = split(raw, pp, "."); whole = pp[1]; frac = (parts == 2 ? pp[2] : "")
        if (whole == "100" && frac ~ /[1-9]/) return -1
      }
      six = substr(frac "000000", 1, 6); keep = substr(six, 1, 3) + 0; rest = substr(six, 4, 3) + 0
      milli = (whole + 0) * 1000 + keep
      if (rest > 500 || (rest == 500 && milli % 2 == 1)) milli++
      if (milli < 0 || milli > 100000) return -1
      return milli
    }
    function canon(m) { return sprintf("%d.%03d", int(m / 1000), m % 1000) }
    function add_obs(r, s, p, key, at) {
      key = r SUBSEP s
      if (!(key in pos)) { at = ++n; pos[key] = at; rs[at] = r; sm[at] = s; pc[at] = p }
      else { at = pos[key]; if (p > pc[at]) pc[at] = p }
    }
    function qsort(a, lo, hi, i, j, mid, t) {
      while (lo < hi) {
        i = lo; j = hi; mid = a[int((lo + hi) / 2)] + 0
        while (i <= j) {
          while (a[i] + 0 < mid) i++
          while (a[j] + 0 > mid) j--
          if (i <= j) { t = a[i]; a[i] = a[j]; a[j] = t; i++; j-- }
        }
        if (j - lo < hi - i) { qsort(a, lo, j); lo = i } else { qsort(a, i, hi); hi = j }
      }
    }
    {
      physical++; bytes += length($0) + 1
      if (bytes > 1048576 || length($0) > 4096) { incomplete = 1; exit }
      ring[physical % 4096] = $0
    }
    END {
      if (incomplete) { print "incomplete"; exit }
      # Only the newest 4096 physical rows are parsed. A store holding more (a
      # render cancelled after its append but before its trim leaves one row
      # behind, and at a 1 s refresh that repeats every tick) used to be refused
      # outright and so was never trimmed again; physical now exceeds every
      # trim + slack, so the rewrite below heals it from the tail.
      for (k = (physical > 4096 ? physical - 4095 : 1); k <= physical; k++) {
        nf = split(ring[k % 4096], f, "\t")
        if (nf != 3) continue
        s = epoch(f[1]); p = pct_milli(f[2]); r = epoch(f[3])
        if (s < 0 || p < 0 || r < 0) continue
        if (s > now + 300 || r < s || r > now + maxahead) { heal = 1; continue }
        add_obs(r, s, p)
      }
      # Mark the rows the estimate below cannot depend on, now or after later
      # appends. It reads only the newest value of a reset and the moments its
      # whole percent rises, so per reset, in time order:
      #   - a row repeating the whole percent of the row before it is redundant.
      #     The last 10 s stay: a render may still append a row that sorts in there
      #     (8 s outlives any render, see the tick sweep).
      #   - rows from before the window can only answer "was there ever a rise", so
      #     the newest one and one rising pair are enough. This applies only past
      #     128 changes there, so a session with a longer CORALLINE_BURN_WINDOW
      #     normally still finds its history. Idle sessions that repeat an outdated
      #     reading between the current ones do pass it, and this bounds their store.
      # A reset that has passed is never estimated again unless it is the newest
      # one stored, so its rows go too.
      # Only the rewrite skips marked rows; this render still estimates from all
      # of them.
      nd = 0
      if (mutate) {
        settled = now - 10; oldest = now - win - 60; top = 0
        for (i = 1; i <= n; i++) {
          if (rs[i] > top) top = rs[i]
          if (!(rs[i] in cnt)) resets[++nr] = rs[i]
          at = ++cnt[rs[i]]; seen[rs[i] SUBSEP at] = sm[i]
        }
        for (k = 1; k <= nr; k++) {
          r = resets[k]; c = cnt[r]; old = 0; rise = 0; turns = 0
          for (j = 1; j <= c; j++) ts[j] = seen[r SUBSEP j]
          if (r < now - 60 && r < top) {
            for (j = 1; j <= c; j++) { drop[pos[r SUBSEP ts[j]]] = 1; nd++ }
            continue
          }
          qsort(ts, 1, c)
          for (j = 1; j <= c; j++) {
            id[j] = pos[r SUBSEP ts[j]]; ip[j] = int(pc[id[j]] / 1000)
            if (ts[j] < oldest) {
              old = j
              if (j > 1 && ip[j] != ip[j-1]) { turns++; if (ip[j] > ip[j-1]) rise = j }
            }
          }
          for (j = 1; j < c; j++) {
            if (j == old) continue
            if (j < old && turns > 128) { if (rise && (j == rise || j == rise - 1)) continue }
            else if (j == 1 || ts[j] >= settled || ip[j] != ip[j-1]) continue
            drop[id[j]] = 1; nd++
          }
        }
      }
      # Rewriting costs a mv, so marked rows collect to a batch first.
      if (mutate && (nd >= 128 || physical > trim + slack || heal)) {
        kept = 0; lo = 1                       # the row cap only counts when it is what triggered
        if (physical > trim + slack || heal) for (lo = n; lo > 1; lo--) if (!(lo in drop) && ++kept >= trim) break
        if (lo < 1) lo = 1                     # every row was unusable: write none
        printf "%s", "" > tmp
        for (i = lo; i <= n; i++) if (!(i in drop)) printf "%.0f\t%s\t%.0f\n", sm[i], canon(pc[i]), rs[i] >> tmp
        close(tmp)
      }
      if (curvalid) add_obs(crst + 0, csamp + 0, cpct + 0)
      # Our own reading names the window. A later reset in the store is taken as
      # another account (a relay fallback account or a /login switch in this
      # config dir), as the gauges do since #112. The cost is the same as theirs:
      # after an early upstream reset an idle session keeps projecting its old
      # window, whose samples stop arriving, until its next response or until
      # that reset passes; the bar and the gauge at least describe one window.
      # (No apostrophes here: this comment sits inside the single-quoted awk.)
      maxrst = 0
      if (curvalid) maxrst = crst + 0
      else for (i = 1; i <= n; i++) if (rs[i] > maxrst) maxrst = rs[i]
      if (maxrst <= 0) { print "warming 0 0 0 0"; exit }
      m = 0
      for (i = 1; i <= n; i++) if (rs[i] == maxrst) {
        sk = sprintf("%.0f", sm[i])
        if (!(sk in sample_pct)) { order[++m] = sm[i]; sample_pct[sk] = pc[i] }
        else if (pc[i] > sample_pct[sk]) sample_pct[sk] = pc[i]
      }
      if (m == 0) { print "warming 0 0 0 0"; exit }
      qsort(order, 1, m)
      sk = sprintf("%.0f", order[m]); latest = sample_pct[sk]
      ttr = maxrst - now; if (ttr < 0) ttr = 0
      cutoff = now - win; minspan = int(win / 10)
      fc_t = 0; fc_p = -1; lc_t = 0; lc_p = -1; ncross = 0; anycross = 0
      for (i = 2; i <= m; i++) {
        psk = sprintf("%.0f", order[i-1]); sk = sprintf("%.0f", order[i])
        a = int(sample_pct[psk] / 1000); b = int(sample_pct[sk] / 1000)
        if (b > a) {
          anycross = 1; ct = order[i]
          if (ct >= cutoff && ct <= now) {
            if (fc_p < 0) { fc_t = ct; fc_p = b }
            lc_t = ct; lc_p = b; ncross++
          }
        }
      }
      if (ncross >= 2 && lc_t > fc_t && lc_p > fc_p && (lc_t - fc_t) >= minspan)
        printf "active %.0f %.0f %.0f %.0f\n", lc_t - fc_t, lc_p - fc_p, latest, ttr
      else if (anycross && ncross == 0) printf "idle 0 0 %.0f %.0f\n", latest, ttr
      else printf "warming 0 0 %.0f %.0f\n", latest, ttr
    }
  ' "$src" 2>/dev/null); rc=$?

  if [ "$write_tmp" = 1 ] && [ -f "$tmp" ] && [ ! -L "$tmp" ]; then
    if [ "$rc" -eq 0 ] && state_paths_revalidate && state_no_symlink_path "$tmp" && [ "$_SNP" = "$tmp" ]; then
      mv -f "$tmp" "$_SB_BASE" 2>/dev/null || true
    elif state_paths_revalidate && state_no_symlink_path "$tmp" && [ "$_SNP" = "$tmp" ]; then
      rm -f "$tmp" 2>/dev/null || true
    fi
  fi
  [ "$rc" -eq 0 ] || return 0
  burn_b5_line "$out" || return 0
  _B5_RAW=$out
}

burn_eta_7d() {  # → _B7_*; $1=pct_milli $2=reset epoch
  local pct="${1:-}" rst="${2:-}" elapsed
  _B7_ETA=inf; _B7_RATE="0.0000000000"; _B7_TTR=0
  [ -n "$pct" ] && [ -n "$rst" ] || return 0
  _B7_TTR=$(( rst - NOW )); [ "$_B7_TTR" -lt 0 ] && _B7_TTR=0
  elapsed=$(( NOW - (rst - 604800) ))
  [ "$pct" -gt 0 ] && [ "$elapsed" -ge 1 ] && [ "$elapsed" -le "$RL_MAX_7D" ] || return 0
  state_rate10 $(( pct * 10000000 )) "$elapsed"; _B7_RATE=$_RATE10
  state_round_even $(( (100000 - pct) * elapsed )) "$pct"; _B7_ETA=$_RE
}

# Cross-session estimate sharing. The election winner already paid for the
# full TSV parse; publishing its validated result lets every same-second loser
# skip that parse entirely (the read side is ~75ms of a 141ms state-enabled
# render at n=16 — the dominant multi-session cost after the write election).
# The published file is display-only derived data with the TSV as the source
# of truth: ANY anomaly on the read side falls back to the full parse.
# Publish is rename-only through the store's tmp discipline — never an
# in-place write, which would follow a planted hardlink and tear reads. The
# tmp reuses "$_SB_BASE".$$.tmp strictly AFTER burn_eta_5h's own trim tmp
# lifecycle has ended (burn_estimate calls publish only once burn_eta_5h has
# returned), so burn_tmp_sweep's <base>.<digits>.tmp rule covers orphans from
# a killed render. Fork budget: one mv per second per store, paid by the
# winner, replacing N-1 whole-file awk parses.
burn_est_publish() {  # winner only: publish "<now> <maxrst> <state> <span> <delta> <latest>"
  [ "${_CUR_BURN_VALID:-0}" = 1 ] || return 0
  [ -n "${_B5_RAW:-}" ] || return 0
  local est="$_SB_BASE.est" tmp="$_SB_BASE.$$.tmp" s sp d l t p had_c=0 won=0
  state_paths_revalidate || return 0
  # The est file is a seventh state object outside state_paths_validate's
  # six-path distinctness matrix; refuse to publish over any configured
  # namespace (state_same_path is conservative: unsure means same).
  for p in "$_SB_BASE" "$_SB_ROOT" "$_SL5_BASE" "$_SL5_ROOT" "$_SL7_BASE" "$_SL7_ROOT"; do
    if state_same_path "$est" "$p"; then return 0; fi
  done
  # A symlink or directory planted at the est name is not followed, not
  # deleted, and aborts the publish; same rule as the election tokens.
  state_no_symlink_path "$est" && [ "$_SNP" = "$est" ] || return 0
  state_path_leaf "$est" f || return 0
  state_no_symlink_path "$tmp" && [ "$_SNP" = "$tmp" ] || return 0
  [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || return 0
  read -r s sp d l t <<EOF
$_B5_RAW
EOF
  case $- in *C*) had_c=1 ;; esac
  set -C
  if printf '%s %s %s %s %s %s\n' "$NOW" $(( NOW + ${_B5_TTR:-0} )) "$s" "$sp" "$d" "$l" \
       2>/dev/null > "$tmp"; then won=1; fi
  [ "$had_c" = 1 ] || set +C
  [ "$won" = 1 ] || return 0
  if state_paths_revalidate && state_no_symlink_path "$est" && [ "$_SNP" = "$est" ] \
     && state_path_leaf "$est" f; then
    mv -f "$tmp" "$est" 2>/dev/null && return 0
  fi
  rm -f "$tmp" 2>/dev/null
  return 0
}

burn_est_adopt() {  # → 0 iff _B5_* adopted from a fresh, fully validated estimate
  local est="$_SB_BASE.est" LC_ALL=C pub rst s sp d l t
  # Same defaults burn_eta_5h starts from: the adopter replaces that call
  # entirely, and downstream comparisons assume every _B5_* is populated.
  _B5_STATE=warming; _B5_ETA=inf; _B5_RATE="0.0000000000"; _B5_TTR=0; _B5_RAW=""
  [ "${_STATE_BURN_SAFE:-0}" = 1 ] || return 1
  state_path_object "$est" f || return 1
  [ -f "$est" ] && [ ! -L "$est" ] || return 1
  # -n (not -N: that is bash 4.1+) caps how much of a hostile oversized file
  # a render will ever ingest; trailing junk lands in the last field and
  # fails its digit check, so a malformed line is rejected, never truncated
  # into a plausible one.
  read -r -n 128 pub rst s sp d l < "$est" 2>/dev/null || :
  # Every field is validated before it reaches any arithmetic context; the
  # published values bypass the awk whose internal caps normally guarantee
  # these bounds, so the reader must re-impose them itself.
  state_epoch "${pub:-}" 12 || return 1; pub=$_SE_VALUE
  state_epoch "${rst:-}" 12 || return 1; rst=$_SE_VALUE
  [ "$pub" -le "$NOW" ] && [ "$pub" -ge $(( NOW - 3 )) ] || return 1
  # The TSV parser heals a reset beyond NOW + RL_MAX_5H as implausible, so a
  # record carrying one is a record no parse produced. Without this the cache
  # is materially weaker than the file it summarizes: the same planted reset
  # renders warming through the TSV and an adopted active estimate through
  # the cache.
  [ "$rst" -le $(( NOW + RL_MAX_5H )) ] || return 1
  # A published estimate for another window (the leader's own, when it is on
  # another account) is not ours to adopt; the caller then parses for itself.
  [ "$rst" = "${_CUR_BURN_RST:-0}" ] || return 1
  case "${s:-}" in (active|idle|warming) ;; (*) return 1 ;; esac
  # Canonical form, the same rule state_epoch applies: a leading zero is
  # rejected rather than tolerated, because these three fields reach bash
  # arithmetic in burn_b5_line, where 08 is an invalid octal literal and
  # leaks a diagnostic onto the render's stderr instead of falling back.
  case "${sp:-}" in (''|*[!0-9]*|0[0-9]*) return 1 ;; esac
  [ "${#sp}" -le 5 ] && [ "$sp" -le 86400 ] || return 1
  case "${d:-}" in (''|*[!0-9]*|0[0-9]*) return 1 ;; esac
  [ "${#d}" -le 6 ] && [ "$d" -le 100000 ] || return 1
  case "${l:-}" in (''|*[!0-9]*|0[0-9]*) return 1 ;; esac
  [ "${#l}" -le 6 ] && [ "$l" -le 100000 ] || return 1
  # ttr derives locally from the published window and our own NOW, so a
  # 1-3s-old estimate cannot trip the rebind gate into warming flicker.
  t=$(( rst - NOW )); [ "$t" -lt 0 ] && t=0
  burn_b5_line "$s $sp $d $l $t"
}

burn_estimate() {  # → _BURN_STATE _BURN_LABEL _BURN_ETA _BURN_RATE _BURN_TTR
  local f5=0 f7=0 m=0
  # Trim/heal mutation follows the same per-(tick, window, pct) election as
  # the append: a claim winner runs the full parse (and publishes its result);
  # a session that lost to a covering claim adopts the published estimate
  # when it validates, and everything else takes the plain read-only parse.
  [ "${_STATE_MUTATE:-0}" = 1 ] && state_burn_lead && m=1
  if [ "$m" = 1 ]; then
    burn_eta_5h 1
    burn_est_publish
  elif [ "${_BURN_LOST:-0}" = 1 ] && [ "${_CUR_BURN_VALID:-0}" = 1 ] && burn_est_adopt; then
    :
  elif [ "${_CUR5_NONE:-0}" = 1 ]; then
    :  # the 5h result is overridden below; skip the read-only parse and its fork
  else
    burn_eta_5h 0
  fi
  # The 5h projection needs the same rebinding the 7d one gets: whenever the synced
  # state is what the gauge draws, the ETA has to be projected from that same window.
  # With no reading of our own the history can still sit on the window that just
  # closed, since an expired reset stays plausible to the reader and its TTR clamps
  # to zero, and the session that published the stored window need not have burn
  # enabled to contribute samples for it. That puts an active ETA for one window
  # beside a gauge for another, so gate on the stored state alone. burn_eta_5h
  # reports the window it used as NOW + _B5_TTR; falling back to warming when it does
  # not match is honest, no samples for that window have been observed yet.
  # A payload with no 5h window (_CUR5_NONE) gets no 5h projection, with sync on or
  # off: the shared history still holds the window recorded before, or another
  # account's. The election above still runs, so this session keeps doing the
  # maintenance-only claim (trim, heal, sweep); it never publishes, since that
  # needs _CUR_BURN_VALID. idle, not warming: for a plan without a 5h limit nothing
  # is pending, and warming would leave burn on "unknown" for good whenever 7d is
  # not projecting. The cost is a session idle past its own 5h reset (the payload
  # drops the expired window) resting on 7d alone, as its hidden gauge does.
  if [ "${_CUR5_NONE:-0}" = 1 ]; then
    _B5_STATE=idle; _B5_ETA=inf; _B5_RATE="0.0000000000"; _B5_TTR=0
  elif [ "$VL_LIMIT_SYNC" = 1 ] && [ "${_STATE_RL5_VALID:-0}" = 1 ] \
     && [ $(( NOW + _B5_TTR )) -ne "${_STATE_RL5_RST:-0}" ]; then
    _B5_STATE=warming; _B5_ETA=inf; _B5_RATE="0.0000000000"; _B5_TTR=0
  fi
  # The ownership rule covers the projection too, not just the gauge, and it has
  # to be the SAME rule: burn can bind to the 7d window, so any source seg_limit7d
  # is willing to display must also be the source the ETA is projected from, or
  # the bar and the gauge report different windows in one render.
  if [ "$VL_LIMIT_SYNC" = 1 ] && [ "${_STATE_RL7_VALID:-0}" = 1 ]; then
    burn_eta_7d "$_STATE_RL7_PCT" "$_STATE_RL7_RST"
  elif [ "${_CUR7_VALID:-0}" = 1 ]; then burn_eta_7d "$_CUR7_PCT" "$_CUR7_RST"
  else burn_eta_7d "" ""; fi
  [ "$_B5_ETA" != inf ] && f5=1
  [ "$_B7_ETA" != inf ] && f7=1
  if [ "$f5" = 1 ] && { [ "$f7" = 0 ] || [ "$_B5_ETA" -le "$_B7_ETA" ]; }; then
    _BURN_STATE=active; _BURN_LABEL=5h; _BURN_ETA=$_B5_ETA; _BURN_RATE=$_B5_RATE; _BURN_TTR=$_B5_TTR
  elif [ "$f7" = 1 ]; then
    _BURN_STATE=active; _BURN_LABEL=7d; _BURN_ETA=$_B7_ETA; _BURN_RATE=$_B7_RATE; _BURN_TTR=$_B7_TTR
  else
    _BURN_ETA=inf; _BURN_RATE="0.0000000000"; _BURN_TTR=0; _BURN_LABEL=""
    if [ "$_B5_STATE" = idle ]; then _BURN_STATE=idle; else _BURN_STATE=warming; fi
  fi
}

seg_burn() {  # range-to-empty ETA until the binding 5h/7d limit hits 100% at the recent burn rate
  if [ "${_STATE_READY:-0}" = 1 ]; then
    # Same sources the gauges accept: once a synced store can render 5h/7d for a
    # session that has reported nothing itself, hiding only the projection would
    # leave a gap between two segments that are describing the same windows.
    [ "${_CUR5_VALID:-0}" = 1 ] || [ "${_CUR7_VALID:-0}" = 1 ] \
      || [ "${_STATE_RL5_VALID:-0}" = 1 ] || [ "${_STATE_RL7_VALID:-0}" = 1 ] || return 0
  else
    [ -n "$fh_pct" ] || [ -n "$wd_pct" ] || return 0
  fi
  # _BURN_* is precomputed once per render (see the burn_estimate call beside the
  # sampler below), so the visible and float passes share one computation.
  local bg="${VL_BG_BURN:-$VL_BG_5H}"
  # Nothing to project yet. Idle (stopped burning) is genuinely all-good → dim ✓.
  # Warming (no samples yet, e.g. a fresh install) is "unknown", not healthy → a
  # distinct dim … so a cold start doesn't read as a reassuring green check.
  if [ "$_BURN_STATE" != "active" ]; then
    fg "$VL_FG_DIM"
    if [ "$_BURN_STATE" = "warming" ]; then
      push "$bg" "${_FG} ${VL_BURN_GLYPH} … "
    else
      push "$bg" "${_FG} ${VL_BURN_GLYPH} ✓ "
    fi
    return 0
  fi
  local eta="$_BURN_ETA" ttr="$_BURN_TTR" col win
  # All good: the projected empty is longer than the limit's whole window, so at
  # this pace you couldn't run it dry even from a fresh window — show ✓, not a
  # meaningless multi-day countdown. The window is per-limit (5h vs 7d).
  case "$_BURN_LABEL" in 5h) win=18000 ;; *) win=604800 ;; esac
  if [ "$eta" -gt "$win" ]; then
    fg "$VL_FG_OK"
    push "$bg" "${_FG} ${VL_BURN_GLYPH} ✓ "
    return 0
  fi
  if   [ "$eta" -le "$ttr" ];               then col="$VL_FG_HOT"
  elif [ $(( 10 * ttr )) -ge $(( 8 * eta )) ]; then col="$VL_FG_WARN"
  else                                            col="$VL_FG_OK"; fi
  fmt_eta "$eta"
  fg "$col"
  push "$bg" "${_FG} ${VL_BURN_GLYPH} ${_BURN_LABEL} ⇢ ${_ETA} "
}

pct_fg() {  # → _PFG (a color spec) ; $1=pct
  local pct="${1:-0}"
  if   [ "$pct" -ge "$VL_HOT_PCT" ];  then _PFG="$VL_FG_HOT"
  elif [ "$pct" -ge "$VL_WARN_PCT" ]; then _PFG="$VL_FG_WARN"
  else                                     _PFG="$VL_FG_OK"; fi
}

trunc() {  # → _TR ; $1 clipped to $2 visible chars, middle-truncated with … ; $2=0 → unchanged
  local s="$1" max="${2:-0}" head tail start
  case "$max" in (''|*[!0-9]*) max=0 ;; esac
  if [ "$max" -le 0 ] || [ "${#s}" -le "$max" ]; then _TR="$s"; return; fi
  if [ "$max" -lt 3 ]; then _TR="${s:0:max}"; return; fi   # no room for head+…+tail
  # Keep head and tail so names sharing a long prefix stay distinguishable.
  head=$(( (max - 1) / 2 )); tail=$(( max - 1 - head )); start=$(( ${#s} - tail ))
  _TR="${s:0:head}…${s:start}"
}

now_strftime() {  # → _T ; $1=strftime fmt. Fork-free; on bash 3.2 from the date call that set NOW.
  # Force C locale so %p is AM/PM (matched/lowercased by the caller), not localized.
  LC_ALL=C printf -v _T "%($1)T" -1 2>/dev/null && return
  case "$1|${_NOW_24:-}" in
    ('%H:%M:%S|'?*)    _T="$_NOW_24" ;;
    ('%H:%M|'?*)       _T="${_NOW_24%:*}" ;;
    ('%I:%M:%S %p|'?*) _T="$_NOW_12" ;;
    ('%I:%M %p|'?*)    _T="${_NOW_12%:*} ${_NOW_12##* }" ;;
    (*)                _T=$(LC_ALL=C exec date "+$1") ;;
  esac
}

# JSON-string escape for the --subagent output protocol → _JS. Pure bash so the
# per-row loop stays fork-free. Escapes \ " and the JSON control shorthands,
# maps ESC to \u001b (ANSI colors survive the round-trip), drops any other
# control character. Untrusted panel fields are scrubbed at the jq extraction
# (see the --subagent block), so the ESC mapping only sees our own codes.
json_escape() {
  local s="$1" out="" c i n
  case "$s" in
    (*[\"\\[:cntrl:]]*) ;;
    (*) _JS="$s"; return 0 ;;
  esac
  n=${#s}
  for ((i=0; i<n; i++)); do
    c="${s:i:1}"
    case "$c" in
      '"')     out+='\"'      ;;
      '\')     out+='\\'      ;;
      $'\033') out+='\u001b'  ;;
      $'\t')   out+='\t'      ;;
      $'\n')   out+='\n'      ;;
      $'\r')   out+='\r'      ;;
      [[:cntrl:]]) ;;
      *)       out+="$c"      ;;
    esac
  done
  _JS="$out"
}

# Resolved model ID → short display name → _MS. The subagent panel's per-task
# model is an ID (claude-haiku-4-5-20251001), not the main statusline's
# display_name. Strip claude- and a trailing date stamp, dot the version and
# capitalize the family: any family of plain lowercase letters, so a new one
# (fable, then mythos) needs no entry here. bash 3.2 has no ${var^}, hence the
# lookup. Anything else passes through verbatim — never wrong, merely verbose.
model_short() {
  local s="$1" fam ver lo=abcdefghijklmnopqrstuvwxyz up=ABCDEFGHIJKLMNOPQRSTUVWXYZ i
  _MS="$1"
  case "$s" in (claude-*) ;; (*) return 0 ;; esac
  s="${s#claude-}"
  case "$s" in (*']') s="${s%[[]*}" ;; esac  # context suffix, e.g. claude-opus-5-5[1m]
  case "$s" in (*-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) s="${s%-*}" ;; esac
  fam="${s%%-*}" ; ver="${s#"$fam"}" ; ver="${ver#-}"
  case "$ver" in (''|*[!0-9-]*) return 0 ;; esac
  case "$fam" in (''|*[!abcdefghijklmnopqrstuvwxyz]*) return 0 ;; esac
  i="${lo%%"${fam:0:1}"*}"
  _MS="${up:${#i}:1}${fam:1} ${ver//-/.}"
}

# ── Git state (single subprocess, parsed once, used by git/stash segments) ──
# All git below is read-only probing. Disable git's optional index lock so a
# frequently-refreshed statusline never rewrites the index or contends for
# index.lock with a real git operation (notably on Windows). Set once, inherited
# by every git call here.
export GIT_OPTIONAL_LOCKS=0
GIT_BRANCH="" GIT_MARKS="" GIT_AB="" GIT_DIRTY=0 GIT_ROOT=""
_GIT=git _GC=""
# Apple's /usr/bin/git is an xcrun shim: it looks up the selected developer
# directory, then runs the real git, which costs about 3.6 ms on every call. When
# the git on PATH is that shim, follow the same selection with path tests alone.
# Resolved on every render, so `xcode-select -s` takes effect at once; anything
# unexpected keeps the shim.
git_bin() {  # -> _GIT
  local d rest="$PATH:"
  _GIT=git
  case "${OSTYPE:-}" in (darwin*) ;; (*) return 0 ;; esac
  [ -z "${TOOLCHAINS:-}" ] || return 0
  while [ -n "$rest" ]; do                   # as bash looks it up: an empty entry is .
    d="${rest%%:*}"; rest="${rest#*:}"
    [ -f "${d:-.}/git" ] && [ -x "${d:-.}/git" ] && break
  done
  [ "$d" = /usr/bin ] || return 0
  if   [ -n "${DEVELOPER_DIR:-}" ];      then d="$DEVELOPER_DIR"
  elif [ -L /var/select/developer_dir ]; then d=/var/select/developer_dir  # seen on macOS 27
  elif [ -L /var/db/xcode_select_link ]; then d=/var/db/xcode_select_link  # older releases
  elif [ -d /Applications/Xcode.app/Contents/Developer ]; then d=/Applications/Xcode.app/Contents/Developer
  else d=/Library/Developer/CommandLineTools; fi
  [ -f "$d/usr/bin/git" ] && [ -x "$d/usr/bin/git" ] && _GIT="$d/usr/bin/git"
  return 0
}
# The .git directory shared by every worktree of the repository that holds $1,
# from the files git itself reads, so seg_project and seg_stash need no git call.
# Covers a plain repository and a linked worktree. Every other shape (symlinked
# path, bare repository, submodule, relative gitdir, reftable, GIT_* overrides, a
# Windows drive path) returns 1 with _GC empty, and the caller asks git instead.
git_common() {  # $1=absolute dir -> _GC
  local d="${1%/}" p l gc=""
  _GC=""
  [ -z "${GIT_DIR:-}${GIT_COMMON_DIR:-}${GIT_WORK_TREE:-}${GIT_CEILING_DIRECTORIES:-}${GIT_OBJECT_DIRECTORY:-}" ] || return 1
  case "$d/" in (*//*|*/./*|*/../*) return 1 ;; (/*) ;; (*) return 1 ;; esac
  while [ -n "$d" ]; do
    [ ! -L "$d" ] || return 1                 # git names the physical path
    p="$d/.git"
    if [ -L "$p" ]; then return 1
    elif [ -d "$p" ]; then
      [ ! -e "$p/commondir" ] || return 1
      gc="$p"; break
    elif [ -f "$p" ]; then
      { IFS= read -r l < "$p"; } 2>/dev/null || return 1
      case "$l" in ("gitdir: /"*) p="${l#gitdir: }" ;; (*) return 1 ;; esac
      # ../.. below is taken from the text, so the path must be a plain one there.
      case "$p/" in (*//*|*/./*|*/../*) return 1 ;; esac
      [ ! -L "$p" ] && [ ! -L "${p%/*}" ] || return 1
      [ -f "$p/commondir" ] || return 1
      { IFS= read -r l < "$p/commondir"; } 2>/dev/null || return 1
      [ "$l" = ../.. ] || return 1
      gc="${p%/*}"; gc="${gc%/*}"; break
    fi
    [ ! -f "$d/HEAD" ] || return 1            # maybe a bare repository
    d="${d%/*}"
  done
  [ -n "$gc" ] && [ ! -L "$gc" ] && [ ! -L "${gc%/*}" ] || return 1
  [ -f "$gc/HEAD" ] && [ -d "$gc/objects" ] && [ -d "$gc/refs" ] && [ ! -e "$gc/reftable" ] || return 1
  _GC="$gc"
}
# Parse `git status --porcelain=v2 --branch` into read_git's locals. The headers
# come first, then the 1/2/u entries, then "? ". Testing the text as a whole
# avoids a bash loop turn for every changed or untracked file.
git_parse() {  # $1=status text -> oid head a b staged unstaged untracked
  local LC_ALL=C nl=$'\n' t hdr
  t="$nl$1"
  hdr="${t%%"$nl"[12u?]" "*}$nl"              # the header block alone
  case "$hdr" in (*"$nl# branch.oid "*)  oid="${hdr#*"$nl# branch.oid "}";   oid="${oid%%"$nl"*}" ;; esac
  case "$hdr" in (*"$nl# branch.head "*) head="${hdr#*"$nl# branch.head "}"; head="${head%%"$nl"*}" ;; esac
  case "$hdr" in (*"$nl# branch.ab "*)
    a="${hdr#*"$nl# branch.ab "}"; a="${a%%"$nl"*}"; b="${a#* -}"; a="${a%% *}"; a="${a#+}" ;;
  esac
  case "$t" in (*"$nl? "*) untracked=1 ;; esac
  case "$t" in (*"$nl"[12]" "[!.]*) staged=1 ;; esac
  case "$t" in (*"$nl"[12]" "?[!.]*|*"$nl"u" "*) unstaged=1 ;; esac
}
read_git() {
  local oid="" head="" a="" b="" staged=0 unstaged=0 untracked=0 hit=0 out="" had_c=0
  local gdir="$CORALLINE_DIR/git" gname gfile="" gstamp gcwd gbr gmarks gab
  [ -n "$cwd" ] || return
  # Optional TTL cache (VL_GIT_CACHE_TTL) of the parsed result: one file per cwd,
  # named after it, in CORALLINE_DIR/git, created 0700 because the names are
  # repo paths. A linked directory and link or non-file entries are never used. One
  # line of \x1f-separated fields (a non-whitespace IFS keeps empty ones): stamp,
  # cwd, branch, marks, ahead/behind; no working-tree file names. The cwd field
  # turns a sanitized-name collision into a miss. Entries are published by temp
  # file + mv (one fork per miss, beside the git one it already pays): measured,
  # two sessions rewriting one entry with plain >| let a reader see a complete,
  # newline-terminated line spliced from both once the line reaches ~1000 bytes.
  # A hit reads with builtins only. A name past NAME_MAX is never
  # attempted. The class is spelled out: bash 3.2 matches A-Z by collation.
  if [ "$VL_GIT_CACHE_TTL" -gt 0 ]; then
    gname="${cwd//[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]/_}"
    if [ "${#gname}" -le 255 ] && [ ! -L "$gdir" ]; then
      gfile="$gdir/$gname"
    fi
    if [ -z "$gfile" ]; then :
    elif [ -L "$gfile" ] || { [ -e "$gfile" ] && [ ! -f "$gfile" ]; }; then gfile=""
    elif IFS=$'\x1f' read -r gstamp gcwd gbr gmarks gab 2>/dev/null < "$gfile" \
         && [ "$gcwd" = "$cwd" ] && [ -n "$gbr" ] && [ "${#gstamp}" -le 12 ]; then
      case "$gstamp" in (''|*[!0123456789]*) ;; (*)
        gstamp=$(( 10#$gstamp ))
        if [ "$gstamp" -le "$NOW" ] && [ $(( NOW - gstamp )) -lt "$VL_GIT_CACHE_TTL" ]; then
          GIT_BRANCH=$gbr GIT_MARKS=$gmarks GIT_AB=$gab hit=1
        fi ;;
      esac
    fi
  fi
  if [ "$hit" = 0 ]; then
    # Only a status that exits 0 is cached: one that printed its headers and then
    # failed would otherwise pin incomplete marks for the whole TTL.
    # `exec`: git replaces the substitution's subshell instead of forking again.
    out=$(exec "$_GIT" -C "$cwd" status --porcelain=v2 --branch 2>/dev/null) || gfile=""
    git_parse "$out"
    [ -z "$oid" ] && return                   # not a repo
    if [ "$head" = "(detached)" ] || [ -z "$head" ]; then
      GIT_BRANCH="${oid:0:7}"
    else
      GIT_BRANCH="$head"
    fi
    [ "$staged"    -eq 1 ] && GIT_MARKS="${GIT_MARKS}+"
    [ "$unstaged"  -eq 1 ] && GIT_MARKS="${GIT_MARKS}!"
    [ "$untracked" -eq 1 ] && GIT_MARKS="${GIT_MARKS}?"
    [ "${a:-0}" -gt 0 ] 2>/dev/null && GIT_AB="${GIT_AB}⇡${a}"
    [ "${b:-0}" -gt 0 ] 2>/dev/null && GIT_AB="${GIT_AB}⇣${b}"
    # Writes follow the toks store: none under CORALLINE_NO_SAMPLE, and a new
    # entry first evicts, so the cache holds about TOKS_KEEP cwds (concurrent
    # creations can each add one past it, as in the toks store). The dir is
    # made by the first entry (one mkdir, on a miss that already forked git); an
    # uncreatable one retries it on each miss.
    if [ -n "$gfile" ] && [ "${CORALLINE_NO_SAMPLE:-0}" != 1 ]; then
      if [ ! -e "$gfile" ]; then
        { [ -d "$gdir" ] || mkdir -p -m 700 "$gdir"; } 2>/dev/null
        toks_evict git/
      fi
      # The temp name is short and dot-led: it cannot overflow NAME_MAX, match an
      # entry (those start with _), or count toward eviction's git/* glob.
      # Anything already at that name (a stale temp or a planted link) is removed
      # and this render publishes nothing, so it is never opened: noclobber alone
      # refuses only a regular file and would open a link to a FIFO and block.
      # noclobber (O_EXCL, as in state_burn_lead) still covers a regular file
      # appearing between that test and the open. All builtins until the mv.
      # ponytail: a render killed between printf and mv leaves one .tmp.<pid>;
      # nothing sweeps them, add one if they are ever seen piling up.
      if [ -e "$gdir/.tmp.$$" ] || [ -L "$gdir/.tmp.$$" ]; then
        rm -f "$gdir/.tmp.$$" 2>/dev/null
      else
        case $- in *C*) had_c=1 ;; esac
        set -C
        { printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\n' "$NOW" "$cwd" "$GIT_BRANCH" "$GIT_MARKS" "$GIT_AB" \
            > "$gdir/.tmp.$$" && mv -f "$gdir/.tmp.$$" "$gfile"; } 2>/dev/null \
          || { { [ -e "$gdir/.tmp.$$" ] || [ -L "$gdir/.tmp.$$" ]; } && rm -f "$gdir/.tmp.$$" 2>/dev/null; }
        [ "$had_c" = 1 ] || set +C
      fi
    fi
  fi
  case "$_SEG_SCAN" in (*" project "*|*" stash "*) git_common "$cwd" ;; esac
  # Stable project name (seg_project): basename of the MAIN repo root, which is
  # shared by every linked worktree — so it stays constant whichever worktree
  # you're in. Resolved only when the project segment is enabled; git runs only
  # for a layout that git_common leaves to it.
  case "$_SEG_SCAN" in *" project "*)
    local cdir="$_GC"
    [ -n "$cdir" ] || cdir=$(exec "$_GIT" -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
    [ -n "$cdir" ] || cdir=$(exec "$_GIT" -C "$cwd" rev-parse --show-toplevel 2>/dev/null)
    if [ -n "$cdir" ]; then
      cdir="${cdir%/}" ; cdir="${cdir%/.git}"
      GIT_ROOT="${cdir##*/}"
    fi ;;
  esac
  [ -n "$GIT_MARKS" ] && GIT_DIRTY=1
}
# ── Segments ─────────────────────────────────────────────────────────────────
# Each seg_* appends (background, text, visible width) to the segment arrays.
ESC=$'\033'
# Visible DISPLAY WIDTH (terminal columns) of $1, ANSI stripped → SEG_LEN_R.
# Decodes UTF-8 straight from the bytes (LC_ALL=C forced locally) so the count is
# correct no matter what $LANG is. This matters: Git Bash usually leaves LANG empty,
# where ${#s} counts *bytes* — a 5-glyph "▰▰▰▱▱" bar then reads as 15 and a CJK path
# char as 3, inflating every segment so the auto-layout wrap fires far too early.
# Wide CJK / kana / Hangul / fullwidth / emoji code points count as 2 columns,
# combining and zero-width marks as 0, everything else as 1. Pure bash, no subprocess.
text_width() {
  local s="$1" plain="" LC_ALL=C n i b cp c2 c3 c4 w=0
  while [ "${s#*$ESC}" != "$s" ]; do          # strip CSI "...m" color escapes
    plain+="${s%%$ESC*}"
    s="${s#*$ESC}" ; s="${s#*m}"
  done
  plain+="$s"
  # Printable ASCII is one column each and is most of every segment: count it in
  # one expansion and walk only what is left (glyphs, CJK, stray bytes). Under
  # the local LC_ALL=C one character is one byte and [[:print:]] matched exactly
  # 0x20-0x7E on macOS (bash 3.2 and 5.3) and Linux; test-width's CJK cases fail
  # if a C locale ever counts a high byte as printable. A range would follow the
  # collation on 3.2. Only up to 256 bytes: bash 3.2 does this expansion in
  # quadratic time, and past a few hundred bytes the plain walk is faster there.
  # Malformed UTF-8 is measured approximately either way; with the ASCII gone, a
  # truncated sequence can also take bytes of the next non-ASCII character.
  if [ "${#plain}" -le 256 ]; then
    s="${plain//[[:print:]]/}"
    w=$(( ${#plain} - ${#s} )) ; plain="$s"
  fi
  n=${#plain} ; i=0
  while [ "$i" -lt "$n" ]; do
    printf -v b '%d' "'${plain:i:1}" ; [ "$b" -lt 0 ] && b=$((b + 256))
    if   [ "$b" -lt 192 ]; then cp=$b ; i=$((i + 1))                  # ASCII / stray byte
    elif [ "$b" -lt 224 ]; then                                      # 2-byte sequence
      printf -v c2 '%d' "'${plain:i+1:1}" ; [ "$c2" -lt 0 ] && c2=$((c2 + 256))
      cp=$(( (b - 192) * 64 + (c2 - 128) )) ; i=$((i + 2))
    elif [ "$b" -lt 240 ]; then                                      # 3-byte sequence
      printf -v c2 '%d' "'${plain:i+1:1}" ; [ "$c2" -lt 0 ] && c2=$((c2 + 256))
      printf -v c3 '%d' "'${plain:i+2:1}" ; [ "$c3" -lt 0 ] && c3=$((c3 + 256))
      cp=$(( (b - 224) * 4096 + (c2 - 128) * 64 + (c3 - 128) )) ; i=$((i + 3))
    else                                                             # 4-byte sequence
      printf -v c2 '%d' "'${plain:i+1:1}" ; [ "$c2" -lt 0 ] && c2=$((c2 + 256))
      printf -v c3 '%d' "'${plain:i+2:1}" ; [ "$c3" -lt 0 ] && c3=$((c3 + 256))
      printf -v c4 '%d' "'${plain:i+3:1}" ; [ "$c4" -lt 0 ] && c4=$((c4 + 256))
      cp=$(( (b - 240) * 262144 + (c2 - 128) * 4096 + (c3 - 128) * 64 + (c4 - 128) )) ; i=$((i + 4))
    fi
    if [ "$cp" -lt 768 ]; then w=$((w + 1)) ; continue ; fi          # ASCII + Latin fast path
    if   { [ "$cp" -ge 768 ]   && [ "$cp" -le 879 ]; }   \
      || { [ "$cp" -ge 8203 ]  && [ "$cp" -le 8207 ]; }  \
      || { [ "$cp" -ge 65024 ] && [ "$cp" -le 65039 ]; }; then
      :                                                              # combining / ZWSP / variation selector → 0 cols
    elif { [ "$cp" -ge 4352 ]   && [ "$cp" -le 4447 ]; }   \
      || { [ "$cp" -ge 11904 ]  && [ "$cp" -le 42191 ]; }  \
      || { [ "$cp" -ge 44032 ]  && [ "$cp" -le 55203 ]; }  \
      || { [ "$cp" -ge 63744 ]  && [ "$cp" -le 64255 ]; }  \
      || { [ "$cp" -ge 65040 ]  && [ "$cp" -le 65049 ]; }  \
      || { [ "$cp" -ge 65072 ]  && [ "$cp" -le 65103 ]; }  \
      || { [ "$cp" -ge 65280 ]  && [ "$cp" -le 65376 ]; }  \
      || { [ "$cp" -ge 65504 ]  && [ "$cp" -le 65510 ]; }  \
      || { [ "$cp" -ge 127744 ] && [ "$cp" -le 129791 ]; } \
      || { [ "$cp" -ge 131072 ] && [ "$cp" -le 262143 ]; }; then
      w=$((w + 2))                                                   # East-Asian wide / fullwidth / emoji → 2 cols
    else
      w=$((w + 1))
    fi
  done
  SEG_LEN_R=$w
}
push() {
  # SEG_LEN[] is read only by the auto-layout wrap; fixed-layout print_range never
  # touches it, so skip the per-char width scan entirely outside auto layout.
  if [ "$VL_LAYOUT" = "auto" ]; then text_width "$2" ; else SEG_LEN_R=0 ; fi
  SEG_BGS[${#SEG_BGS[@]}]="$1"
  SEG_TXT[${#SEG_TXT[@]}]="$2"
  SEG_LEN[${#SEG_LEN[@]}]="$SEG_LEN_R"
}

seg_project() {  # repo-root name in a repo; falls back to dir outside one (unless dir is already shown)
  if [ -z "$GIT_ROOT" ]; then
    case "$_SEG_ROWS" in *" dir "*) return 0 ;; esac
    seg_dir; return
  fi
  fg "$VL_FG_TEXT"; trunc "$GIT_ROOT" "$VL_NAME_MAX"
  push "${VL_BG_PROJECT:-$VL_BG_DIR}" "${BOLD}${_FG} ${VL_PROJECT_GLYPH} ${_TR} ${NORM}"
}

seg_dir() {  # current directory, long paths collapsed to ~/a/…/z
  [ -n "$cwd" ] || return 0
  local dhome="${VL_DISPLAY_HOME:-$HOME}" short="$cwd" n last
  while [ "${#dhome}" -gt 1 ] && [ "${dhome%/}" != "$dhome" ]; do dhome="${dhome%/}"; done
  if [ -n "$dhome" ] && [ "$dhome" != "/" ]; then
    if [ "$cwd" = "$dhome" ]; then short="~"
    elif [ "${cwd#"$dhome/"}" != "$cwd" ]; then short="~/${cwd#"$dhome/"}"
    fi
  fi
  # set -f: the split must not glob, or a directory named "a*" is replaced by
  # whatever matches it in the render's working directory
  local IFS='/' nog=0
  case $- in (*f*) ;; (*) set -f; nog=1 ;; esac
  set -- $short
  [ "$nog" = 0 ] || set +f
  n=$#
  if [ "$n" -gt "$VL_PATH_DEPTH" ]; then
    eval "last=\${$n}"
    short="$1/$2/…/$last"
  fi
  fg "$VL_FG_TEXT"
  push "$VL_BG_DIR" "${BOLD}${_FG} ${short} ${NORM}"
}

seg_git() {  # branch with staged/modified/untracked and ahead/behind counts
  [ -n "$GIT_BRANCH" ] || return 0
  local bgc="$VL_BG_GIT_OK"
  [ "$GIT_DIRTY" -eq 1 ] && bgc="$VL_BG_GIT_DIRTY"
  fg "$VL_FG_TEXT"; trunc "$GIT_BRANCH" "$VL_NAME_MAX"
  push "$bgc" "${BOLD}${_FG} ⎇ ${_TR}${GIT_MARKS}${GIT_AB} ${NORM}"
}

seg_model() {  # active Claude model (or model-relay's active non-Claude model when VL_RELAY_MODEL=1)
  if [ "$VL_RELAY_MODEL" = "1" ] && [ -n "${relay:-}" ]; then
    case "${relay_kind:-}:$relay" in
      (pinned:claude|pinned:claude/*|failover:claude|failover:claude/*) ;;
      (pinned:*|failover:*)
        trunc "$relay" "$VL_NAME_MAX"
        fg "$VL_FG_TEXT"
        push "$VL_BG_MODEL" "${BOLD}${_FG} ◆ ${_TR} ${NORM}"
        return 0
        ;;
    esac
  fi
  [ -n "$model" ] || return 0
  local shown="${model#Claude }"
  if [ "$VL_MODEL_STRIP_EFFORT" = "1" ]; then
    case "$shown" in
      *' ('[Ll][Oo][Ww]')')             shown="${shown% (*}" ;;
      *' ('[Mm][Ee][Dd][Ii][Uu][Mm]')') shown="${shown% (*}" ;;
      *' ('[Hh][Ii][Gg][Hh]')')         shown="${shown% (*}" ;;
      *' ('[Xx][Hh][Ii][Gg][Hh]')')     shown="${shown% (*}" ;;
      *' ('[Mm][Aa][Xx]')')             shown="${shown% (*}" ;;
    esac
  fi
  fg "$VL_FG_TEXT"
  push "$VL_BG_MODEL" "${BOLD}${_FG} ◆ ${shown} ${NORM}"
}

seg_ctx() {  # context-window gauge with input/output/cache token counts
  if [ -z "$ctx_pct" ]; then
    [ "$VL_CTX_ALWAYS_SHOW" = 1 ] && [ "${_JSON_OK:-0}" = 1 ] \
      && [ "${_CTX_EMPTY:-0}" = 1 ] || return 0
  fi
  local ci fgc fgd ti to tcr tcw
  if [ -n "$ctx_pct" ]; then printf -v ci '%.0f' "$ctx_pct" 2>/dev/null || ci=0
  else ci=0
  fi
  make_bar "$ci"; pct_fg "$ci"
  fg "$_PFG";       fgc="$_FG"
  fg "$VL_FG_DIM";  fgd="$_FG"
  fmt_tok "$tok_in"; ti="$_TOK"
  fmt_tok "$tok_out"; to="$_TOK"
  if [ "$VL_CTX_CACHE_TOKENS" = "0" ]; then
    push "$VL_BG_CTX" "${fgc} ${VL_CTX_GLYPH} ${_BAR} ${ci}% ${fgd}↑${ti} ↓${to} "
  else
    fmt_tok "$tok_cr"; tcr="$_TOK"
    fmt_tok "$tok_cw"; tcw="$_TOK"
    push "$VL_BG_CTX" "${fgc} ${VL_CTX_GLYPH} ${_BAR} ${ci}% ${fgd}↑${ti} ↓${to} cr:${tcr} cw:${tcw} "
  fi
}

seg_cache() {  # prompt-cache hit ratio, and the countdown to the cache expiring
  [ -n "$cache_pct" ] || return 0
  local v fgc dfg left diff
  printf -v v '%.0f' "$cache_pct" 2>/dev/null || v=0
  # Inverted thresholds: cache hits are the good outcome, so 98% must read green
  # where the same number on a usage gauge reads red.
  pct_fg $(( 100 - v ))
  fg "$_PFG"; fgc="$_FG"
  fg "$VL_FG_DIM"; dfg="$_FG"
  # The percentage is the session's cumulative hit ratio, so it stays true after the
  # cache goes cold and is never zeroed. What changes is whether anything about it is
  # still live, and that has to be visible: without a marker a cold pill and a warm
  # one differ only by an absence, which reads as 98% of a cache that is gone.
  # expires_at keeps its last value once the cache goes cold and is absent entirely
  # when the cache never went warm; both are the same thing to read, so both take the
  # marker. Under an hour the countdown carries seconds, because the short TTL is 5
  # minutes and a minute-only countdown would sit on 4m for most of it; from an hour
  # up they are dropped, where the long TTL has no use for that precision and the pill
  # stays narrow. The row only refreshes on payload events, so read the countdown as
  # the value at the last render, not a live clock.
  left="${dfg}cold"
  if to_epoch "$cache_exp"; then
    diff=$(( _EP - NOW ))
    if [ "$diff" -gt 0 ]; then
      fmt_duration $(( diff * 1000 )) $(( diff < 3600 ))
      left="${dfg}↺${_DUR}"
    fi
  fi
  push "${VL_BG_CACHE:-$VL_BG_CTX}" "${fgc} ${VL_CACHE_GLYPH} ${v}% ${left} "
}

# Output speed of the last response. Neither payload field is a rate:
# context_window.total_output_tokens is the LAST response's output (despite the
# name), and cost.total_api_duration_ms is the process-wide sum of API wall time
# (every request: subagents, side queries, retries, prefill). So each render keeps
# an anchor (api total, last-response key, rate) in a per-session file, and the
# rate is the new response's tokens over the API time that landed since. Only a
# render where the total grew can close a response: a render that sees a new
# response before its duration lands leaves the anchor alone. A grown total with
# the same response is foreign time and is absorbed into the anchor rather than
# charged to the next response; parallel work that lands in the same interval
# still reads low, which the payload cannot separate. That rate includes prefill,
# so it is only the fallback: see toks_transcript for the decode rate and TTFT.
# One file per session, never shared: with refreshInterval every open session
# renders each second, so a shared slot was observed ping-ponging between two
# idle-and-active sessions and re-anchoring both forever. Reads and writes are
# builtins (no fork); a torn or foreign line fails validation and re-anchors.
# Line: "sid api key rate tkey t_api decode ttft tries", "-" for empty (a
# whitespace IFS would collapse an empty middle field). tkey/t_api/decode/ttft are
# the last transcript resolution; tries counts lookups that found nothing since it.
# The sid must be lowercase hex and dashes (a Claude Code session UUID); the
# classes are spelled out because bash 3.2 matches [a-f] by locale collation.
TOKS_KEEP=32                    # internal: toks-* files kept in CORALLINE_DIR (and git/ cache entries)
TOKS_TAIL=1048576               # internal: transcript bytes read to find a response
TOKS_TRIES=3                    # internal: lookups per response before it is given up
toks_sample() {  # once per render → _TOKS_OK, _TOKS_RATE, _TOKS_DEC, _TOKS_TTFT ("" = none)
  _TOKS_OK=0; _TOKS_RATE=""; _TOKS_DEC=""; _TOKS_TTFT=""
  case "$api_ms" in (''|*[!0-9]*) return 0 ;; esac
  case "$sid" in ([0123456789abcdef]*) ;; (*) return 0 ;; esac
  case "$sid" in (*[!0123456789abcdef-]*) return 0 ;; esac
  local file="$CORALLINE_DIR/toks-$sid"
  # A link or a non-file under this name is not ours: never read through it, never
  # write through it, and never treat it as missing (that would evict every render).
  [ -L "$file" ] && return 0
  [ -e "$file" ] && [ ! -f "$file" ] && return 0
  _TOKS_OK=1
  # 10#: a digits-only value with a leading zero is octal to $(( )), and an 8 or 9
  # in it aborts the whole script on bash 3.2.
  api_ms=$(( 10#$api_ms ))
  local in="" out="" key s_sid="" s_ms="" s_key="" s_rate="" t_key="" t_api="" t_dec="" t_ttft=""
  local p_try="" dirty=0
  case "$tok_in" in (''|*[!0-9]*) ;; (*) in=$(( 10#$tok_in )) ;; esac
  case "$tok_out" in (''|*[!0-9]*) ;; (*) out=$(( 10#$tok_out )) ;; esac
  key="${in:-$tok_in}:${out:-$tok_out}"
  [ -f "$file" ] && read -r s_sid s_ms s_key s_rate t_key t_api t_dec t_ttft p_try 2>/dev/null < "$file"
  case "$s_ms" in (''|*[!0-9]*) s_sid="" ;; (*) s_ms=$(( 10#$s_ms )) ;; esac
  case "$t_api" in (''|*[!0-9]*) t_key=""; t_api=0 ;; (*) t_api=$(( 10#$t_api )) ;; esac
  case "$p_try" in (''|*[!0-9]*) p_try=0 ;; (*) p_try=$(( 10#$p_try )) ;; esac
  case "$s_rate" in (''|*[!0-9]*) s_rate="" ;; (*) s_rate=$(( 10#$s_rate )) ;; esac
  case "$t_dec" in (''|*[!0-9]*) t_dec="" ;; (*) t_dec=$(( 10#$t_dec )) ;; esac
  case "$t_ttft" in (''|*[!0-9]*) t_ttft="" ;; (*) t_ttft=$(( 10#$t_ttft )) ;; esac
  [ "$t_key" = - ] && t_key=""
  if [ "$s_sid" != "$sid" ] || [ "$api_ms" -lt "$s_ms" ]; then
    s_ms=$api_ms; s_key=$key; s_rate=""
    t_key=""; t_api=$api_ms; t_dec=""; t_ttft=""; p_try=0; dirty=1
  elif [ "$api_ms" -gt "$s_ms" ]; then
    if [ "$key" != "$s_key" ] && [ -n "$out" ]; then
      s_rate=$(( (out * 1000 + (api_ms - s_ms) / 2) / (api_ms - s_ms) ))
    fi
    s_ms=$api_ms; s_key=$key; dirty=1
  fi
  # Transcript step, deliberately apart from the anchor above: it fires on a key it
  # has not resolved once any API time has landed since its last resolution, in
  # whichever order the payload delivers the two. Mid-stream renders (new key, no
  # new time) skip it. A state file that cannot be written never triggers it, so a
  # write failure cannot turn into a read on every render. Tries reset only when a
  # lookup resolves (or gives up), never on a key change: a key that kept changing
  # after API time landed would otherwise read on every render.
  if [ "$key" != "$t_key" ] && [ "$api_ms" -gt "$t_api" ] && [ -n "$in" ] && [ -n "$out" ] \
     && [ "${CORALLINE_NO_SAMPLE:-0}" != 1 ] && [ -f "$transcript" ] \
     && { [ -w "$file" ] || { [ ! -e "$file" ] && [ -w "$CORALLINE_DIR" ]; }; }; then
    toks_transcript "$in" "$out"
    if [ "$_TT" = pending ]; then
      p_try=$(( p_try + 1 )); [ "$p_try" -ge "$TOKS_TRIES" ] && _TT=na
    fi
    case "$_TT" in
      (pending) ;;
      (na) t_key=$key; t_api=$api_ms; t_dec=""; t_ttft=""; p_try=0 ;;
      (*) t_key=$key; t_api=$api_ms; t_dec=${_TT%% *}; t_ttft=${_TT#* }; p_try=0
          [ "$t_ttft" = - ] && t_ttft="" ;;
    esac
    dirty=1
  fi
  _TOKS_RATE=$s_rate; _TOKS_DEC=$t_dec; _TOKS_TTFT=$t_ttft
  [ "$dirty" = 1 ] && [ "${CORALLINE_NO_SAMPLE:-0}" != 1 ] || return 0
  [ -d "$CORALLINE_DIR" ] || mkdir -p "$CORALLINE_DIR" 2>/dev/null
  [ -e "$file" ] || toks_evict
  printf '%s %s %s %s %s %s %s %s %s\n' "$sid" "$s_ms" "$s_key" "${s_rate:--}" "${t_key:--}" \
    "$t_api" "${t_dec:--}" "${t_ttft:--}" "$p_try" 2>/dev/null >| "$file"
}

# Decode rate and TTFT of one response, from the transcript, because the payload
# carries neither. Every streamed block becomes a transcript entry stamped at its
# content_block_stop, and a thinking block also records thinkingDurationMs, its
# start-to-stop time (Claude Code 2.1.287). So for a response that opens with
# thinking: first token ≈ first entry's stamp − thinkingDurationMs, end = last
# entry's stamp, request start ≈ the latest earlier stamp not after the first token.
# The response is the newest message whose usage matches the payload's in and out
# exactly; no match means the transcript has not been flushed yet (pending). A
# response that opens with text or a tool call has no start mark (na). Runs only
# from toks_sample's transcript step: one tail and one jq, bounded per response.
toks_transcript() {  # $1=in $2=out → _TT: "decode ttft_ms" (ttft may be -) | pending | na
  local d t
  _TT=$(tail -c "$TOKS_TAIL" -- "$transcript" 2>/dev/null | jq -Rrn --argjson in "$1" --argjson out "$2" '
    def ms: (.[0:19] + "Z" | fromdateiso8601) * 1000 + ((.[20:23] | tonumber?) // 0);
    def insum: (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0);
    [inputs | fromjson? | select(type == "object")] as $e
    | [range(0; $e | length) | select($e[.].type == "assistant"
        and $e[.].message.usage.output_tokens == $out and ($e[.].message.usage | insum) == $in)] as $hit
    | if ($hit | length) == 0 then "pending"
      else $e[$hit[-1]].message.id as $mid
      | [range(0; $e | length) | select($e[.].type == "assistant" and $e[.].message.id == $mid)] as $mi
      | $e[$mi[0]] as $first | $e[$mi[-1]] as $last
      | if ($first.message.content[0].type? != "thinking") or (($first.thinkingDurationMs // 0) < 2) then "na"
        else (($first.timestamp | ms) - $first.thinkingDurationMs) as $tf
        | ($last.timestamp | ms) as $te
        | if $te <= $tf then "na"
          else ([$e[0:$mi[0]][] | .timestamp? | select(type == "string") | (ms? // empty) | select(. <= $tf)] | max) as $tr
          | "\(($out * 1000 / ($te - $tf) + 0.5) | floor) \(if $tr == null then "-" else ($tf - $tr | floor) end)"
          end
        end
      end' 2>/dev/null)
  _TT=${_TT%$'\r'}               # native Windows jq writes CRLF
  case "$_TT" in (na|pending) return 0 ;; esac
  d=${_TT%% *}; t=${_TT#* }
  case "$d" in (''|*[!0-9]*) _TT=pending; return 0 ;; esac
  case "$t" in (-) ;; (''|*[!0-9]*) _TT=pending ;; esac
}

# Runs only when a session creates its file (its first render, or after being
# evicted), so the steady state stays fork-free. Each creation removes at most
# the single least-recently-written file once TOKS_KEEP is reached, which keeps
# the store near TOKS_KEEP (concurrent creations can each add one past it). Evicting a live but idle session costs it one re-anchor.
# read_git bounds its per-cwd git cache the same way with $1=git/, so
# TOKS_KEEP is also that cache's bound.
toks_evict() {  # $1=path prefix under CORALLINE_DIR (default toks-)
  local f oldest="" n=0
  for f in "$CORALLINE_DIR/${1:-toks-}"*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    n=$(( n + 1 ))
    [ -z "$oldest" ] || [ "$f" -ot "$oldest" ] && oldest="$f"
  done
  [ "$n" -ge "$TOKS_KEEP" ] && [ -n "$oldest" ] && rm -f "$oldest" 2>/dev/null
  return 0
}

seg_toks() {  # output tokens per second of the last response, prefill excluded
  [ "${_TOKS_OK:-0}" = 1 ] && [ "$api_ms" -gt 0 ] || return 0
  # The ground is the dark data segment (ctx), so the inks are the gauge ones every
  # theme tunes for it, as ctx and cache use: the value in OK, the unit in DIM.
  # VL_FG_TEXT is the pastel-pill ink and reads dark on dark in seven of the ten
  # themes (catppuccin, dracula, nord, tokyo-night, lunar-pink, morning-haze, reverie).
  # The value is the last resolved decode rate. When the last response could not be
  # resolved (no opening thinking block), the prefill-inclusive rate stands in with
  # ≥, since it can only understate the decode rate.
  local bg="${VL_BG_TOKS:-$VL_BG_CTX}" g="${VL_TOKS_GLYPH:+$VL_TOKS_GLYPH }" fgd v pre=""
  fg "$VL_FG_DIM"; fgd="$_FG"
  if [ -n "$_TOKS_DEC" ]; then v=$_TOKS_DEC
  elif [ -n "$_TOKS_RATE" ]; then v=$_TOKS_RATE; pre="≥"
  else
    push "$bg" "${fgd} ${g}… tok/s "
    return 0
  fi
  fmt_tok "$v"
  fg "$VL_FG_OK"
  push "$bg" "${_FG} ${g}${pre}${_TOK} ${fgd}tok/s "
}

seg_ttft() {  # time to first token of the last response that opened with thinking
  [ "${_TOKS_OK:-0}" = 1 ] && [ -n "$_TOKS_TTFT" ] || return 0
  local bg="${VL_BG_TTFT:-$VL_BG_CTX}" g="${VL_TTFT_GLYPH:+$VL_TTFT_GLYPH }" fgd v unit=s t
  fg "$VL_FG_DIM"; fgd="$_FG"
  t=$(( (_TOKS_TTFT + 50) / 100 ))          # tenths of a second
  if [ "$t" -lt 100 ]; then
    printf -v v '%d.%d' $(( t / 10 )) $(( t % 10 ))
  else
    # Whole seconds, rounded like the tenths above: fmt_duration truncates, which
    # would show 9950-9999 ms as "9s", below the "9.9s" of 9900-9949 ms.
    fmt_duration $(( (_TOKS_TTFT + 500) / 1000 * 1000 )) 1; v=$_DUR; unit=""
  fi
  fg "$VL_FG_OK"
  push "$bg" "${_FG} ${g}${v}${fgd}${unit} "
}

limit_pill() {  # $1=label $2=pct $3=resets_at $4=bg $5=canonical pct_milli(optional)
  [ -n "$2" ] || return 0
  local v fgc rst=""
  if [ -n "${5:-}" ]; then state_round_even "$5" 1000; v=$_RE
  else printf -v v '%.0f' "$2" 2>/dev/null || v=0; fi
  make_bar "$v"; pct_fg "$v"
  fg "$_PFG"; fgc="$_FG"
  fmt_countdown "$3"
  if [ -n "$_CD" ]; then fg "$VL_FG_DIM"; rst="${_FG}↺${_CD}"; fi
  push "$4" "${fgc} $1 ${_BAR} ${v}% ${rst} "
}
# With VL_LIMIT_SYNC, render the once-per-render canonical state result.
# A synced window is only "valid" while its reset is still ahead — that holds for
# the payload snapshot (state_gate) and for every store entry (rl_latest) alike.
# Claude Code re-renders an idle session from its last-seen snapshot, so the
# moment a window elapses with no interaction BOTH sources fall invalid in the
# same render and gating the segment on validity blanked it until the next
# keystroke delivered a fresh snapshot. Fall back to the ELAPSED window's last
# reading instead, which needs both halves of the snapshot to have survived
# validation: _CUR*_PCT means the pct passed state_pct, and a _CUR*_RST inside
# (0, NOW] means state_payload_epoch parsed a reset that has since passed. A
# missing or malformed reset leaves _CUR*_RST at 0 and must NOT render, or the
# bar would claim an elapsed window that was never observed; a reset beyond the
# window ceiling is the corrupt/sentinel snapshot rejected in #32 and must not
# render a countdown days or years out. limit_pill shows an elapsed reset as
# "now", which is what v0.11 displayed here.
# The fallback is for a window that JUST elapsed, so it is bounded by the same
# ceiling that validates a future reset. Claude Code keeps replaying the last
# snapshot an idle session ever received: observed here were sessions still
# reporting 41% for a window that closed 27 hours earlier and 55% for one that
# closed three days earlier. Rendering those as the current window is worse than
# rendering nothing, and past the bound the segment falls through to the store,
# which by construction only holds windows that are still open.
limit_elapsed_ok() {  # $1=canonical pct $2=parsed reset $3=max elapsed age; sets _SLE_OK
  _SLE_OK=0
  [ -n "$1" ] || return 0
  [ "$2" -gt 0 ] && [ "$2" -le "$NOW" ] && [ $(( NOW - $2 )) -le "$3" ] && _SLE_OK=1
  return 0
}
# Ownership is decided once, in rl_choose: this session's own valid reading always
# wins, and the store fills in only when there is none. Requiring
# _CUR*_VALID again HERE did not add protection, it removed the store's documented
# last job — "the sole source whenever this session has no valid reading at all".
# The payload carries rate_limits only once the session has received an API
# response, so a freshly started, resumed, or idle session has no reading of its
# own and blanked both gauges even though the account-level window was known.
# Borrowing then is safe in a way it was not before #61/#62: rl_latest admits an
# entry only while its reset is still ahead of NOW, and garbage-collects every
# entry it outranks, so there is no fossil to inherit. What is still borrowed is
# the highest percentage recorded for the CURRENT window by any session, which is
# an over-estimate when sessions disagree; that is the accepted cost of showing
# the account's window instead of nothing. The store carries no account identity
# and the payload offers nothing to derive one from, so switching Claude accounts
# under one OS account can show the previous account's still-open window until the
# new one's first response lands. That is the same interval in which the gauge used
# to show nothing at all, and it ends as soon as this session has its own reading.
# Both windows use the same rule.
seg_limit5h() {  # 5h rate-limit gauge with reset countdown
  local p="$fh_pct" r="$fh_rst" m=""
  [ "${_OWN_LIMITS:-0}" = 0 ] || { p="${own5_pct:-}"; r="${own5_rst:-}"; }   # VL_RELAY_LIMITS, payload without any window
  if [ "$VL_LIMIT_SYNC" = 1 ]; then
    limit_elapsed_ok "${_CUR5_CANON:-}" "${_CUR5_RST:-0}" "$RL_MAX_5H"
    if [ "${_STATE_RL5_VALID:-0}" = 1 ]; then m=$_STATE_RL5_PCT; r=$_STATE_RL5_RST
    elif [ "$_SLE_OK" = 1 ]; then m=$_CUR5_PCT; r=$_CUR5_RST
    else return 0; fi
    printf -v p '%d.%03d' $(( m / 1000 )) $(( m % 1000 ))
  fi
  limit_pill "5h" "$p" "$r" "$VL_BG_5H" "$m"
}
seg_limit7d() {  # 7d rate-limit gauge with reset countdown
  local p="$wd_pct" r="$wd_rst" m=""
  [ "${_OWN_LIMITS:-0}" = 0 ] || { p="${own7_pct:-}"; r="${own7_rst:-}"; }
  if [ "$VL_LIMIT_SYNC" = 1 ]; then
    limit_elapsed_ok "${_CUR7_CANON:-}" "${_CUR7_RST:-0}" "$RL_MAX_7D"
    if [ "${_STATE_RL7_VALID:-0}" = 1 ]; then m=$_STATE_RL7_PCT; r=$_STATE_RL7_RST
    elif [ "$_SLE_OK" = 1 ]; then m=$_CUR7_PCT; r=$_CUR7_RST
    else return 0; fi
    printf -v p '%d.%03d' $(( m / 1000 )) $(( m % 1000 ))
  fi
  limit_pill "7d" "$p" "$r" "$VL_BG_7D" "$m"
}

seg_cost() {  # session cost in USD
  local raw="${cost:-}" trimmed significand lexical_nonzero unsigned digits integer_part leading_zeroes significant exp_text exp_sign exp_value adjusted_exp fixed integer integer_len fraction parsed fmt LC_ALL=C
  case "${_COST_KIND:-invalid}" in
    missing)
      [ "$VL_COST_ALWAYS_SHOW" = 1 ] && [ "${_JSON_OK:-0}" = 1 ] || return 0
      raw=0
      ;;
    scalar) ;;
    (*) return 0 ;;
  esac

  if [ "${_COST_KIND:-invalid}" = scalar ]; then
    [ "${#raw}" -le 128 ] || return 0
    [[ "$raw" =~ ^\ *[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?\ *$ ]] || return 0
    trimmed="${raw#"${raw%%[! ]*}"}"
    trimmed="${trimmed%"${trimmed##*[! ]}"}"
    raw="$trimmed"
    significand="${trimmed%%[eE]*}"
    case "$significand" in (*[1-9]*) lexical_nonzero=1 ;; (*) lexical_nonzero=0 ;; esac
    case "$trimmed" in (-*) [ "$lexical_nonzero" = 1 ] && return 0 ;; esac
    case "$trimmed" in *[eE]*) exp_text="${trimmed##*[eE]}" ;; *) exp_text=0 ;; esac
    case "$exp_text" in
      (-*) exp_sign=-1; exp_text="${exp_text:1}" ;;
      (+*) exp_sign=1; exp_text="${exp_text:1}" ;;
      (*) exp_sign=1 ;;
    esac
    exp_text="${exp_text#"${exp_text%%[!0]*}"}"
    [ -n "$exp_text" ] || exp_text=0
    [ "${#exp_text}" -le 3 ] || return 0
    [ "$exp_text" -le 308 ] 2>/dev/null || return 0
    exp_value=$exp_text
    [ "$exp_sign" = -1 ] && exp_value=$(( -exp_value ))
    if [ "$lexical_nonzero" = 1 ]; then
      unsigned="${significand#[-+]}"
      case "$unsigned" in (*.*) integer_part="${unsigned%%.*}" ;; (*) integer_part="$unsigned" ;; esac
      digits="${unsigned/./}"
      leading_zeroes="${digits%%[1-9]*}"
      adjusted_exp=$(( exp_value + ${#integer_part} - ${#leading_zeroes} - 1 ))
      [ "$adjusted_exp" -ge -323 ] || return 0
      [ "$adjusted_exp" -le 9 ] || return 0
      if [ "$adjusted_exp" = 9 ]; then
        significant="${digits:${#leading_zeroes}}"
        [[ "$significant" =~ ^10*$ ]] || return 0
      fi
    fi
    parsed=""
    LC_ALL=C printf -v parsed '%.17g' "$raw" 2>/dev/null || :
    case "$parsed" in (*inf*|*nan*|'') return 0 ;; esac
    case "$parsed" in (-0) raw=0; parsed=0 ;; (-*) return 0 ;; esac
    [ "$parsed" = 0 ] && [ "$lexical_nonzero" = 1 ] && return 0
    fixed=""
    LC_ALL=C printf -v fixed '%.17f' "$raw" 2>/dev/null || :
    case "$fixed" in (*inf*|*nan*|'') return 0 ;; esac
    integer="${fixed%%.*}"
    integer="${integer#"${integer%%[!0]*}"}"
    [ -n "$integer" ] || integer=0
    integer_len=${#integer}
    [ "$integer_len" -le 10 ] || return 0
    [ "$integer_len" -ne 10 ] || { [ "$integer" \> 1000000000 ] && return 0; }
    if [ "$integer" = 1000000000 ]; then
      fraction="${fixed#*.}"
      case "$fraction" in *[1-9]*) return 0 ;; esac
    fi
    [ "$parsed" = 0 ] && { [ "$VL_COST_ALWAYS_SHOW" = 1 ] && [ "${_JSON_OK:-0}" = 1 ] || return 0; raw=0; }
  fi

  fmt=""
  LC_ALL=C printf -v fmt "\$%.${VL_COST_DECIMALS}f" "$raw" 2>/dev/null || :
  [ -n "$fmt" ] || return 0
  fg "$VL_FG_TEXT"
  push "$VL_BG_COST" "${_FG} ${fmt} "
}

seg_clock() {  # time, 12h or 24h
  [ "$VL_CLOCK" = "off" ] && return 0
  if [ "$VL_CLOCK" = "24h" ]; then
    [ "$VL_CLOCK_SECONDS" = "1" ] && now_strftime '%H:%M:%S' || now_strftime '%H:%M'
  else
    [ "$VL_CLOCK_SECONDS" = "1" ] && now_strftime '%I:%M:%S %p' || now_strftime '%I:%M %p'
    case "$_T" in *AM) _T="${_T% AM} am" ;; *PM) _T="${_T% PM} pm" ;; esac
  fi
  fg "$VL_FG_TEXT"
  push "$VL_BG_CLOCK" "${_FG} ⊙ ${_T} "
}

seg_lines() {  # lines added/removed this session
  [ "${lines_add:-0}" -gt 0 ] 2>/dev/null || [ "${lines_del:-0}" -gt 0 ] 2>/dev/null || return 0
  local fgo fgh
  fg "$VL_FG_OK";  fgo="$_FG"
  fg "$VL_FG_HOT"; fgh="$_FG"
  push "$VL_BG_LINES" " ${fgo}+${lines_add} ${fgh}-${lines_del} "
}

seg_style() {  # active output style
  [ -n "$out_style" ] && [ "$out_style" != "default" ] || return 0
  fg "$VL_FG_TEXT"
  push "$VL_BG_STYLE" "${_FG} ✎ ${out_style} "
}

seg_duration() {  # session wall-clock duration
  [ "${dur_ms:-0}" -gt 0 ] 2>/dev/null || return 0
  fmt_duration "$dur_ms"
  fg "$VL_FG_TEXT"
  push "$VL_BG_DURATION" "${_FG} ⧖ ${_DUR} "
}

seg_subagents() {  # subagents running / waiting right now (agy only; Claude Code sends no list)
  local r=0 w=0
  case "$subrun"  in (''|*[!0-9]*) ;; (*) r="$subrun"  ;; esac
  case "$subwait" in (''|*[!0-9]*) ;; (*) w="$subwait" ;; esac
  [ "$r" -gt 0 ] || [ "$w" -gt 0 ] || return 0
  fg "$VL_FG_TEXT"
  if [ "$w" -gt 0 ] && [ "$r" -gt 0 ]; then
    push "${VL_BG_SUBAGENTS:-$VL_BG_DURATION}" "${_FG} ⇉ ${r} (${w}!) "
  elif [ "$w" -gt 0 ]; then
    push "${VL_BG_SUBAGENTS:-$VL_BG_DURATION}" "${_FG} ⇉ ${w}! "
  else
    push "${VL_BG_SUBAGENTS:-$VL_BG_DURATION}" "${_FG} ⇉ ${r} "
  fi
}

seg_effort() {  # reasoning effort level (low/medium/high/xhigh/max); glyph ψ is editable
  local eff="$effort"
  [ "$VL_RELAY_MODEL" = "1" ] && [ -n "${relay_effort:-}" ] && eff="$relay_effort"
  [ -n "$eff" ] || return 0
  local label="$eff"
  case "$eff" in (medium) label="med" ;; esac
  fg "$VL_FG_TEXT"
  push "$VL_BG_EFFORT" "${_FG} ψ ${label} "
}

seg_vim() {  # active Vim editor mode (NORMAL/INSERT/VISUAL); hidden when absent
  local label="" bg=""
  case "${vim_mode:-}" in
    (NORMAL)
      bg="${VL_BG_VIM_NORMAL:-$VL_BG_DIR}"
      [ "$VL_VIM_STYLE" = "full" ] && label="NORMAL" || label="N"
      ;;
    (INSERT)
      bg="${VL_BG_VIM_INSERT:-$VL_BG_GIT_OK}"
      [ "$VL_VIM_STYLE" = "full" ] && label="INSERT" || label="I"
      ;;
    (VISUAL|'VISUAL LINE'|'VISUAL BLOCK')
      bg="${VL_BG_VIM_VISUAL:-$VL_BG_COST}"
      [ "$VL_VIM_STYLE" = "full" ] && label="VISUAL" || label="V"
      ;;
    (*) return 0 ;;
  esac
  fg "$VL_FG_TEXT"
  push "$bg" "${_FG} ${label} "
}

# model-relay's state for this session, from the status file its hook writes on
# every change: <config dir>/model-relay-status/<session_id>, one line
# "kind<TAB>label[<TAB>effort]" (kind: claude, pinned, failover, limit, offline,
# direct). The read builtin takes it, so the segment adds no fork. A missing file
# (model-relay not installed, or not yet written) or a line without its newline
# reads as nothing.
relay_sample() {  # → relay_kind, relay, relay_effort ("" = none)
  local LC_ALL=C
  relay_kind="" relay="" relay_effort=""
  # a plain file name only: the id comes from the payload and becomes a path
  case "$sid" in (''|.*|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) return 0 ;; esac
  local f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/model-relay-status/$sid" _line="" _rest=""
  [ ! -L "$f" ] && [ -f "$f" ] || return 0   # -f: a FIFO must not block; ! -L: refuse symlinks
  { IFS= read -r _line < "$f"; } 2>/dev/null || return 0
  _line="${_line%$'\r'}"
  case "$_line" in (*$'\t'*) ;; (*) return 0 ;; esac
  relay_kind="${_line%%$'\t'*}"
  _rest="${_line#*$'\t'}"
  case "$_rest" in
    (*$'\t'*)
      relay="${_rest%%$'\t'*}"
      _rest="${_rest#*$'\t'}"
      relay_effort="${_rest%%$'\t'*}"
      ;;
    (*)
      relay="$_rest"
      relay_effort=""
      ;;
  esac
  case "$relay_kind" in
    (claude|pinned|failover|limit|offline|direct) ;;
    (*) relay_kind="" relay="" relay_effort=""; return 0 ;;
  esac
  relay="${relay%\[*\]}"                     # a [1m]-style context hint is not part of the name
  [ "${#relay}" -le 128 ] || relay="${relay:0:128}"
  # A model id is plain ASCII; anything else (an escape sequence planted in the
  # provider config) is dropped. The class is spelled out: bash 3.2 ranges follow
  # the locale's collation.
  relay="${relay//[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:\/@+ -]/}"
  [ -n "$relay" ] || relay=provider          # a name with nothing left still shows its kind
  case "$relay_effort" in
    (none|minimal|low|medium|med|high|xhigh|max|ultra) ;;
    (*) relay_effort="" ;;
  esac
  case "$relay_kind:$relay" in
    (pinned:claude|pinned:claude/*|failover:claude|failover:claude/*) relay_effort="" ;;
    (pinned:*|failover:*) ;;
    (*) relay_effort="" ;;
  esac
}

seg_relay() {  # model-relay: which model this session talks to (claude, a pinned provider, offline)
  if [ "$VL_RELAY_MODEL" = "1" ] && [ "${relay_kind:-}" = "pinned" ] && [ -n "${relay:-}" ]; then
    case "$relay" in
      (claude|claude/*) ;;
      (*)
        case "${_SEG_DRAWN:-}" in (*" model "*) return 0 ;; esac
        ;;
    esac
  fi
  local p="${relay:-$VL_RELAY_PREVIEW}" note=""
  [ -n "$p" ] || return 0
  case "$relay_kind" in
    (failover) note=" · failover" ;;
    (limit)    note=" · limit" ;;
    (direct)   note=" · direct" ;;
  esac
  trunc "$p" "$VL_NAME_MAX"
  fg "$VL_FG_TEXT"
  push "${VL_BG_RELAY:-$VL_BG_STYLE}" "${_FG} ↪ ${_TR}${note} "
}

# Usage windows from model-relay, per session. Claude Code's payload carries only
# the 5h and 7d windows and not the weekly window of the model with its own limit
# (7d_oi, "Fable" in /usage); model-relay's router writes what each answer's
# rate-limit headers report to
# <relay config dir>/model-relay-status/<session_id>.limits, one line
# "window<TAB>percent<TAB>reset" per window. Read with the builtin, so no fork. The
# file is this session's own, so it never holds another account's window. A line
# whose reset has passed is skipped (the router leaves an expired file as it is),
# and so is one further out than its window can be, or with a percent past 200;
# 101-200 is drawn as 100, the way a window over its limit is.
# The router writes this file in its own config dir, which a second account's
# window reaches through MODEL_RELAY_CONFIG_DIR. relay_sample's status file is a
# different one, written by the window's own hook into the window's config dir,
# so the two lookups differ on purpose.
relay_limits_sample() {  # → fable_pct/rst, own5_pct/rst, own7_pct/rst ("" = none)
  fable_pct="" fable_rst="" own5_pct="" own5_rst="" own7_pct="" own7_rst=""
  case "$sid" in (''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) return 0 ;; esac
  local f="${MODEL_RELAY_CONFIG_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}/model-relay-status/$sid.limits" w p r n=0 max
  [ -f "$f" ] || return 0                   # -f: a FIFO here must not block
  # The braces keep a failed open (the file replaced or unreadable since the test
  # above) off the render's stderr. "|| [ -n "$w" ]" takes a last line that has
  # no newline; a torn one fails the checks below like any other bad line.
  {
    while [ "$n" -lt 16 ] && { IFS=$'\t' read -r w p r || [ -n "$w" ]; }; do
      n=$(( n + 1 ))
      case "$w" in (5h) max=$RL_MAX_5H ;; (7d|7d_oi) max=$RL_MAX_7D ;; (*) w=""; continue ;; esac
      r="${r%$'\r'}"
      case "$p" in (''|*[!0123456789]*|????*) w=""; continue ;; esac
      case "$r" in (''|*[!0123456789]*|????????????*) w=""; continue ;; esac
      # 10#: a leading zero would be read as octal and abort the render on "09"
      p=$(( 10#$p )) r=$(( 10#$r ))
      { [ "$p" -le 200 ] && [ "$r" -gt "$NOW" ] && [ "$r" -le $(( NOW + max )) ]; } || { w=""; continue; }
      [ "$p" -le 100 ] || p=100
      case "$w" in
        (5h)    own5_pct=$p own5_rst=$r ;;
        (7d)    own7_pct=$p own7_rst=$r ;;
        (7d_oi) fable_pct=$p fable_rst=$r ;;
      esac
      w=""
    done < "$f"
  } 2>/dev/null
}

seg_fable() {  # Fable weekly usage gauge, from model-relay's per-session limits file
  # VL_FABLE_PREVIEW: the wizard preview has no limits file, so it names a percent.
  limit_pill "fable" "${fable_pct:-$VL_FABLE_PREVIEW}" "$fable_rst" "${VL_BG_FABLE:-$VL_BG_7D}"
}

seg_stash() {  # git stash count
  [ -n "$GIT_BRANCH" ] || return 0
  local n=0 l
  if [ -n "$_GC" ]; then                      # one reflog line per stash; no file, no stash
    [ -f "$_GC/logs/refs/stash" ] || return 0
    { while IFS= read -r l; do n=$(( n + 1 )); done < "$_GC/logs/refs/stash"; } 2>/dev/null
  else
    n=$(exec "$_GIT" -C "$cwd" rev-list --walk-reflogs --count refs/stash 2>/dev/null) || return 0
  fi
  [ "${n:-0}" -gt 0 ] || return 0
  fg "$VL_FG_TEXT"
  push "${VL_BG_STASH:-$VL_BG_GIT_OK}" "${_FG} ⚑ ${n} "
}

# ── Runtime detection (node / python segments) ───────────────────────────────
# Each sets the global _RT to a label for directory $1 (empty when nothing is
# detected), so the seg_* callers read a global instead of a $() subshell — the
# fork-free convention used by fg/_FG, trunc/_TR, text_width/SEG_LEN_R.
#
# The pin-file path (.nvmrc / .python-version, walking up ancestors) is always
# tried first and never forks. The interpreter probe DOES fork, so it is gated
# behind VL_RUNTIME_PROBE, off by default (set it to 1 to detect e.g. nvm's
# active version in a repo with no pin file).
#
# Notes: `read` returns non-zero at EOF on a newline-less pin file, but $v IS
# set — so pre-clear and ignore read's status rather than `|| v=""`, which would
# discard the value. `[ -f ]` (not `[ -r ]`) so a directory named .nvmrc does
# not match and make `read` emit "Is a directory". The walk uses `case */*` to
# step up, since ${dir%/*} is a no-op once no slash is left and would otherwise
# spin forever on a relative/slash-less argument.
runtime_node() {  # -> _RT: active Node version label for directory $1
  local dir="$1" f v
  _RT=""
  while [ -n "$dir" ] && [ "$dir" != "/" ]; do
    for f in .nvmrc .node-version; do
      if [ -f "$dir/$f" ]; then
        v=""; IFS= read -r v < "$dir/$f"
        v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
        [ -n "$v" ] && { _RT="${v#v}"; return 0; }   # normalize v20.x -> 20.x
      fi
    done
    case "$dir" in */*) dir="${dir%/*}" ;; *) break ;; esac
  done
  if [ "${VL_RUNTIME_PROBE:-0}" = "1" ] && command -v node >/dev/null 2>&1; then
    v=$(node --version 2>/dev/null) && [ -n "$v" ] && _RT="${v#v}"
  fi
}

runtime_python() {  # -> _RT: active Python env/version label for directory $1
  local dir="$1" v
  _RT=""
  [ -n "${VIRTUAL_ENV:-}" ] && { _RT="${VIRTUAL_ENV##*/}"; return 0; }
  # conda auto-activates `base` for most users, so it is not a meaningful "env".
  [ -n "${CONDA_DEFAULT_ENV:-}" ] && [ "$CONDA_DEFAULT_ENV" != base ] \
    && { _RT="$CONDA_DEFAULT_ENV"; return 0; }
  while [ -n "$dir" ] && [ "$dir" != "/" ]; do
    if [ -f "$dir/.python-version" ]; then
      v=""; IFS= read -r v < "$dir/.python-version"
      v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
      [ -n "$v" ] && { _RT="$v"; return 0; }
    fi
    case "$dir" in */*) dir="${dir%/*}" ;; *) break ;; esac
  done
  if [ "${VL_RUNTIME_PROBE:-0}" = "1" ] && command -v python3 >/dev/null 2>&1; then
    v=$(python3 --version 2>&1); v="${v#Python }"   # some builds print to stderr
    v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
    [ -n "$v" ] && _RT="$v"
  fi
}

seg_node() {  # active Node version (.nvmrc/.node-version/nvm); silent when none
  [ -n "$cwd" ] || return 0
  runtime_node "$cwd"; [ -n "$_RT" ] || return 0
  fg "$VL_FG_TEXT"
  push "${VL_BG_NODE:-$VL_BG_MODEL}" "${_FG} ${VL_NODE_GLYPH} ${_RT} "
}

seg_python() {  # active Python env (venv/conda/pyenv); silent when none detected
  [ -n "$cwd" ] || return 0
  runtime_python "$cwd"; [ -n "$_RT" ] || return 0
  fg "$VL_FG_TEXT"
  push "${VL_BG_PYTHON:-$VL_BG_MODEL}" "${_FG} ${VL_PY_GLYPH} ${_RT} "
}

# ── Subagent panel row segments (--subagent mode) ────────────────────────────
# Same push() convention as seg_*; input is one task's t_* globals set by the
# --subagent loop below the render helpers. Per-field degradation: a missing
# field hides its segment (ctx shrinks to a bare count); the row always renders.

sub_epoch() {  # → _EP ; strict startTime parser for the per-task loop.
  # Accepts only shapes it can resolve fork-free: pure-digit epoch seconds,
  # pure-digit epoch milliseconds (13+ digits), and canonical valid UTC ISO.
  # Anything else hides elapsed instead of reaching to_epoch's date fallback.
  local t="$1"
  case "$t" in
    ('') return 1 ;;
    (*[!0-9]*) iso_epoch "$t" ;;
    (*)
      if [ "${#t}" -ge 13 ]; then _EP=$(( 10#$t / 1000 ))
      else _EP=$(( 10#$t )); fi
      return 0 ;;
  esac
}

subagent_base() {  # → _SUB_BASE ; $1=transcript path $2=task id; sidecar path minus extension
  local transcript="$1" id="$2"
  _SUB_BASE=""
  case "$id" in (''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-]*) return 1 ;; esac
  case "$transcript" in (*.jsonl) _SUB_BASE="${transcript%.jsonl}/subagents/agent-${id}" ;; (*) return 1 ;; esac
  _SUB_BASE="${_SUB_BASE//\\//}"  # native Windows payload paths use backslashes; Git Bash accepts C:/...
}

subagent_role() {  # → _SUB_ROLE ; reads $_SUB_BASE.meta.json
  local path="$_SUB_BASE.meta.json" line role
  _SUB_ROLE=""
  [ -r "$path" ] || return 1
  IFS= read -r line < "$path" || [ -n "$line" ] || return 1
  case "$line" in
    (*'"agentType":"'*) role="${line#*\"agentType\":\"}" ; role="${role%%\"*}" ;;
    (*) return 1 ;;
  esac
  case "$role" in (''|*[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-]*) return 1 ;; esac
  _SUB_ROLE="$role"
}

subagent_effort() {  # → _SUB_EFFORT ; effort the task's first API response recorded
  # Claude Code writes the effort it actually sent on every assistant line of the
  # subagent transcript, and omits it where it sent none (Haiku 4.5), so this is
  # the applied value — unlike the payload's `effort`, which is the definition's
  # raw frontmatter and absent for agents running at the model default. Only the
  # first assistant line is read, looking at most 64 lines in. Across 714 local
  # transcripts (CC 2.1.222-2.1.280) it sat on line 2-18: sessions that load more
  # skills, memory and hooks put more attachment lines ahead of it, which is why
  # an earlier bound of 16 missed some. No transcript recorded more than one
  # level. The
  # anchor `","perTurnEffort":` cannot occur unescaped inside a JSON string value.
  local path="$_SUB_BASE.jsonl" line lvl n=0
  _SUB_EFFORT=""
  [ -r "$path" ] || return 1
  while [ "$n" -lt 64 ] && IFS= read -r line; do
    n=$((n + 1))
    case "$line" in (*'"type":"assistant"'*) ;; (*) continue ;; esac
    case "$line" in (*'","perTurnEffort":'*) ;; (*) return 1 ;; esac
    lvl="${line%%\",\"perTurnEffort\":*}"; lvl="${lvl##*\"effort\":\"}"
    case "$lvl" in (low|medium|high|xhigh|max) _SUB_EFFORT="$lvl"; return 0 ;; esac
    return 1
  done < "$path"
  return 1
}

subseg_name() {  # identity + task label; each falls back independently
  local identity="${t_name:-${t_role:-}}" detail="${t_label:-${t_desc:-}}" label col
  if [ -n "${t_name:-}" ] && [ -n "${t_role:-}" ] && [ "$t_name" != "$t_role" ]; then
    identity="$t_name ($t_role)"
  fi
  if [ -n "$identity" ]; then
    label="$identity"
    [ -n "$detail" ] && [ "$detail" != "${t_name:-}" ] && [ "$detail" != "${t_role:-}" ] && label="$label · $detail"
  else
    label="${detail:-$t_type}"
  fi
  [ -n "$label" ] || return 0
  case "$t_status" in
    (running|in_progress|active) col="${VL_FG_SUB_TEXT:-$VL_FG_TEXT}" ;;
    (completed|success|done)     col="${VL_FG_SUB_OK:-$VL_FG_OK}"     ;;
    (failed|error|cancelled)     col="${VL_FG_SUB_HOT:-$VL_FG_HOT}"   ;;
    (*)                          col="${VL_FG_SUB_DIM:-$VL_FG_DIM}"   ;;  # incl. missing → unknown
  esac
  fg "$col"; trunc "$label" "$VL_NAME_MAX"
  push "${VL_BG_SUB_NAME:-$VL_BG_DIR}" "${BOLD}${_FG} ${_TR} ${NORM}"
}

subseg_model() {  # per-task resolved model, short-named; hidden when unresolved
  [ -n "$t_model" ] || return 0
  model_short "$t_model"
  fg "$VL_FG_TEXT"
  push "${VL_BG_SUB_MODEL:-$VL_BG_MODEL}" "${BOLD}${_FG} ◆ ${_MS} ${NORM}"
}

subseg_effort() {  # per-task applied reasoning effort; hidden until the first response
  [ -n "$t_effort" ] || return 0
  local label="$t_effort"
  [ "$label" = medium ] && label="med"
  fg "$VL_FG_TEXT"
  push "${VL_BG_SUB_EFFORT:-$VL_BG_EFFORT}" "${_FG} ψ ${label} "
}

subseg_ctx() {  # per-task context gauge; bare token count without a window size
  local tokint="${t_tok%%.*}" cws="$t_cws" ci fgc fgd
  case "$tokint" in (''|*[!0-9]*) return 0 ;; esac
  # ponytail: 16 digits keeps *100 inside signed 64-bit Bash arithmetic; use
  # non-overflow ratio math before widening this display-only ceiling.
  [ "${#tokint}" -le 16 ] || return 0
  tokint=$(( 10#$tokint ))
  fmt_tok "$tokint"
  case "$cws" in (''|*[!0-9]*) cws=0 ;; esac
  if [ "${#cws}" -le 16 ]; then cws=$(( 10#$cws )); else cws=0; fi
  if [ "$cws" -gt 0 ]; then
    ci=$(( (tokint * 100) / cws )); [ "$ci" -gt 100 ] && ci=100
    make_bar "$ci"; pct_fg "$ci"
    fg "$_PFG";      fgc="$_FG"
    fg "$VL_FG_DIM"; fgd="$_FG"
    push "${VL_BG_SUB_CTX:-$VL_BG_CTX}" "${fgc} ${VL_CTX_GLYPH} ${_BAR} ${ci}% ${fgd}${_TOK} "
  else
    fg "$VL_FG_DIM"
    push "${VL_BG_SUB_CTX:-$VL_BG_CTX}" "${_FG} ${VL_CTX_GLYPH} ${_TOK} "
  fi
}

subseg_elapsed() {  # wall-clock since startTime; hidden when unparseable
  [ -n "$t_start" ] || return 0
  sub_epoch "$t_start" || return 0
  local diff=$(( NOW - _EP ))
  [ "$diff" -ge 0 ] || return 0
  fmt_duration $(( diff * 1000 )) 1
  fg "$VL_FG_TEXT"
  push "${VL_BG_SUB_ELAPSED:-$VL_BG_DURATION}" "${_FG} ⧖ ${_DUR} "
}

# ── Render ───────────────────────────────────────────────────────────────────
build_segments() {
  local s words nog=0
  SEG_BGS=() ; SEG_TXT=() ; SEG_LEN=()
  # Split without globbing, as words_of does for the scan: a name such as "g?t"
  # must not turn into a file that happens to match it. noglob is put back as it
  # was before the segments run (a coralline.conf may have set it).
  case $- in (*f*) ;; (*) set -f; nog=1 ;; esac
  words=($1)
  [ "$nog" = 0 ] || set +f
  for s in ${words[@]+"${words[@]}"}; do
    command -v "seg_$s" >/dev/null 2>&1 && "seg_$s"
  done
}

render_range() {  # → _ROW ; assemble segments $1..$2 (inclusive) as one row
  local i out lbg=""
  if [ "$VL_STYLE" = "lean" ]; then
    # VL_LEAN_BG paints one uniform background behind the row; re-assert it after
    # every reset so the bar stays continuous across separators (p10k "classic").
    [ -n "${VL_LEAN_BG:-}" ] && { bg "$VL_LEAN_BG"; lbg="$_BG"; }
    out=""
    # VL_LEAN_CAP_L bevels the bar's start into the terminal — the mirror of
    # VL_LEAN_CAP_R — drawn in the bar colour on the default background.
    if [ -n "$lbg" ] && [ -n "${VL_LEAN_CAP_L:-}" ]; then
      fg "$VL_LEAN_BG"; out="${R}${_FG}${VL_LEAN_CAP_L}"
    fi
    for ((i=$1; i<=$2; i++)); do
      fg "${SEG_BGS[$i]}"
      out+="${R}${lbg}${_FG}${SEG_TXT[$i]}"
      [ "$i" -lt "$2" ] && out+="${R}${lbg}${VL_LEAN_SEP}"
    done
    # VL_LEAN_CAP_R bevels the bar's end into the terminal (p10k's trailing segment
    # separator): the cap glyph is drawn in the bar colour on the default background.
    if [ -n "$lbg" ] && [ -n "${VL_LEAN_CAP_R:-}" ]; then
      fg "$VL_LEAN_BG"; out+="${R}${_FG}${VL_LEAN_CAP_R}"
    fi
    _ROW="${out}${R}"
    return 0
  fi
  fg "${SEG_BGS[$1]}"
  out="${R}${_FG}${VL_CAP_L}"
  for ((i=$1; i<=$2; i++)); do
    bg "${SEG_BGS[$i]}"
    out+="${_BG}${SEG_TXT[$i]}"
    if [ "$i" -lt "$2" ]; then
      bg "${SEG_BGS[$((i+1))]}"; fg "${SEG_BGS[$i]}"
      out+="${_BG}${_FG}${VL_SEP}"
    fi
  done
  fg "${SEG_BGS[$2]}"
  out+="${R}${_FG}${VL_CAP_R}${R}"
  _ROW="$out"
}

print_range() {  # render segments $1..$2 (inclusive) as one row
  render_range "$1" "$2"
  printf '%s\n' "$_ROW"
}

# Terminal width for auto layout; 0 = unknown (then stay on one line).
term_cols() {  # → _COLS
  local c=""
  if [ -n "$COLUMNS" ]; then
    c="$COLUMNS"
  else
    case "${term_w:-}" in
      (''|*[!0-9]*) ;;
      (*) if [ "${#term_w}" -le 5 ] && [ "$((10#$term_w))" -ge 1 ] && [ "$((10#$term_w))" -le 32767 ]; then
            c="$((10#$term_w))"
          fi ;;
    esac
    if [ -z "$c" ]; then
      c=$(stty size 2>/dev/null </dev/tty) && c="${c#* }" || c=""
    fi
  fi
  case "$c" in (''|*[!0-9]*) c=0 ;; esac
  _COLS="$c"
}

# ── Subagent panel mode ──────────────────────────────────────────────────────
# stdin: {columns, tasks:[…]} (Claude Code subagentStatusLine, v2.1.205+ for
# model/contextWindowSize). stdout: one {"id","content"} line per row. Reuses
# the theme and render_range, so panel rows match the main bar. jq failure or
# an empty tasks list prints nothing → Claude Code keeps its default rows.
# Placement matters: this branch exits before every main-bar-only side effect
# below (git probe, burn/limit sampling, float readout — and the main JSON
# parse), so none of them needs a mode guard.
if [ "$SUBAGENT_MODE" = "1" ]; then
  # Panel rows are single independent rows: SEG_LEN[] (auto-layout wrap input)
  # is never read, so force non-auto layout — push() then skips its
  # per-character width scan for every panel segment.
  VL_LAYOUT=fixed
  # scrub drops C0, DEL, and C1 control characters from every extracted field
  # BEFORE the stream below is framed with newlines and unit separators.
  # That one pass is both the security scrub — a crafted label could otherwise
  # smuggle terminal escapes (ESC[2J confirmed live) into the rendered row —
  # and the framing guard: a literal newline or 0x1f inside a field would
  # otherwise split it into extra lines/fields, letting a task forge a whole
  # {"id",...} row or shift every field after it. json_escape below therefore
  # only ever sees coralline's own ANSI codes.
  #
  # Claude Code can deliver several concatenated {columns,tasks} documents in
  # one read (no newlines between them; captured live). Each is a full panel
  # snapshot, so only the newest is current: slurp the stream (-s) and render
  # just the last document — otherwise stale rows (and duplicate ids) would
  # precede the fresh ones.
  SUB_LINES=$(exec jq -rs '
    def scrub: tostring | gsub("[\\x00-\\x1f\\x7f\u0080-\u009f]"; "");
    (last // {}) as $d |
    ($d.tasks[]? | [
      "task",
      ($d.transcript_path // ""),
      (.id // ""),
      (.name // ""),
      (.label // ""),
      (.description // ""),
      (.type // ""),
      (.status // ""),
      (.startTime // ""),
      (.model // ""),
      (.contextWindowSize // ""),
      (.tokenCount // "")
    ] | map(scrub) | join("\u001f"))' 2>/dev/null <<<"$input")
  while IFS=$'\037' read -r sub_kind t_transcript t_id t_name t_label t_desc t_type t_status t_start t_model t_cws t_tok; do
    [ "$sub_kind" = "task" ] || continue
    t_tok="${t_tok%$'\r'}"  # native Windows jq writes CRLF; input CR was scrubbed above
    [ -n "$t_id" ] || continue
    t_role="" ; t_effort=""
    if [ "$t_type" = "local_agent" ] && subagent_base "$t_transcript" "$t_id"; then
      subagent_role && t_role="$_SUB_ROLE"
      case " $VL_SUB_SEGMENTS " in (*' effort '*) subagent_effort && t_effort="$_SUB_EFFORT" ;; esac
    fi
    SEG_BGS=() ; SEG_TXT=() ; SEG_LEN=()
    for s in $VL_SUB_SEGMENTS; do
      command -v "subseg_$s" >/dev/null 2>&1 && "subseg_$s"
    done
    [ "${#SEG_BGS[@]}" -gt 0 ] || continue
    render_range 0 $(( ${#SEG_BGS[@]} - 1 ))
    json_escape "$_ROW" ; sub_row="$_JS"
    json_escape "$t_id"
    printf '{"id":"%s","content":"%s"}\n' "$_JS" "$sub_row"
  done <<SUB
$SUB_LINES
SUB
  exit 0
fi

# ── Parse JSON (single jq call) ──────────────────────────────────────────────
# Fields are joined with \x1f (unit separator): unlike tab, a non-whitespace
# IFS preserves empty fields instead of collapsing consecutive delimiters.
_JSON_OK=0; _CTX_EMPTY=0; _COST_KIND=invalid; _JSON_FIELDS=""
# jq compiles its program on every render, and the agy part is a third of that. It
# joins only for a payload that names antigravity anywhere, or that has a JSON
# escape for a letter (\u0061 to \u007a), which could spell it; the program itself
# still decides from the product field.
_JQ_AGY='def agy_limits: null; def agy_bucket: "";'
case "$input" in (*antigravity*|*\\u00[67]*) _JQ_AGY='
  # agy (Antigravity CLI) sends a Claude-Code-shaped payload tagged product
  # "antigravity", with its limits in a quota map instead of rate_limits: one
  # 5h/weekly pair for Gemini models, optional per-model buckets (e.g.
  # gemini-argon-wtu-weekly), and one ("3p") for third-party models.
  def agy_model_pair:
    [(member(member(.; "model"); "id") | if type == "string" then . else "" end),
     (member(member(.; "model"); "display_name") | if type == "string" then . else "" end)];
  def agy_family:
    agy_model_pair as [$id, $dn] |
    if ($id == "" and $dn == "") then ""
    elif (($id | ascii_downcase | test("^(gemini|orchestrator)"))
       or ($dn | ascii_downcase | test("^(gemini|orchestrator)")))
    then "gemini" else "3p" end;
  def agy_selected_entries:
    agy_family as $fam |
    if $fam == "" then {ns: "unknown", entries: []}
    else
      (agy_model_pair | join(" ") | ascii_downcase | [splits("[^a-z0-9]+")] | map(select(length > 0))) as $words |
      (member(.; "quota") | if type == "object" then to_entries else [] end) as $all |
      [ $all[]
        | select((.value | type) == "object" and (.value.remaining_fraction | type) == "number")
        | select(.key | startswith($fam + "-"))
        | . + {word: (.key | ltrimstr($fam + "-") | split("-")[0])}
      ] as $fam_entries |
      ($fam_entries | map(select(.word != "5h" and .word != "weekly" and .word != ""
                                 and ((.key | endswith("-5h")) or (.key | endswith("-weekly")))
                                 and (.word as $w | any($words[]; . == $w))))) as $own |
      if ($own | length) > 0 then
        ($own | map(.word) | unique | .[0]) as $own_word |
        {ns: ($fam + "-" + $own_word), entries: ($own | map(select(.word == $own_word)))}
      else
        {ns: $fam, entries: ($fam_entries | map(select(.key == ($fam + "-5h") or .key == ($fam + "-weekly"))))}
      end
    end;
  def agy_bucket: agy_selected_entries.ns;
  def agy_limits:  # → Claude Code rate_limits; a bucket with no live window (agy
    # sends fraction 1 with a 1970 reset) maps to null, as Claude Code omits it.
    # reset_time is cut to whole-second UTC, the one shape the stores accept;
    # any other offset drops the window (statusline.ps1 applies the same rule).
    agy_selected_entries.entries as $entries |
    def win($span):
      [ $entries[]
        | select(.key | endswith("-" + $span))
        | .value as $q
        | (if ($q.reset_time|type) == "string" then
             ($q.reset_time | capture("^(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(Z|\\+00:00)$") // null)
           else null end) as $rt
        | select($rt != null and ($q.reset_in_seconds|type) == "number" and $q.reset_in_seconds > 0)
        | {key: .key, frac: $q.remaining_fraction, used_percentage: ((1 - $q.remaining_fraction) * 100 | round), resets_at: ($rt.t + "Z")}
      ]
      | sort_by(.frac, .key)
      | if length > 0 then {used_percentage: .[0].used_percentage, resets_at: .[0].resets_at} else null end;
    {five_hour: win("5h"), seven_day: win("weekly")};
' ;; esac
# `exec` with a here-string: one fork, where a pipe from printf took three.
if _JSON_FIELDS=$(exec jq -r '
  def scrub: tostring | gsub("[\\x00-\\x1f\\x7f\u0080-\u009f]"; "");
  def member($obj; $name):
    if ($obj|type) == "object" and ($obj|has($name)) then $obj[$name] else null end;
  def ctx_value:
    member(member(.; "context_window"); "used_percentage") as $value |
    if ($value|type) == "number" or ($value|type) == "string" then $value else null end;
  def ctx_empty:
    (member(.; "context_window")) as $ctx |
    if $ctx == null then true
    elif ($ctx|type) != "object" then false
    elif (($ctx|has("used_percentage")) == false) then true
    else (($ctx.used_percentage == null) or (($ctx.used_percentage|type) == "string" and $ctx.used_percentage == "")) end;
  def cost_value:
    member(member(.; "cost"); "total_cost_usd");
'"$_JQ_AGY"'
  if type != "object" then error("non-object root") else
  (member(.; "product") == "antigravity") as $agy |
  (if $agy and member(.; "rate_limits") == null then .rate_limits = agy_limits else . end) |
  # agy reports spend as cost.total_usd (an estimate, absent until a cost is reported).
  (if $agy and member(member(.; "cost"); "total_cost_usd") == null and member(member(.; "cost"); "total_usd") != null
   then .cost.total_cost_usd = .cost.total_usd else . end) |
  [
    (member(member(.; "workspace"); "current_dir") // member(.; "cwd") // ""),
    (member(member(.; "model"); "display_name") // ""),
    (ctx_value | if (. == null) or (. == false) then "" else tostring end),
    (ctx_empty | if . then "1" else "0" end),
    (member(member(.; "context_window"); "total_input_tokens") // 0),
    (member(member(.; "context_window"); "total_output_tokens") // 0),
    (member(member(member(.; "context_window"); "current_usage"); "cache_read_input_tokens") // 0),
    (member(member(member(.; "context_window"); "current_usage"); "cache_creation_input_tokens") // 0),
    (member(member(member(.; "rate_limits"); "five_hour"); "used_percentage") // "" | tostring),
    (member(member(member(.; "rate_limits"); "five_hour"); "resets_at") // "" | tostring),
    (member(member(member(.; "rate_limits"); "seven_day"); "used_percentage") // "" | tostring),
    (member(member(member(.; "rate_limits"); "seven_day"); "resets_at") // "" | tostring),
    (cost_value | if (. == null) or (. == false) then "" else tostring end),
    ((member(.; "cost")) as $cost |
      if $cost == null then "missing"
      elif ($cost|type) != "object" then "invalid"
      elif (($cost|has("total_cost_usd")) == false) then "missing"
      else (member($cost; "total_cost_usd")) as $v |
        if ($v == null) or (($v|type) == "string" and $v == "") then "missing"
        elif (($v|type) == "string" and (($v|scrub) != $v)) then "invalid"
        elif (($v|type) == "string") or (($v|type) == "number") then "scalar"
        else "invalid" end
      end),
    (member(member(.; "cost"); "total_lines_added") // 0),
    (member(member(.; "cost"); "total_lines_removed") // 0),
    (member(member(.; "output_style"); "name") // ""),
    (member(member(.; "cost"); "total_duration_ms") // 0),
    (member(member(.; "effort"); "level") // member(member(.; "model"); "effort") // ""),
    ((member(member(.; "prompt_cache"); "hit_ratio")) as $h |
      if ($h|type) == "number" then ($h * 100 | tostring) else "" end),
    ((member(member(.; "prompt_cache"); "expires_at")) as $x |
      if ($x|type) == "number" then ($x | tostring) else "" end),
    (member(member(.; "cost"); "total_api_duration_ms") // 0),
    (if $agy then agy_bucket else "" end),
    # agy lists the subagents of the conversation in the payload; finished ones stay
    # listed until the turn ends, so only running and waiting ones are counted.
    ([member(.; "subagents") | arrays | .[] | objects | select(.status == "running")] | length),
    ([member(.; "subagents") | arrays | .[] | objects | select(.status == "waiting")] | length),
    (member(.; "terminal_width") | if type == "number" then (if floor == . and . >= 1 and . <= 32767 then (floor | tostring) else "" end) elif type == "string" then . else "" end),
    (member(member(.; "vim"); "mode") | if type == "string" and (scrub == .) then ascii_upcase else "" end),
    (member(.; "transcript_path") // ""),
    (member(.; "session_id") // "")
  ] | map(scrub) | join("\u001f")
  end' 2>/dev/null <<<"$input"); then
  _JSON_OK=1
fi
IFS=$'\037' read -r cwd model ctx_pct _CTX_EMPTY tok_in tok_out tok_cr tok_cw \
                 fh_pct fh_rst wd_pct wd_rst cost _COST_KIND \
                 lines_add lines_del out_style dur_ms effort \
                 cache_pct cache_exp api_ms agy subrun subwait term_w vim_mode transcript sid <<JSON
$_JSON_FIELDS
JSON
sid="${sid%$'\r'}"  # native Windows jq writes CRLF; the last field keeps the CR
# Under agy the cross-session stores hold Claude's windows, so agy gets its own
# per-bucket namespace beside them (agy sessions still sync with each other),
# and its transcript is not Claude's format, so toks/ttft stay silent.
if [ -n "$agy" ]; then
  # An empty path keeps its store off; a suffix would make it relative to cwd.
  [ -z "$BURN_FILE" ] || BURN_FILE="${BURN_FILE%.tsv}-agy-$agy.tsv"
  [ -z "$RL5H_FILE" ] || RL5H_FILE="${RL5H_FILE%.tsv}-agy-$agy.tsv"
  [ -z "$RL7D_FILE" ] || RL7D_FILE="${RL7D_FILE%.tsv}-agy-$agy.tsv"
  transcript=""; api_ms=""   # toks_sample returns before touching its state file
  # No cost in an agy payload means unknown, not $0.00: VL_COST_ALWAYS_SHOW stays out.
  [ "$_COST_KIND" != missing ] || _COST_KIND=invalid
fi

# Every segment drawn in a row (seg_project reads it too); _SEG_SCAN adds float's.
# The lists are split on any whitespace when they are drawn (build_segments), so
# the scan strings are normalized the same way: with a tab or a newline between
# two names, `*" git "*` never matched, the segment was drawn and its sampler
# never ran (git vanished, burn showed its idle mark). Not named seg_*: the
# wizard and the upgrade report list every seg_* function as a segment.
words_of() {  # $1=segment lists → _SW: the names, single-spaced, with a space at each end
  local IFS=$' \t\n' nog=0
  case $- in (*f*) ;; (*) set -f; nog=1 ;; esac
  set -- $1
  [ "$nog" = 0 ] || set +f
  _SW=" $* "
}
words_of "$VL_HEAD_SEGMENTS $VL_SEGMENTS $VL_SEGMENTS2 $VL_SEGMENTS3"; _SEG_ROWS="$_SW"
# What the bar draws (seg_relay's duplicate check): auto draws only VL_SEGMENTS
# below the head line; emit_float sets its own list while it builds.
_SEG_DRAWN="$_SEG_ROWS"
if [ "$VL_LAYOUT" = "auto" ]; then words_of "$VL_HEAD_SEGMENTS $VL_SEGMENTS"; _SEG_DRAWN="$_SW"; fi
_SEG_SCAN="$_SEG_ROWS"
if [ "$VL_FLOAT" = "1" ]; then words_of "$VL_FLOAT_SEGMENTS"; _SEG_SCAN="$_SEG_ROWS${_SW# }"; fi
case "$_SEG_SCAN" in *" git "*|*" stash "*|*" project "*) git_bin; read_git ;; esac
relay_kind="" relay="" relay_effort=""
_NEED_RELAY=0
case "$_SEG_SCAN" in (*" relay "*) _NEED_RELAY=1 ;; esac
if [ "$_NEED_RELAY" = 0 ] && [ "$VL_RELAY_MODEL" = "1" ]; then
  case "$_SEG_SCAN" in (*" model "*|*" effort "*) _NEED_RELAY=1 ;; esac
fi
if [ "$_NEED_RELAY" = 0 ] && [ "$VL_RELAY_ISOLATE" = "1" ] && [ -z "$agy" ]; then
  case "$_SEG_SCAN" in (*" cost "*|*" limit5h "*|*" limit7d "*|*" fable "*|*" burn "*) _NEED_RELAY=1 ;; esac
fi
[ "$_NEED_RELAY" = 1 ] && relay_sample
# Opt-in non-Claude isolation for model-relay: Claude Code's client-side cost uses
# Claude pricing for unknown model IDs, and VL_LIMIT_SYNC would borrow Claude's
# windows when the upstream sends no Anthropic rate-limit headers. For Antigravity
# ACP Gemini routes, rebind the stores to agy-gemini (read-only when synced); other
# non-Claude providers clear the stores so limits and burn hide without forking.
_RELAY_NON_CLAUDE=0 _RELAY_AGY=0
if [ "$VL_RELAY_ISOLATE" = "1" ] && [ -z "$agy" ] && [ -n "${relay:-}" ]; then
  case "$relay_kind:$relay" in
    (pinned:claude|pinned:claude/*|failover:claude|failover:claude/*) ;;
    (pinned:*|failover:*) _RELAY_NON_CLAUDE=1 ;;
  esac
fi
if [ "$_RELAY_NON_CLAUDE" = 1 ]; then
  _COST_KIND=invalid; cost=""
  fh_pct="" fh_rst="" wd_pct="" wd_rst=""
  case "$relay" in
    (acp-gemini*|agy-gemini*|agy/gemini*)
      _RELAY_AGY=1
      [ -z "$BURN_FILE" ] || BURN_FILE="${BURN_FILE%.tsv}-agy-gemini.tsv"
      [ -z "$RL5H_FILE" ] || RL5H_FILE="${RL5H_FILE%.tsv}-agy-gemini.tsv"
      [ -z "$RL7D_FILE" ] || RL7D_FILE="${RL7D_FILE%.tsv}-agy-gemini.tsv"
      ;;
    (*)
      BURN_FILE="" RL5H_FILE="" RL7D_FILE=""
      ;;
  esac
fi
# The session's own windows from model-relay. fable always reads the file. With
# VL_RELAY_LIMITS=1 the limit gauges (and, under the sync, burn, which binds to
# what they show) read it too, but only for a payload that carries no window at
# all, so a render with readings never opens it.
own5_pct="" own5_rst="" own7_pct="" own7_rst="" fable_pct="" fable_rst="" _OWN_LIMITS=0
if [ "$_RELAY_NON_CLAUDE" = 0 ]; then
  if [ "$VL_RELAY_LIMITS" = 1 ] && [ -z "${fh_pct:-}" ] && [ -z "${wd_pct:-}" ]; then
    case "$_SEG_SCAN" in (*" limit5h "*|*" limit7d "*) _OWN_LIMITS=1 ;; esac
    [ "$VL_LIMIT_SYNC" = 1 ] && case "$_SEG_SCAN" in (*" burn "*) _OWN_LIMITS=1 ;; esac
  fi
  case "$_SEG_SCAN" in (*" fable "*) relay_limits_sample ;; (*) [ "$_OWN_LIMITS" = 0 ] || relay_limits_sample ;; esac
fi

# The disabled/default path performs no state work. Enabled paths canonicalize
# values and namespaces once, then use the released TSV/compact-directory flow.
# CORALLINE_NO_SAMPLE keeps every read but forbids all state mutation.
_STATE_READY=0; _STATE_BURN_GATE=0; _STATE_RL5_GATE=0; _STATE_RL7_GATE=0
_STATE_RL5_VALID=0; _STATE_RL7_VALID=0; _CUR5_CANON=""; _CUR7_CANON=""
if [ "$_RELAY_NON_CLAUDE" = 0 ]; then
  case "$_SEG_SCAN" in (*" burn "*) _STATE_BURN_GATE=1 ;; esac
  if [ "$VL_LIMIT_SYNC" = 1 ]; then
    # burn takes both gates, not just 7d. It can bind to either window, its projection
    # is rebound to the synced 5h state in burn_estimate, and its own source gate
    # accepts that state, so a layout with burn but no limit5h would otherwise leave
    # _STATE_RL5_VALID permanently 0 and hide the segment for a session that has no
    # payload reading but does have a usable stored window.
    case "$_SEG_SCAN" in (*" limit5h "*|*" burn "*) _STATE_RL5_GATE=1 ;; esac
    case "$_SEG_SCAN" in (*" limit7d "*|*" burn "*) _STATE_RL7_GATE=1 ;; esac
  fi
elif [ "$_RELAY_AGY" = 1 ] && [ "$VL_LIMIT_SYNC" = 1 ]; then
  case "$_SEG_SCAN" in (*" burn "*) _STATE_BURN_GATE=1 ;; esac
  case "$_SEG_SCAN" in (*" limit5h "*|*" burn "*) _STATE_RL5_GATE=1 ;; esac
  case "$_SEG_SCAN" in (*" limit7d "*|*" burn "*) _STATE_RL7_GATE=1 ;; esac
fi
if [ "$_STATE_BURN_GATE" = 1 ] || [ "$_STATE_RL5_GATE" = 1 ] || [ "$_STATE_RL7_GATE" = 1 ]; then
  state_gate
  # Routed agy-gemini sessions only borrow agy's synced stores; never write
  # tick/trim/GC mutations to stores owned by native agy sessions.
  [ "$_RELAY_AGY" = 1 ] && _STATE_MUTATE=0
  if [ "$_STATE_MUTATE" = 1 ]; then
    [ "$_STATE_BURN_GATE" != 1 ] || burn_sample "$_CUR_BURN_SAMP" "$_CUR_BURN_TSV" "$_CUR_BURN_RST"
    [ "$_STATE_RL5_GATE" != 1 ] || rl_sample "${_SL5_BASE:-}" "$_CUR5_PCT" "$_CUR5_RST"
    [ "$_STATE_RL7_GATE" != 1 ] || rl_sample "${_SL7_BASE:-}" "$_CUR7_PCT" "$_CUR7_RST"
  fi
  if [ "$VL_LIMIT_SYNC" = 1 ]; then
    if [ "$_STATE_RL5_GATE" = 1 ]; then rl_latest "${_SL5_BASE:-}" "$RL_MAX_5H" "$_STATE_MUTATE" "${own5_rst:-}"; rl_choose 5; fi
    if [ "$_STATE_RL7_GATE" = 1 ]; then rl_latest "${_SL7_BASE:-}" "$RL_MAX_7D" "$_STATE_MUTATE" "${own7_rst:-}"; rl_choose 7; fi
  fi
  # Without a live synced 5h window, a borrowed agy-gemini route must not
  # project from an expired 5h TSV window (_CUR5_NONE=1 also skips awk).
  if [ "$_RELAY_AGY" = 1 ] && [ "${_STATE_RL5_VALID:-0}" = 0 ]; then _CUR5_NONE=1; fi
  case "$_SEG_SCAN" in (*" burn "*) burn_estimate ;; esac
fi
_TOKS_OK=0; _TOKS_RATE=""; _TOKS_DEC=""; _TOKS_TTFT=""
case "$_SEG_SCAN" in (*" toks "*|*" ttft "*) toks_sample ;; esac

# Defensive ANSI stripper (the VL_NOCOLOR path should already emit none) → _PLAIN.
strip_ansi() {
  local s="$1" out=""
  while [ "${s#*$ESC}" != "$s" ]; do
    out+="${s%%$ESC*}" ; s="${s#*$ESC}" ; s="${s#*m}"
  done
  _PLAIN="$out$s"
}

# Build VL_FLOAT_SEGMENTS with color emission neutralized and write a single
# plain-text line atomically to VL_FLOAT_FILE. Saves/restores the color globals
# so the normal render that follows is unaffected.
emit_float() {
  local _nc="$VL_NOCOLOR" _b="$BOLD" _n="$NORM" _r="$R"
  local dir line i s tmp
  local _drawn="$_SEG_DRAWN"
  VL_NOCOLOR=1 ; BOLD="" ; NORM="" ; R=""
  words_of "$VL_FLOAT_SEGMENTS"; _SEG_DRAWN="$_SW"
  build_segments "$VL_FLOAT_SEGMENTS"
  _SEG_DRAWN="$_drawn"
  line=""
  for ((i=0; i<${#SEG_TXT[@]}; i++)); do
    strip_ansi "${SEG_TXT[$i]}" ; s="$_PLAIN"
    s="${s#"${s%%[![:space:]]*}"}" ; s="${s%"${s##*[![:space:]]}"}"   # trim
    [ -n "$s" ] || continue
    line="${line:+$line$VL_FLOAT_SEP}$s"
  done
  VL_NOCOLOR="$_nc" ; BOLD="$_b" ; NORM="$_n" ; R="$_r"
  # No dirname fork, and no mkdir for a directory that exists: this runs on every
  # render. (A directory that cannot be created still costs a failed mkdir each
  # time.) A path that names no file (empty, a trailing slash, an existing
  # directory, where mv would drop the temp file inside it) is skipped. A write
  # that fails stays off the render's stderr.
  case "$VL_FLOAT_FILE" in (''|*/) return 0 ;; esac
  [ ! -d "$VL_FLOAT_FILE" ] || return 0
  case "$VL_FLOAT_FILE" in (*/*) dir="${VL_FLOAT_FILE%/*}"; [ -n "$dir" ] || dir=/ ;; (*) dir=. ;; esac
  [ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || return 0
  tmp="$dir/.float.tmp.$$"
  { printf '%s\n' "$line" > "$tmp"; } 2>/dev/null && mv -f "$tmp" "$VL_FLOAT_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null
}

[ "$VL_FLOAT" = "1" ] && emit_float

if [ -n "$VL_HEAD_SEGMENTS" ]; then
  build_segments "$VL_HEAD_SEGMENTS"
  [ "${#SEG_BGS[@]}" -gt 0 ] && print_range 0 $(( ${#SEG_BGS[@]} - 1 ))
fi

if [ "$VL_LAYOUT" = "auto" ]; then
  build_segments "$VL_SEGMENTS"
  total=${#SEG_BGS[@]}
  [ "$total" -eq 0 ] && exit 0
  term_cols; W="$_COLS"
  if [ "$W" -le 0 ] || [ "$VL_MAX_LINES" -le 1 ]; then
    print_range 0 $((total - 1))
    exit 0
  fi
  # Reserve a right-hand margin so wrapped lines never touch the window edge.
  W=$(( W - VL_WRAP_MARGIN ))
  [ "$W" -lt 1 ] && W=1
  # Greedy wrap: per line, width = caps + segment widths + separators.
  # Once VL_MAX_LINES is reached, everything left stays on the last line.
  if [ "$VL_STYLE" = "lean" ]; then CAP_W=$(( ${#VL_LEAN_CAP_L} + ${#VL_LEAN_CAP_R} )) ; SEP_W=${#VL_LEAN_SEP}
  else                              CAP_W=2 ; SEP_W=1 ; fi
  start=0 ; line=1 ; cur=$(( CAP_W + SEG_LEN[0] ))
  for ((i=1; i<total; i++)); do
    need=$(( cur + SEP_W + SEG_LEN[i] ))
    if [ "$need" -gt "$W" ] && [ "$line" -lt "$VL_MAX_LINES" ]; then
      print_range "$start" $((i - 1))
      start=$i ; line=$((line + 1)) ; cur=$(( CAP_W + SEG_LEN[i] ))
    else
      cur=$need
    fi
  done
  print_range "$start" $((total - 1))
else
  for list in "$VL_SEGMENTS" "$VL_SEGMENTS2" "$VL_SEGMENTS3"; do
    [ -n "$list" ] || continue
    build_segments "$list"
    [ "${#SEG_BGS[@]}" -gt 0 ] && print_range 0 $(( ${#SEG_BGS[@]} - 1 ))
  done
fi
exit 0
