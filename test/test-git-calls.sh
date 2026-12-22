#!/usr/bin/env bash
# Tests for the git side of a render: the status text parser, the project name and
# stash count read from git's own files, how many git processes a render starts,
# and the lookup of the real git behind Apple's /usr/bin/git shim.
#
# Every expected value comes from git itself, or from a line-by-line parser kept
# here as the reference, never from the code under test.
#
#   bash test/test-git-calls.sh
#
# Renders run under the bash running this file, so `/bin/bash test/...` checks
# bash 3.2. Exits non-zero if any case fails. Needs bash, jq and git.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../statusline.sh"
eval "$(sed -n '/^git_parse() {/,/^}/p' "$SCRIPT")"
eval "$(sed -n '/^git_common() {/,/^}/p' "$SCRIPT")"
eval "$(sed -n '/^git_bin() {/,/^}/p' "$SCRIPT")"

TMP=$(mktemp -d) && [ -n "$TMP" ] && [ -d "$TMP" ] || { echo "FAIL  no temporary directory"; exit 1; }
TMP=$(cd "$TMP" && pwd -P) || exit 1        # git_common declines symlinked paths (/var on macOS)
trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_CEILING_DIRECTORIES GIT_OBJECT_DIRECTORY

fail=0
check() {  # $1=expected  $2=label  $3=actual
  if [ "$3" = "$1" ]; then printf 'ok    %s\n' "$2"
  else printf 'FAIL  %s want=%q got=%q\n' "$2" "$1" "$3"; fail=1; fi
}

# ── git_parse against a line-by-line reference ───────────────────────────────
reference() {
  local line
  while IFS= read -r line; do
    case "$line" in
      "# branch.oid "*)  oid="${line#\# branch.oid }" ;;
      "# branch.head "*) head="${line#\# branch.head }" ;;
      "# branch.ab "*)   set -- ${line#\# branch.ab }; a="${1#+}"; b="${2#-}" ;;
      "? "*)             untracked=1 ;;
      [12]" "*)          case "${line:2:1}" in [!.]) staged=1 ;; esac
                         case "${line:3:1}" in [!.]) unstaged=1 ;; esac ;;
      "u "*)             unstaged=1 ;;
    esac
  done <<EOF
$1
EOF
}
parsed() {  # $1=function $2=text -> every field on one line
  local oid="" head="" a="" b="" staged=0 unstaged=0 untracked=0
  "$1" "$2"
  printf '%s|%s|%s|%s|%s%s%s' "$oid" "$head" "$a" "$b" "$staged" "$unstaged" "$untracked"
}
H=$'# branch.oid 0123456789abcdef\n# branch.head main'
U=$'\n# branch.upstream origin/main\n# branch.ab +3 -12'
parse_case() { check "$(parsed reference "$2")" "parse: $1" "$(parsed git_parse "$2")"; }
parse_case "empty text"           ""
parse_case "clean"                "$H"
parse_case "ahead and behind"     "$H$U"
parse_case "detached"             $'# branch.oid 0123456789abcdef\n# branch.head (detached)'
parse_case "no commits yet"       $'# branch.oid (initial)\n# branch.head main\n? a'
parse_case "stash header"         "$H$U"$'\n# stash 2\n1 .M N... 100644 100644 100644 a b f'
parse_case "staged"               "$H"$'\n1 M. N... 100644 100644 100644 a b f'
parse_case "unstaged"             "$H"$'\n1 .M N... 100644 100644 100644 a b f'
parse_case "staged and unstaged"  "$H"$'\n1 MM N... 100644 100644 100644 a b f'
parse_case "staged then unstaged" "$H"$'\n1 A. N... 1 1 1 a b f\n1 .D N... 1 1 1 a b g'
parse_case "rename"               "$H"$'\n2 R. N... 1 1 1 a b R100 new\told'
parse_case "copy, worktree side"  "$H"$'\n2 .C N... 1 1 1 a b C90 new\told'
parse_case "unmerged"             "$H"$'\nu UU N... 1 1 1 1 a b c f'
parse_case "untracked"            "$H$U"$'\n? f'
parse_case "all kinds"            "$H$U"$'\n1 M. N... 1 1 1 a b f\n1 .M N... 1 1 1 a b g\nu UU N... 1 1 1 1 a b c h\n? i'
parse_case "names like entries"   "$H"$'\n1 M. N... 1 1 1 a b x ? y 1 .M u U\n1 A. N... 1 1 1 a b # branch.head no'
parse_case "untracked like headers" "$H"$'\n? # branch.head no\n? 1 MM x\n? u UU x'
parse_case "non-ASCII branch"     $'# branch.oid 0123456789abcdef\n# branch.head caf\303\251/\344\270\255\n? f'

