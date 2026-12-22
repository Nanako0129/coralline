#!/usr/bin/env bash
# Which programs a default render starts, and the two shortcuts that keep the count
# down: the clock text on a bash without printf %()T (macOS's 3.2), and the agy part
# of the jq program, which joins only for a payload that names antigravity.
#
#   bash test/test-spawns.sh
#
# Renders run under the bash running this file, so `/bin/bash test/...` checks
# bash 3.2. Exits non-zero if any case fails. Needs bash, jq and git.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../statusline.sh"
eval "$(sed -n '/^now_strftime() {/,/^}/p' "$SCRIPT")"

TMP=$(mktemp -d) && [ -n "$TMP" ] && [ -d "$TMP" ] || { echo "FAIL  no temporary directory"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

fail=0
check() {  # $1=expected  $2=label  $3=actual
  if [ "$3" = "$1" ]; then printf 'ok    %s\n' "$2"
  else printf 'FAIL  %s want=%q got=%q\n' "$2" "$1" "$3"; fail=1; fi
}

# ── programs started, from shims that log and then run the real one ──────────
mkdir -p "$TMP/shim" "$TMP/repo" "$TMP/antigravity"
for t in jq git date awk sed tr cat rm mv mkdir; do
  printf '#!/bin/bash\necho %s >> "%s/started"\nexec "%s" "$@"\n' "$t" "$TMP" "$(command -v "$t")" > "$TMP/shim/$t"
  chmod +x "$TMP/shim/$t"
done
unset ${!GIT_@}                             # e.g. a GIT_DIR of the caller
git -C "$TMP/repo" init -q
render() {  # $1=payload $2...=script arguments
  local payload="$1"; shift
  : > "$TMP/started"
  printf '%s' "$payload" |
    HOME="$TMP" CLAUDE_CONFIG_DIR="$TMP/cfg" CORALLINE_CONFIG="$TMP/conf" COLUMNS=200 \
      PATH="$TMP/shim:$PATH" "$BASH" "$SCRIPT" "$@"
}
started() { sort "$TMP/started" | tr '\n' ' '; }
if printf -v _T '%(%s)T' -1 2>/dev/null; then D=""; else D="date "; fi
: > "$TMP/conf"
P='{"cwd":"'"$TMP/repo"'","model":{"display_name":"M"},"context_window":{"used_percentage":12}}'
OUT=$(render "$P"); check "${D}git jq " "default render" "$(started)"
case "$OUT" in (*M*) echo "ok    default render draws the model" ;; (*) echo "FAIL  default render is empty"; fail=1 ;; esac
for c in 'VL_CLOCK=24h' 'VL_CLOCK=12h' 'VL_CLOCK=24h VL_CLOCK_SECONDS=0' 'VL_CLOCK=12h VL_CLOCK_SECONDS=0'; do
  printf '%s\n' ${c} > "$TMP/conf"
  render "$P" > /dev/null; check "${D}git jq " "$c" "$(started)"
done
: > "$TMP/conf"
render '{"columns":100,"tasks":[{"id":"a","name":"n","status":"running"}]}' --subagent > /dev/null
check "${D}jq " "subagent rows" "$(started)"

# ── clock text without printf %()T ───────────────────────────────────────────
printf() {  # bash 3.2's printf: no %()T
  case "$*" in (*'%('*')T'*) return 1 ;; esac
  builtin printf "$@"
}
clock() { _NOW_24="$1" _NOW_12="$2"; now_strftime "$3"; echo "$_T"; }
check "13:05:09"    "24h with seconds" "$(clock 13:05:09 '01:05:09 PM' '%H:%M:%S')"
check "13:05"       "24h"              "$(clock 13:05:09 '01:05:09 PM' '%H:%M')"
check "01:05:09 PM" "12h with seconds" "$(clock 13:05:09 '01:05:09 PM' '%I:%M:%S %p')"
check "01:05 PM"    "12h"              "$(clock 13:05:09 '01:05:09 PM' '%I:%M %p')"
check "$(date +%Y)" "another format asks date" "$(clock 13:05:09 '01:05:09 PM' '%Y')"
check "$(date +%Y)" "no saved text asks date"  "$(clock '' '' '%Y')"
unset -f printf

# ── the agy part of the jq program ───────────────────────────────────────────
# A payload that only mentions the word renders as any other one does.
Q='{"cwd":"'"$TMP/plainname01"'","model":{"display_name":"M"},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":9999999999}}}'
printf 'VL_CLOCK=off\n' > "$TMP/conf"
mkdir -p "$TMP/plainname01"
A=$(render "$Q"); B=$(render "${Q//plainname01/antigravity}")
check "${A//plainname01/antigravity}" "the word in a path changes nothing" "$B"
G='{"product":"antigravity","cwd":"'"$TMP/plainname01"'","model":{"id":"gemini-x","display_name":"Gemini X"},"quota":{"gemini-5h":{"remaining_fraction":0.6,"reset_time":"2099-01-01T00:00:00Z","reset_in_seconds":900}}}'
case "$(render "$G")" in (*40%*) echo "ok    an agy payload still gets its limits" ;; (*) echo "FAIL  agy limits missing"; fail=1 ;; esac
check "$(render "$G")" "a JSON escape in the product name changes nothing" "$(render "${G/antigravity/anti\\u0067ravity}")"

exit "$fail"
