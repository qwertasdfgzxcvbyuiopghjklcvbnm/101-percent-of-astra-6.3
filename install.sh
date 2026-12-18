#!/usr/bin/env bash
# Installs the GPT-6.3 Astra skills, the Codex profile and the AGENTS.md rules.
# Safe to run twice: a second run changes nothing. Nothing of yours is lost:
# anything that differs is backed up first, and the AGENTS.md rules go in one
# marked block that is replaced on re-run. Your config.toml is never touched.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
skills_dir="${HOME}/.agents/skills"
codex_home="${CODEX_HOME:-${HOME}/.codex}"
stamp="$(date +%Y%m%d-%H%M%S)-$$"
begin="<!-- BEGIN 101-percent-of-astra-6.3 -->"
end="<!-- END 101-percent-of-astra-6.3 -->"

# Validate the existing managed block before creating directories or changing
# any files. A missing/duplicate/out-of-order marker must never truncate a
# user's AGENTS.md during the replacement awk pass below.
agents="$codex_home/AGENTS.md"
if [ -e "$agents" ]; then
  if ! awk -v b="$begin" -v e="$end" '
    $0 == b { if (inside) bad=1; begins++; inside=1; next }
    $0 == e { if (!inside) bad=1; ends++; inside=0; next }
    END { if (bad || inside || begins != ends || begins > 1) exit 1 }
  ' "$agents"; then
    echo "Error: $agents has an unmatched, duplicated or out-of-order 101-percent marker." >&2
    echo "No files were changed. Repair the marker pair and run the installer again." >&2
    exit 1
  fi
fi

mkdir -p "$skills_dir" "$codex_home"

echo "Skills -> $skills_dir"
for dir in "$here"/skills/*/; do
  name="$(basename "$dir")"
  dest="$skills_dir/$name"
  if [ -e "$dest" ]; then
    if diff -rq "$dir" "$dest" >/dev/null 2>&1; then
      echo "  = $name (already up to date)"
      continue
    fi
    # Backups go outside the skills dir, so Codex never loads two skills with one name.
    bk="${HOME}/.agents/skills-backup/$stamp"
    mkdir -p "$bk"
    mv "$dest" "$bk/$name"
    echo "  backed up old $name -> $bk/$name"
  fi
  cp -R "$dir" "$dest"
  echo "  + $name"
done

profile="$codex_home/astra.config.toml"
echo "Profile -> $profile"
if [ -e "$profile" ] && cmp -s "$here/config/astra.config.toml" "$profile"; then
  echo "  = already up to date"
else
  if [ -e "$profile" ]; then
    cp "$profile" "$profile.bak-101-percent-of-astra-6.3-$stamp"
    echo "  backed up old profile -> $profile.bak-101-percent-of-astra-6.3-$stamp"
  fi
  cat "$here/config/astra.config.toml" > "$profile"
  echo "  + astra.config.toml"
fi

echo "AGENTS.md rules -> $agents"
tmp="$(mktemp)"
trap 'rm -f "$tmp" "$tmp.trim"' EXIT
if [ -e "$agents" ]; then
  # Drop an old block from a previous run, keep everything else.
  # BINMODE=3 makes gawk in Git Bash on Windows keep CRLF; other awks ignore it.
  awk -v BINMODE=3 -v b="$begin" -v e="$end" '{l=$0; sub(/\r$/,"",l)} l==b{skip=1;next} l==e{skip=0;next} !skip' "$agents" > "$tmp"
  # Trim trailing blank lines, then add one blank line before the block, in the
  # file's own line ending. awk, not $(...): Git Bash drops CR inside $(...).
  awk -v BINMODE=3 '{ l = $0; sub(/\r$/, "", l); eol = ($0 ~ /\r$/) ? "\r\n" : "\n" }
    l ~ /^[ \t]*$/ { buf = buf $0 "\n"; next }
    { printf "%s%s\n", buf, $0; buf = "" ; last = eol; any = 1 }
    END { if (any) printf "%s", last }' "$tmp" > "$tmp.trim"
  cat "$tmp.trim" > "$tmp"
  rm -f "$tmp.trim"
fi
{ echo "$begin"; cat "$here/AGENTS.md"; echo "$end"; } >> "$tmp"
if [ -e "$agents" ] && cmp -s "$tmp" "$agents"; then
  echo "  = already up to date"
else
  if [ -e "$agents" ]; then
    cp "$agents" "$agents.bak-101-percent-of-astra-6.3-$stamp"
    echo "  backed up your AGENTS.md -> $agents.bak-101-percent-of-astra-6.3-$stamp"
  fi
  # Write through, so a symlinked AGENTS.md stays a symlink.
  cat "$tmp" > "$agents"
  echo "  rules block written (your own lines are kept)"
fi

if [ -e "$codex_home/AGENTS.override.md" ]; then
  echo
  echo "Note: $codex_home/AGENTS.override.md exists. Codex reads it instead of AGENTS.md,"
  echo "so the rules block above is not used until you move your rules out of it."
fi

echo
echo "Done. Start Codex with:  codex -p astra"
echo "First step:  \$astra-tune-instructions"