# ── project and stash: what the pill shows against what git says ─────────────
R="$TMP/main repo"; mkdir -p "$R/sub/deep"; git -C "$R" init -q
git -C "$R" symbolic-ref HEAD refs/heads/main
echo 0 > "$R/f"; echo x > "$R/sub/deep/x"; git -C "$R" add f sub; git -C "$R" commit -q -m init
stash_one() { echo "$RANDOM$2" >> "$1/f"; git -C "$1" stash -q; }
W="$TMP/wt"; git -C "$R" worktree add -q "$W" -b wt
P="$TMP/parent"; mkdir -p "$P"; git -C "$P" init -q; git -C "$P" commit -q --allow-empty -m init
git -C "$P" -c protocol.file.allow=always submodule --quiet add "$R" module 2>/dev/null
S="$TMP/sep"; git init -q --separate-git-dir "$TMP/sep.gitdir" "$S"; echo 0 > "$S/f"; git -C "$S" add f; git -C "$S" commit -q -m init
ln -s "$R" "$TMP/link"; ln -s "$R/sub" "$TMP/linksub"; ln -s "$R/sub" "$P/cross"
mkdir -p "$TMP/none"

REAL_GIT=$(command -v git)
mkdir -p "$TMP/shim"
printf '#!/bin/bash\necho x >> "%s/calls"\nexec "%s" "$@"\n' "$TMP" "$REAL_GIT" > "$TMP/shim/git"
chmod +x "$TMP/shim/git"
cat > "$TMP/conf" <<'CONF'
VL_CLOCK=off
VL_ASCII=0
VL_NAME_MAX=0
VL_SEGMENTS=$T_SEGS
VL_GIT_CACHE_TTL=${T_TTL:-0}
CONF
export CLAUDE_CONFIG_DIR="$TMP/cfg"
plain() {  # $1=cwd -> the rendered row without escapes; git runs are logged to calls
  : > "$TMP/calls"
  printf '{"cwd":"%s","model":{"display_name":"M"}}' "$1" |
    CORALLINE_CONFIG="$TMP/conf" COLUMNS=200 PATH="$TMP/shim:$PATH" "$BASH" "$SCRIPT" |
    LC_ALL=C sed $'s/\033\\[[0-9;]*m//g'
}
calls() { wc -l < "$TMP/calls" | tr -d ' '; }
want_name() {
  local c; c=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  c="${c%/.git}"; printf '%s' "${c##*/}"
}
want_stash() { git -C "$1" rev-list --walk-reflogs --count refs/stash 2>/dev/null || printf 0; }
place() {  # $1=label $2=cwd $3=git runs expected
  local out n; n=$(want_name "$2")
  out=$(T_SEGS="project stash" plain "$2")
  check "$3" "$1: git runs" "$(calls)"
  case "$out" in (*" $n "*) echo "ok    $1: project name" ;; (*) printf 'FAIL  %s: project name want=%q in %q\n' "$1" "$n" "$out"; fail=1 ;; esac
  n=$(want_stash "$2")
  if [ "$n" -gt 0 ]; then
    case "$out" in (*"⚑ $n "*) echo "ok    $1: stash count $n" ;; (*) printf 'FAIL  %s: stash count want=%q in %q\n' "$1" "$n" "$out"; fail=1 ;; esac
  else
    case "$out" in (*"⚑"*) printf 'FAIL  %s: stash pill without a stash: %q\n' "$1" "$out"; fail=1 ;; (*) echo "ok    $1: no stash pill" ;; esac
  fi
}
place "repository, no stash"      "$R" 1
stash_one "$R" a; stash_one "$R" b; stash_one "$R" c
check 3 "fixture holds three stashes" "$(want_stash "$R")"
place "repository"                "$R" 1
place "subdirectory"              "$R/sub/deep" 1
place "trailing slash"            "$R/" 1
place "linked worktree"           "$W" 1
git -C "$R" stash drop -q
place "after a drop"              "$R" 1
# layouts git_common leaves to git: same answers, git's own calls
place "symlink to the repository" "$TMP/link" 3
place "symlink to a subdirectory" "$TMP/linksub/deep" 3
place "symlink into another repository" "$P/cross/deep" 3
place "submodule"                 "$P/module" 3
place "separate git dir"          "$S" 3
git -C "$R" stash clear
place "after a clear"             "$R" 1
if git init -q --ref-format=reftable "$TMP/rt" 2>/dev/null; then
  echo 0 > "$TMP/rt/f"; git -C "$TMP/rt" add f; git -C "$TMP/rt" commit -q -m init; stash_one "$TMP/rt" a
  place "reftable repository"     "$TMP/rt" 3
