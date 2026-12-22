#!/usr/bin/env bash
# テストを4つの組に分け、指定した組だけを直列で実行する。CIは組ごとに別のジョブで実行する。
# 1〜3はファイル名で選び、4は残りすべてを受け持つ。新しいテストファイルは、ここへ書かなくても4で実行される。
# 組の時間が偏ったら、CIのログの所要時間を見てファイルを移す。
set -euo pipefail

SHARD="${1:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

FILES_1="GitDiffTests GitGraphTests"
FILES_2="GitMarkdownDiffTests GitSyncWindowTests GitChangePreviewTests GitSplitTests GitAuthorImagesTests"
FILES_3="FolderPreviewTests SyntaxPreviewTests MarkdownMarkupTests FileEditorTests EditorGitGutterTests EditorScrollTests"

# テストのIDの末尾は「/ファイル名.swift:行:列」。
pattern() {
  echo "/($(echo "$*" | tr -s ' ' '|'))\\.swift:"
}

for file in $FILES_1 $FILES_2 $FILES_3; do
  if [[ ! -f "$ROOT/Tests/TsuzuraTests/$file.swift" ]]; then
    echo "test file not found: $file.swift" >&2
    exit 1
  fi
done

case "$SHARD" in
  1) SELECT=(--filter "$(pattern "$FILES_1")") ;;
  2) SELECT=(--filter "$(pattern "$FILES_2")") ;;
  3) SELECT=(--filter "$(pattern "$FILES_3")") ;;
  4) SELECT=(--skip "$(pattern "$FILES_1 $FILES_2 $FILES_3")") ;;
  *) echo "usage: $0 <1|2|3|4>" >&2; exit 1 ;;
esac

swift test --package-path "$ROOT" --skip-build --no-parallel "${SELECT[@]}"
