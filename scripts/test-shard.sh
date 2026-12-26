#!/usr/bin/env bash
# テストを4つの組に分け、指定した組だけを直列で実行する。CIは組ごとに別のジョブで実行する。
# all は手元用。ビルドしてから4組を別々のプロセスで同時に実行し、失敗と集計だけを表示する。
# ほかの all が実行中なら、終わるまで待ってから始める。
# 1〜3はファイル名で選び、4は残りすべてを受け持つ。新しいテストファイルは、ここへ書かなくても4で実行される。
# 組の時間が偏ったら、CIのログの所要時間を見てファイルを移す。
set -euo pipefail

# 優先度を下げ、混んでも、人が使っているアプリを先に動かす。ここから起こす swift にも引き継がれる。
renice -n 10 -p $$ >/dev/null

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

# 別のworktreeの all とも重ならないように、マシンで1つのロックを取る。ロックはプロセスが終わると外れる。
# 途中で止められても組が残っている間は次を始めないよう、組のシェルにもロックを引き継ぐ。
# swift には渡さない。残ったプロセスがロックを持ち続けると、以後の all が始まらなくなる。
LOCK="/tmp/tsuzura-test-$UID.lock"

wait_turn() {
  exec 9>>"$LOCK"
  if ! lockf -s -t 0 9; then
    echo "waiting for another test run: $(cat "$LOCK")" >&2
    # 時間を決めずに lockf へ任せると、待つ間ずっとCPUを1コア使う。
    until lockf -s -t 0 9; do sleep 1; done
  fi
  echo "$ROOT" >"$LOCK"
}

# swift build と swift test は、一時フォルダに TemporaryDirectory.* を残す。
# 流すたびに使い捨てのフォルダを作って TMPDIR に渡し、終わったら中身ごと消す。
# FileManager.temporaryDirectory は TMPDIR を見ないので、テストの作るフォルダはここへ移らない。
# SwiftPMは TMPDIR にロックも置くので、4組には同じフォルダを渡す。
# UNIXソケットのパスの上限に当たらないよう、短い /tmp の直下に置く。
WORK_ID=""

make_work() {
  trap clean_up EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  local work
  work="$(mktemp -d /tmp/tsuzura-test-tmp.XXXXXX)"
  WORK_ID="${work#/tmp/tsuzura-test-tmp.}"
}

# 途中で止められたとき、残っているプロセスを止める。残すと、消したフォルダへ書き込もうとする。
# swift test が先に終わるとテストの本体は親を失うので、渡した TMPDIR を持つプロセスを探す。
stop_running() {
  local pids tries signal=TERM
  for ((tries = 0; tries < 100; tries++)); do
    pids="$(jobs -pr; ps -axwwE -o pid=,command= | awk "/ TMPDIR=\/tmp\/tsuzura-test-tmp[.]${WORK_ID:?} / { print \$1 }")"
    if [[ -z "$pids" ]]; then return; fi
    if ((tries == 50)); then signal=KILL; fi
    # shellcheck disable=SC2086
    kill -s "$signal" $pids 2>/dev/null || true
    sleep 0.1
  done
}

clean_up() {
  trap '' HUP INT TERM
  if [[ -z "$WORK_ID" ]]; then return; fi
  stop_running
  rm -rf "/tmp/tsuzura-test-tmp.${WORK_ID:?}"
}

# 途中で止める合図をすぐ受け取れるように、裏で実行して待つ。
run_swift() {
  TMPDIR="/tmp/tsuzura-test-tmp.${WORK_ID:?}" swift "$@" 9>&- &
  wait $!
}

# ビルドは済んでいるので、ほかの組が .build をロックしていても待たない。
run_shard() {
  local select
  case "$1" in
    1) select=(--filter "$(pattern "$FILES_1")") ;;
    2) select=(--filter "$(pattern "$FILES_2")") ;;
    3) select=(--filter "$(pattern "$FILES_3")") ;;
    4) select=(--skip "$(pattern "$FILES_1 $FILES_2 $FILES_3")") ;;
  esac
  run_swift test --package-path "$ROOT" --skip-build --ignore-lock --no-parallel "${select[@]}"
}

run_all() {
  wait_turn
  make_work
  run_swift build --package-path "$ROOT" --build-tests
  local logs shard failed=0 pids=()
  logs="$(mktemp -d)"
  for shard in 1 2 3 4; do
    run_shard "$shard" >"$logs/$shard.log" 2>&1 &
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
  [1-4]) make_work; run_shard "$SHARD" ;;
  all) run_all ;;
  *) echo "usage: $0 <1|2|3|4|all>" >&2; exit 1 ;;
esac