else
  echo "ok    skipped: this git has no reftable support"
fi
T_SEGS="project stash git" plain "$TMP/none" > /dev/null
check 1 "outside a repository: git runs" "$(calls)"

# a cache hit starts no git for project and stash either
stash_one "$R" d
A=$(T_TTL=60 T_SEGS="git project stash" plain "$R"); check 1 "cache miss: git runs" "$(calls)"
B=$(T_TTL=60 T_SEGS="git project stash" plain "$R"); check 0 "cache hit: git runs" "$(calls)"
check "$A" "cache hit: same row" "$B"

# an environment that redirects git is left to git
_GC=x; GIT_DIR="$R/.git" git_common "$R"; check "1:" "GIT_DIR set: declined" "$?:$_GC"
_GC=x; GIT_OBJECT_DIRECTORY="$R/.git/objects" git_common "$R"; check "1:" "GIT_OBJECT_DIRECTORY set: declined" "$?:$_GC"
for d in relative "$R/../wt" "$R/./sub" "$TMP//none" 'C:/x'; do
  _GC=x; git_common "$d"; check "1:" "declined: ${d#"$TMP"}" "$?:$_GC"
done
# a linked worktree whose .git file spells its path in an unusual way
_GC=x; git_common "$W"; check "0:$R/.git" "linked worktree: accepted" "$?:$_GC"
WG=$(cat "$W/.git"); WG="${WG#gitdir: }"
printf 'gitdir: %s/../worktrees/%s\n' "${WG%/*}" "${WG##*/}" >| "$W/.git"
_GC=x; git_common "$W"; check "1:" "gitdir through ..: declined" "$?:$_GC"
place "gitdir through .." "$W" 3
ln -s "$WG" "$TMP/gitdirlink"; printf 'gitdir: %s\n' "$TMP/gitdirlink" >| "$W/.git"
_GC=x; git_common "$W"; check "1:" "gitdir through a symlink: declined" "$?:$_GC"
printf 'gitdir: %s\n' "$WG" >| "$W/.git"
git init -q --bare "$TMP/bare.git"
_GC=x; git_common "$TMP/bare.git/refs"; check "1:" "bare repository: declined" "$?:$_GC"
mkdir -p "$R/sub/empty/.git"
_GC=x; git_common "$R/sub/empty"; check "1:" "empty .git directory: declined" "$?:$_GC"
rm -rf "$R/sub/empty"

# ── git_bin ──────────────────────────────────────────────────────────────────
bin_for() { ( OSTYPE="$1"; PATH="$2"; git_bin; printf '%s' "$_GIT" ); }
unset DEVELOPER_DIR TOOLCHAINS
check git "another git first on PATH is kept" "$(bin_for darwin27 "$TMP/shim:/usr/bin:/bin")"
check git "not macOS: plain git"              "$(bin_for linux-gnu /usr/bin:/bin)"
mkdir -p "$TMP/dev/usr/bin"; cp "$TMP/shim/git" "$TMP/dev/usr/bin/git"
if [ -x /usr/bin/git ]; then
  check "$TMP/dev/usr/bin/git" "DEVELOPER_DIR is followed" "$(DEVELOPER_DIR="$TMP/dev" bin_for darwin27 /usr/bin:/bin)"
  check git "DEVELOPER_DIR without a git keeps the shim"   "$(DEVELOPER_DIR="$TMP/none" bin_for darwin27 /usr/bin:/bin)"
  check git "an empty PATH entry is the current directory" "$(cd "$TMP/shim" && DEVELOPER_DIR="$TMP/dev" bin_for darwin27 :/usr/bin:/bin)"
  check "$TMP/dev/usr/bin/git" "a PATH entry is not a pattern" "$(DEVELOPER_DIR="$TMP/dev" bin_for darwin27 "$TMP/sh*:/usr/bin:/bin")"
  check git "TOOLCHAINS keeps the shim" "$(TOOLCHAINS=x DEVELOPER_DIR="$TMP/dev" bin_for darwin27 /usr/bin:/bin)"
fi
case "$OSTYPE" in (darwin*)
  want=$(xcrun -f git 2>/dev/null); got=$(bin_for "$OSTYPE" /usr/bin:/bin)
  # compare the files, since a selection link and its target are spelled differently
  if [ -n "$want" ] && [ "$got" != git ]; then
    [ "$got" -ef "$want" ] && echo "ok    the same git as xcrun" || { printf 'FAIL  xcrun runs %q, git_bin chose %q\n' "$want" "$got"; fail=1; }
  else
    printf 'ok    skipped: no selection to compare (xcrun=%q, git_bin=%q)\n' "$want" "$got"
  fi ;;
esac

exit "$fail"
