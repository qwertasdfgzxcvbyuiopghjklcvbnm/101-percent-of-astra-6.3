#!/usr/bin/env bash
# Usage: bash tests/test_install.sh [REPO_ROOT]   (default: repo this file lives in)
# Tests install.sh in a throwaway HOME per case. Runs on Linux and macOS (bash 3.2, BSD tools).
#   A ~/.codex with AGENTS.md and config.toml   B same under CODEX_HOME (no ~/.codex)
#   C nothing exists                            D different ~/.agents/skills/astra-retro
#   E AGENTS.md with CRLF, no final newline     F AGENTS.override.md present
#   G HOME, CODEX_HOME and repo path with spaces H AGENTS.md is a symlink
#   I AGENTS.md with CRLF and a final newline
# Also runs in Git Bash on Windows (case H is skipped where symlinks can't be made).
set -u
REPO="${1:-$(dirname "$0")/..}"
REPO="$(cd "$REPO" && pwd)"
REAL_HOME="${HOME:-}"
BEGIN='<!-- BEGIN 101-percent-of-astra-6.3 -->'
END='<!-- END 101-percent-of-astra-6.3 -->'
PASSES=0
FAILS=0
CASE="-"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/astra-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/logs"

ok()  { echo "PASS  [$CASE] $1"; PASSES=$((PASSES+1)); }
bad() { echo "FAIL  [$CASE] $1"; FAILS=$((FAILS+1)); }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
count_is() { # desc fixed-line file want
  local n; n="$(grep -cFx -- "$2" "$3" 2>/dev/null)"; n="${n:-0}"
  if [ "$n" = "$4" ]; then ok "$1 (=$4)"; else bad "$1 (got $n, want $4)"; fi
}

