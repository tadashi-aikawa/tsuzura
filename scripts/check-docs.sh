#!/usr/bin/env bash
# CLAUDE.md と設計ノートの大きさと、CLAUDE.md の表と docs/*-design.md の過不足を検査する。
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INDEX_LIMIT=30000
NOTE_LIMIT=40000
failed=0

fail() {
  echo "$1" >&2
  failed=1
}

check_size() {
  local size
  size="$(wc -c <"$ROOT/$1" | tr -d ' ')"
  if ((size > $2)); then
    fail "$1: $size bytes (limit $2). 話題で分けてください。"
  fi
}

check_size CLAUDE.md "$INDEX_LIMIT"

# 表の2列目に書いたノートだけを数える。本文での言及は索引とみなさない。
indexed="$(awk -F'|' '/^\|/ { print $3 }' "$ROOT/CLAUDE.md" | grep -oE 'docs/[a-z0-9-]+-design\.md' | sort -u || true)"

for path in "$ROOT"/docs/*-design.md; do
  note="docs/$(basename "$path")"
  check_size "$note" "$NOTE_LIMIT"
  if ! grep -qxF "$note" <<<"$indexed"; then
    fail "$note: CLAUDE.md の「設計ノート」の表にありません。"
  fi
done

while IFS= read -r note; do
  if [[ -n "$note" && ! -f "$ROOT/$note" ]]; then
    fail "$note: CLAUDE.md の表にありますが、ファイルがありません。"
  fi
done <<<"$indexed"

if [[ "$failed" == 0 ]]; then
  echo "docs check passed"
fi
exit "$failed"
