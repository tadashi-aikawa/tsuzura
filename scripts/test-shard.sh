#!/usr/bin/env bash
# テストを4つの組に分け、指定した組だけを直列で実行する。CIは組ごとに別のジョブで実行する。
# all は手元用。ビルドしてから4組を別々のプロセスで同時に実行し、失敗と集計だけを表示する。
# 1〜3はファイル名で選び、4は残りすべてを受け持つ。新しいテストファイルは、ここへ書かなくても4で実行される。
# 組の時間が偏ったら、CIのログの所要時間を見てファイルを移す。
set -euo pipefail

SHARD="${1:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

FILES_1="GitDiffTests GitGraphTests TabTests SplitPaneTests"
FILES_2="GitMarkdownDiffTests GitSyncTests GitSyncWindowTests GitChangePreviewTests GitSplitTests GitAuthorImagesTests"
FILES_3="FolderPreviewTests SyntaxPreviewTests MarkdownMarkupTests FileEditorTests EditorGitGutterTests EditorScrollTests RowFeedbackTests"

# テストのIDの末尾は「/ファイル名.swift:行:列」。
pattern() {
  echo "/($(echo "$*" | tr -s ' ' '|'))\\.swift:"
}

for file in $FILES_1 $FILES_2 $FILES_3; do
  if ! compgen -G "$ROOT/Tests/*/$file.swift" >/dev/null; then
    echo "test file not found: $file.swift" >&2
    exit 1
  fi
done

run_all() {
  swift build --package-path "$ROOT" --build-tests
  local logs shard failed=0 pids=()
  logs="$(mktemp -d)"
  for shard in 1 2 3 4; do
    "$0" "$shard" >"$logs/$shard.log" 2>&1 &
    pids+=($!)
  done
  for shard in 1 2 3 4; do
    if wait "${pids[shard - 1]}" && grep -q 'Test run with .* passed' "$logs/$shard.log"; then
      grep 'Test run with' "$logs/$shard.log"
    else
      failed=1
      echo "shard $shard failed: $logs/$shard.log" >&2
      grep -E '✘|error:' "$logs/$shard.log" | grep -v ' skipped\.$' >&2 || tail -n 20 "$logs/$shard.log" >&2
    fi
  done
  # 失敗したときは、調べられるようにログを残す。
  if [[ "$failed" == 0 ]]; then rm -r "$logs"; fi
  return "$failed"
}

case "$SHARD" in
  1) SELECT=(--filter "$(pattern "$FILES_1")") ;;
  2) SELECT=(--filter "$(pattern "$FILES_2")") ;;
  3) SELECT=(--filter "$(pattern "$FILES_3")") ;;
  4) SELECT=(--skip "$(pattern "$FILES_1 $FILES_2 $FILES_3")") ;;
  all) run_all; exit ;;
  *) echo "usage: $0 <1|2|3|4|all>" >&2; exit 1 ;;
esac

# ビルドは済んでいるので、ほかの組が .build をロックしていても待たない。
swift test --package-path "$ROOT" --skip-build --ignore-lock --no-parallel "${SELECT[@]}"