# Full listing with content checksums (portable: no find -printf, no stat).
snap() {
  ( cd "$1" && find . | LC_ALL=C sort | while IFS= read -r p; do
      if [ -L "$p" ]; then echo "L $p -> $(readlink "$p")"
      elif [ -d "$p" ]; then echo "D $p"
      else echo "F $p $(cksum < "$p")"; fi
    done )
}
# Only the paths the installers can write. Codex itself writes sessions and logs
# under ~/.codex all the time, so a snapshot of the whole folder would fail on any
# computer where Codex is running.
real_snap() {
  [ -n "$REAL_HOME" ] || return 0
  local p
  for p in "$REAL_HOME/.codex/AGENTS.md" "$REAL_HOME/.codex/AGENTS.override.md" \
           "$REAL_HOME/.codex/astra.config.toml" "$REAL_HOME/.codex/config.toml" \
           "$REAL_HOME"/.codex/*.bak-101-percent-of-astra-6.3-* \
           "$REAL_HOME"/.agents/skills/astra-* "$REAL_HOME/.agents/skills-backup"; do
    if [ -L "$p" ]; then echo "L $p -> $(readlink "$p") $(cksum < "$p" 2>/dev/null)"
    elif [ -d "$p" ]; then echo "D $p"; snap "$p"
    elif [ -e "$p" ]; then echo "F $p $(cksum < "$p")"; fi
  done
}
repo_snap() { ( cd "$REPO" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r p; do echo "$p $(cksum < "$p")"; done ); }

PY_OK=0
if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then PY_OK=1; fi

write_user_files() { # dir
  mkdir -p "$1"
  printf '# my rules\nkeep me\n' > "$1/AGENTS.md"
  printf 'model = "gpt-6.2-astra"\n\n[profiles.mine]\nmodel = "x"\n' > "$1/config.toml"
}

run_case() {
  CASE="$1"
  local T="$ROOT/case$CASE" H CD CH="" R="$REPO" USERFILES=1 HASCFG=1
  H="$T/home"
  mkdir -p "$T/fakebin"
  # fake sudo on PATH: logs any call and fails
  printf '#!/bin/sh\necho "$@" >> "%s/logs/%s.sudo"\nexit 1\n' "$ROOT" "$CASE" > "$T/fakebin/sudo"
  chmod +x "$T/fakebin/sudo"
  CD="$H/.codex"
  local ORIG="$ROOT/logs/$CASE.orig-agents" CFGREF="$ROOT/logs/$CASE.orig-config"
  case "$CASE" in
    A) mkdir -p "$H"; write_user_files "$CD" ;;
    B) mkdir -p "$H"; CH="$T/elsewhere/codex-data"; CD="$CH"; write_user_files "$CD" ;;
    C) mkdir -p "$H"; USERFILES=0; HASCFG=0 ;;
    D) mkdir -p "$H/.agents/skills/astra-retro"; USERFILES=0; HASCFG=0
       echo "old skill" > "$H/.agents/skills/astra-retro/SKILL.md"
       echo "extra" > "$H/.agents/skills/astra-retro/extra.txt" ;;
    E) mkdir -p "$H" "$CD"
       printf '# my rules\r\nkeep me' > "$CD/AGENTS.md"
       printf 'model = "gpt-6.2-astra"\r\n' > "$CD/config.toml" ;;
    F) mkdir -p "$H"; write_user_files "$CD"; printf 'override rules\n' > "$CD/AGENTS.override.md" ;;
    G) H="$T/my home"; CH="$T/my codex dir"; CD="$CH"; R="$T/my repo"
       mkdir -p "$H" "$R"
       ( cd "$REPO" && tar cf - --exclude=.git . ) | ( cd "$R" && tar xf - )
       write_user_files "$CD" ;;
    H) mkdir -p "$H" "$CD" "$T/elsewhere"
       printf '# my rules\nkeep me\n' > "$T/elsewhere/real agents.md"
       ln -s "$T/elsewhere/real agents.md" "$CD/AGENTS.md"
       if [ ! -L "$CD/AGENTS.md" ]; then echo "SKIP  [H] this system can't make symlinks"; return 0; fi
       printf 'model = "gpt-6.2-astra"\n' > "$CD/config.toml" ;;
    I) mkdir -p "$H" "$CD"
       printf '# my rules\r\nkeep me\r\n' > "$CD/AGENTS.md"
       printf 'model = "gpt-6.2-astra"\r\n' > "$CD/config.toml" ;;
  esac
  [ "$USERFILES" = 1 ] && cat "$CD/AGENTS.md" > "$ORIG"
  [ "$HASCFG" = 1 ] && cat "$CD/config.toml" > "$CFGREF"

  local before_real before_repo
  before_real="$(real_snap)"; before_repo="$(repo_snap)"

  runit() { # n
    if [ -n "$CH" ]; then
      ( cd "$T" && env -i PATH="$T/fakebin:$PATH" ${TEMP:+"TEMP=$TEMP"} ${TMP:+"TMP=$TMP"} ${TMPDIR:+"TMPDIR=$TMPDIR"} HOME="$H" CODEX_HOME="$CH" bash "$R/install.sh" </dev/null >"$ROOT/logs/$CASE.out.$1" 2>&1 )
    else
      ( cd "$T" && env -i PATH="$T/fakebin:$PATH" ${TEMP:+"TEMP=$TEMP"} ${TMP:+"TMP=$TMP"} ${TMPDIR:+"TMPDIR=$TMPDIR"} HOME="$H" bash "$R/install.sh" </dev/null >"$ROOT/logs/$CASE.out.$1" 2>&1 )
    fi
  }
  local rc1 rc2 s1 s2
  runit 1; rc1=$?
  s1="$(snap "$T")"
  runit 2; rc2=$?
  s2="$(snap "$T")"
  if [ "$rc1" = 0 ]; then ok "exit 0 (run 1)"; else bad "exit $rc1 (run 1): $(tail -n 3 "$ROOT/logs/$CASE.out.1" | tr '\n' ' ')"; fi
  if [ "$rc2" = 0 ]; then ok "exit 0 (run 2)"; else bad "exit $rc2 (run 2): $(tail -n 3 "$ROOT/logs/$CASE.out.2" | tr '\n' ' ')"; fi
  if [ "$s1" = "$s2" ]; then ok "second run changed nothing under temp root"; else
    bad "second run changed files:"; diff <(echo "$s1") <(echo "$s2") | head -n 8; fi

  # skills
  local s name n=0
  for s in "$R"/skills/*/; do
    name="$(basename "$s")"; n=$((n+1))
    check "skill $name SKILL.md identical" cmp -s "$s/SKILL.md" "$H/.agents/skills/$name/SKILL.md"
    check "skill $name folder identical" diff -r "$s" "$H/.agents/skills/$name"
  done
  if [ "$n" -gt 0 ]; then ok "repo has $n skills"; else bad "repo has no skills"; fi
  if [ "$CASE" = D ]; then
    local bkdir; bkdir="$(ls -d "$H"/.agents/skills-backup/*/astra-retro 2>/dev/null | head -n 1)"
    check "D old astra-retro moved to skills-backup" test -n "$bkdir" -a -f "$bkdir/extra.txt"
    check "D backup keeps old content" grep -qx 'old skill' "$bkdir/SKILL.md"
    check "D old extra file gone from installed skill" test ! -e "$H/.agents/skills/astra-retro/extra.txt"
    check "D backup is outside skills/" test ! -e "$H/.agents/skills/astra-retro-backup"
  else
    check "no skills-backup created" test ! -e "$H/.agents/skills-backup"
  fi

  # astra.config.toml
  check "astra.config.toml identical to repo" cmp -s "$R/config/astra.config.toml" "$CD/astra.config.toml"
  if [ "$PY_OK" = 1 ]; then
    check "astra.config.toml parses (tomllib)" python3 -c 'import sys,tomllib; tomllib.load(open(sys.argv[1],"rb"))' "$CD/astra.config.toml"
  else
    echo "SKIP  [$CASE] astra.config.toml parse (python3 < 3.11 or missing)"
  fi

  # config.toml never created or modified
  if [ "$HASCFG" = 1 ]; then
    check "config.toml byte-identical" cmp -s "$CFGREF" "$CD/config.toml"
    check "no config.toml backup" test -z "$(ls "$CD" | grep '^config.toml.' )"
  else
    check "config.toml absent" test ! -e "$CD/config.toml"
  fi

  # AGENTS.md
  count_is "BEGIN marker once" "$BEGIN" "$CD/AGENTS.md" 1
  count_is "END marker once" "$END" "$CD/AGENTS.md" 1
  awk -v b="$BEGIN" -v e="$END" '$0==b{f=1;next} $0==e{f=0} f' "$CD/AGENTS.md" > "$ROOT/logs/$CASE.block"
  check "block equals repo AGENTS.md" cmp -s "$R/AGENTS.md" "$ROOT/logs/$CASE.block"
  if [ "$USERFILES" = 1 ]; then
    local len; len="$(wc -c < "$ORIG" | tr -d ' ')"
    check "user's original AGENTS.md text kept as prefix" bash -c 'head -c "$1" "$2" | cmp -s - "$3"' _ "$len" "$CD/AGENTS.md" "$ORIG"
    check "user line '# my rules' kept" grep -qF '# my rules' "$CD/AGENTS.md"
    check "user line 'keep me' kept" grep -qF 'keep me' "$CD/AGENTS.md"
    check "AGENTS.md backup exists" test -n "$(ls "$CD" | grep '^AGENTS.md.bak-101-percent-of-astra-6.3-')"
    check "AGENTS.md backup holds original" bash -c 'cat "$1"/AGENTS.md.bak-101-percent-of-astra-6.3-* | head -n 1 | grep -qF "# my rules"' _ "$CD"
  else
    check "AGENTS.md created" test -f "$CD/AGENTS.md"
    check "no AGENTS.md backup" test -z "$(ls "$CD" | grep '^AGENTS.md.bak-')"
  fi

  # no sudo
  check "never called sudo" test ! -e "$ROOT/logs/$CASE.sudo"

  # case specifics
  case "$CASE" in
    B|G) check "default ~/.codex not created" test ! -e "$H/.codex" ;;
    E)   check "CRLF user lines preserved" grep -q "$(printf 'keep me')" "$CD/AGENTS.md"
         check "CRLF line ending kept" bash -c 'head -n 1 "$1" | od -c | grep -q "\\\\r"' _ "$CD/AGENTS.md" ;;
    F)   check "output mentions AGENTS.override.md (run 1)" grep -qF 'AGENTS.override.md' "$ROOT/logs/$CASE.out.1"
         check "override file untouched" grep -qx 'override rules' "$CD/AGENTS.override.md" ;;
    I)   printf '# my rules\r\nkeep me\r\n\r\n%s' "$BEGIN" > "$ROOT/logs/I.want"
         head -c "$(( $(wc -c < "$ROOT/logs/I.want") ))" "$CD/AGENTS.md" > "$ROOT/logs/I.got"
         check "CRLF kept on user lines and the blank line before the block" cmp -s "$ROOT/logs/I.want" "$ROOT/logs/I.got" ;;
    H)   check "AGENTS.md still a symlink" test -L "$CD/AGENTS.md"
         check "symlink target unchanged" test "$(readlink "$CD/AGENTS.md")" = "$T/elsewhere/real agents.md"
         count_is "symlink target has BEGIN once" "$BEGIN" "$T/elsewhere/real agents.md" 1
         count_is "symlink target has END once" "$END" "$T/elsewhere/real agents.md" 1 ;;
  esac
  if [ "$CASE" != F ]; then
    check "no override note when no override file" bash -c '! grep -qF AGENTS.override.md "$1"' _ "$ROOT/logs/$CASE.out.1"
  fi

  # outside effects
  check "real HOME .codex/.agents untouched" test "$before_real" = "$(real_snap)"
  check "repo files unchanged" test "$before_repo" = "$(repo_snap)"
}

