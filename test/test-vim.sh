#!/usr/bin/env bash
# End-to-end tests for the opt-in `vim` segment (Claude Code and agy .vim.mode).
# Renders the real statusline.sh under the bash running this file, so
# `/bin/bash test/test-vim.sh` checks macOS bash 3.2.
#
#   bash test/test-vim.sh
#
# Exits non-zero if any case fails. Needs bash and jq.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../statusline.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP  jq not available"; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export CLAUDE_CONFIG_DIR="$TMP/cfg" CORALLINE_NO_SAMPLE=1
mkdir -p "$CLAUDE_CONFIG_DIR"

printf 'VL_CLOCK=off\nVL_ASCII=1\nVL_SEGMENTS="model vim"\n' > "$TMP/short.conf"
printf 'VL_CLOCK=off\nVL_ASCII=1\nVL_SEGMENTS="model vim"\nVL_VIM_STYLE="full"\n' > "$TMP/full.conf"
printf 'VL_CLOCK=off\nVL_ASCII=1\nVL_SEGMENTS="model vim"\nVL_VIM_STYLE="FULL"\n' > "$TMP/upper-full.conf"
printf 'VL_CLOCK=off\nVL_ASCII=1\nVL_SEGMENTS="model vim"\nVL_BG_VIM_NORMAL=67\nVL_BG_VIM_INSERT=65\nVL_BG_VIM_VISUAL=96\n' > "$TMP/bg.conf"
printf 'VL_CLOCK=off\n' > "$TMP/default.conf"

render() {  # $1=payload $2=conf → plain text
  printf '%s' "$1" | CORALLINE_CONFIG="$2" COLUMNS=200 "$BASH" "$SCRIPT" |
    sed 's/\x1b\[[0-9;]*m//g'
}
render_raw() {  # $1=payload $2=conf → ANSI output
  printf '%s' "$1" | CORALLINE_CONFIG="$2" COLUMNS=200 "$BASH" "$SCRIPT"
}

fail=0
check() {  # $1=label $2=expected $3=actual
  if [ "$3" = "$2" ]; then printf 'ok    %s\n' "$1"
  else printf 'FAIL  %s\n      want=[%s]\n      got =[%s]\n' "$1" "$2" "$3"; fail=1; fi
}
has() { case "$2" in (*"$1"*) echo yes ;; (*) echo no ;; esac; }

check "NORMAL renders N in short style"        " ◆ Opus  N "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"NORMAL"}}' "$TMP/short.conf")"
check "INSERT renders I in short style"        " ◆ Opus  I "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"INSERT"}}' "$TMP/short.conf")"
check "lowercase insert renders I"             " ◆ Opus  I "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"insert"}}' "$TMP/short.conf")"
check "VISUAL renders V in short style"        " ◆ Opus  V "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"VISUAL"}}' "$TMP/short.conf")"
check "VISUAL LINE renders V in short style"   " ◆ Opus  V "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"VISUAL LINE"}}' "$TMP/short.conf")"
check "VISUAL BLOCK renders V in short style"  " ◆ Opus  V "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"VISUAL BLOCK"}}' "$TMP/short.conf")"

check "NORMAL renders NORMAL in full style"    " ◆ Opus  NORMAL " "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"NORMAL"}}' "$TMP/full.conf")"
check "INSERT renders INSERT in full style"    " ◆ Opus  INSERT " "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"INSERT"}}' "$TMP/full.conf")"
check "VISUAL LINE renders VISUAL in full"     " ◆ Opus  VISUAL " "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"VISUAL LINE"}}' "$TMP/full.conf")"
check "VL_VIM_STYLE=FULL falls back to short"  " ◆ Opus  N "      "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"NORMAL"}}' "$TMP/upper-full.conf")"

check "missing vim object hides segment"       " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"}}' "$TMP/short.conf")"
check "empty mode hides segment"               " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":""}}' "$TMP/short.conf")"
check "unknown mode hides segment"             " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"REPLACE"}}' "$TMP/short.conf")"
check "unsupported visual suffix hides"        " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"VISUAL UNKNOWN"}}' "$TMP/short.conf")"
check "non-string mode hides segment"          " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":123}}' "$TMP/short.conf")"
check "control char in mode hides segment"     " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"NOR\nMAL"}}' "$TMP/short.conf")"
check "non-ASCII long-s mode hides segment"    " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"vim":{"mode":"in\u017fert"}}' "$TMP/short.conf")"
check "wrong-case key hides segment"           " ◆ Opus "         "$(render '{"model":{"display_name":"Opus"},"Vim":{"mode":"NORMAL"}}' "$TMP/short.conf")"

check "custom VL_BG_VIM_NORMAL applies bg 67"  yes "$(has ';5;67m' "$(render_raw '{"model":{"display_name":"Opus"},"vim":{"mode":"NORMAL"}}' "$TMP/bg.conf")")"
check "custom VL_BG_VIM_INSERT applies bg 65"  yes "$(has ';5;65m' "$(render_raw '{"model":{"display_name":"Opus"},"vim":{"mode":"INSERT"}}' "$TMP/bg.conf")")"
check "custom VL_BG_VIM_VISUAL applies bg 96"  yes "$(has ';5;96m' "$(render_raw '{"model":{"display_name":"Opus"},"vim":{"mode":"VISUAL"}}' "$TMP/bg.conf")")"

# Without a theme and in every theme each mode's color differs from the pills vim can sit beside (relay,
# effort and subagents may be off); equal backgrounds draw two pills as one block.
DEFS=$(sed -n '/^VL_BG_[A-Z0-9_]*=/p' "$SCRIPT")
clashes() {  # $1=theme file → "MODE=neighbor " for each shared color
  (
    eval "$DEFS"
    . "$1"
    for v in "NORMAL:${VL_BG_VIM_NORMAL:-$VL_BG_DIR}" "INSERT:${VL_BG_VIM_INSERT:-$VL_BG_GIT_OK}" "VISUAL:${VL_BG_VIM_VISUAL:-$VL_BG_COST}"; do
      for n in "model:$VL_BG_MODEL" "relay:${VL_BG_RELAY:-$VL_BG_STYLE}" "effort:$VL_BG_EFFORT" \
               "subagents:${VL_BG_SUBAGENTS:-$VL_BG_DURATION}" "ctx:$VL_BG_CTX"; do
        [ "${v#*:}" = "${n#*:}" ] && printf '%s=%s ' "${v%%:*}" "${n%%:*}"
      done
    done
  )
}
check "no theme: vim colors differ from adjacent pills" "" "$(clashes /dev/null)"
for t in "$HERE"/../themes/*.conf; do
  check "$(basename "$t" .conf): vim colors differ from adjacent pills" "" "$(clashes "$t")"
done

# Default bar stays untouched when vim is not in VL_SEGMENTS.
a=$(render_raw '{"model":{"display_name":"Opus"}}' "$TMP/default.conf")
b=$(render_raw '{"model":{"display_name":"Opus"},"vim":{"mode":"NORMAL"}}' "$TMP/default.conf")
check "default bar ignores vim when not listed" "$a" "$b"

exit "$fail"
