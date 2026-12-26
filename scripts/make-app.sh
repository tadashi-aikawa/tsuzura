#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-debug}"
VERSION="${2:-0.0.0-development}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/TSUZURA.app"

case "$CONFIG" in debug|release) ;; *) echo "usage: $0 [debug|release] [version]" >&2; exit 1 ;; esac
if [[ ! "$VERSION" =~ ^[A-Za-z0-9.+-]+$ ]]; then
  echo "version must contain only letters, numbers, dots, + and -" >&2
  exit 1
fi

swift build --package-path "$ROOT" -c "$CONFIG"
BIN_DIR="$(swift build --package-path "$ROOT" -c "$CONFIG" --show-bin-path)"
# 前回の署名やリソースを混ぜないよう、このスクリプトの生成先だけを作り直す。
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Licenses"
cp "$BIN_DIR/Tsuzura" "$APP/Contents/MacOS/TSUZURA"
cp "$ROOT/Resources/tsuzura.icns" "$ROOT/Resources/tsuzura.png" "$APP/Contents/Resources/"
cp "$ROOT/Resources/markdown-it.min.js" "$ROOT/Resources/markdown-preview."{js,css} "$APP/Contents/Resources/"
cp "$ROOT/Resources/shiki.min.js" "$ROOT/Resources/markdown-mermaid.min.js" "$APP/Contents/Resources/"
cp "$ROOT/Resources/model-view.min.js" "$APP/Contents/Resources/"
cp "$ROOT/Resources/git-graph."{min.js,css} "$APP/Contents/Resources/"
cp "$ROOT/Resources/git-diff."{min.js,css} "$APP/Contents/Resources/"
cp "$ROOT/Resources/git-loading-"{back,sparrow,front}.webp "$APP/Contents/Resources/"
cp "$ROOT/Resources/git-"{logo,branch}.svg "$APP/Contents/Resources/"
sed "s/0\.0\.0-development/$VERSION/" "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/Licenses/TSUZURA.txt"
cp "$ROOT/.build/checkouts/TOMLKit/LICENSE" "$APP/Contents/Resources/Licenses/TOMLKit.txt"
cp "$ROOT/Resources/tomlplusplus-LICENSE.txt" "$APP/Contents/Resources/Licenses/tomlplusplus.txt"
cp "$ROOT/Resources/markdown-it-LICENSE.txt" "$APP/Contents/Resources/Licenses/markdown-it.txt"
cp "$ROOT/Resources/shiki-NOTICE.txt" "$APP/Contents/Resources/Licenses/shiki.txt"
cp "$ROOT/Resources/model-view-NOTICE.txt" "$APP/Contents/Resources/Licenses/model-view.txt"
cp "$ROOT/Resources/git-view-NOTICE.txt" "$APP/Contents/Resources/Licenses/git-view.txt"
cp "$ROOT/Resources/git-logo-NOTICE.txt" "$APP/Contents/Resources/Licenses/git-logo.txt"
for file in git-graph.min.js git-graph.css git-diff.min.js git-diff.css markdown-mermaid.min.js Licenses/git-view.txt \
  model-view.min.js Licenses/model-view.txt git-logo.svg git-branch.svg Licenses/git-logo.txt \
  git-loading-back.webp git-loading-sparrow.webp git-loading-front.webp; do
  test -s "$APP/Contents/Resources/$file"
done

# フォルダのアクセス許可を再ビルド後も引き継げるよう、専用の証明書を優先する。
# 自己署名証明書も対象にするため、find-identityを有効な証明書だけに絞らない。
IDENTITY="${CODESIGN_IDENTITY:-tsuzura-dev}"
# 明示した署名 ID はそのまま使い、署名に失敗した場合はビルドを止める。
if [[ -z "${CODESIGN_IDENTITY:-}" ]] && ! security find-identity -p codesigning | grep -F -- "$IDENTITY" >/dev/null; then
  echo "署名用証明書 $IDENTITY が見つからないため、ad-hoc署名を使います。" >&2
  IDENTITY="-"
fi
codesign --force --timestamp=none --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built: $APP"