[ -f "$REPO/install.sh" ] || { echo "FAIL  install.sh not found in $REPO"; exit 1; }
for c in A B C D E F G H I; do run_case "$c"; done

# Malformed managed markers must fail before touching any install target.
run_bad_marker_case() {
  local name="$1" body="$2" T="$ROOT/bad-$1" H="$ROOT/bad-$1/home" CD="$ROOT/bad-$1/home/.codex"
  mkdir -p "$CD"
  printf '%s' "$body" > "$CD/AGENTS.md"
  local before after rc
  before="$(snap "$T")"
  ( env -i PATH="$PATH" HOME="$H" bash "$REPO/install.sh" </dev/null >"$ROOT/logs/bad-$1.out" 2>&1 ); rc=$?
  after="$(snap "$T")"
  if [ "$rc" -ne 0 ]; then ok "$name malformed markers rejected"; else bad "$name malformed markers accepted"; fi
  if [ "$before" = "$after" ]; then ok "$name rejection made no filesystem changes"; else bad "$name rejection changed files"; fi
  check "$name original AGENTS.md preserved byte-for-byte" grep -qF 'keep this user content' "$CD/AGENTS.md"
}
run_bad_marker_case "orphan BEGIN" "# user rules
<!-- BEGIN 101-percent-of-astra-6.3 -->
keep this user content
"
run_bad_marker_case "orphan END" "# user rules
keep this user content
<!-- END 101-percent-of-astra-6.3 -->
"
run_bad_marker_case "duplicate pair" "# user rules
<!-- BEGIN 101-percent-of-astra-6.3 -->
old
<!-- END 101-percent-of-astra-6.3 -->
<!-- BEGIN 101-percent-of-astra-6.3 -->
again
<!-- END 101-percent-of-astra-6.3 -->
keep this user content
"
echo
echo "PASS: $PASSES  FAIL: $FAILS"
if [ "$FAILS" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "FAILED"; exit 1; fi
