#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="${1:-}"
APP="$ROOT_DIR/.build/TSUZURA.app"
DIST_DIR="$ROOT_DIR/dist"
ARCHIVE_NAME="TSUZURA-$VERSION.zip"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
  echo "Usage: scripts/build_release.sh <version>" >&2
  exit 1
fi

# CI では専用証明書での署名を必須にする。通常のローカルビルドは ad-hoc 署名でも検証できる。
if [[ "${CI:-}" == "true" ]]; then
  export CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-tsuzura-dev}"
fi
"$SCRIPT_DIR/make-app.sh" release "$VERSION"

if [[ "${CI:-}" == "true" ]]; then
  CODESIGN_INFO="$(codesign -dvv "$APP" 2>&1)"
  if ! grep -Fxq 'Authority=tsuzura-dev' <<<"$CODESIGN_INFO"; then
    echo "Release requires a tsuzura-dev signature." >&2
    exit 1
  fi
fi

mkdir -p "$DIST_DIR"
WORK_DIR="$(mktemp -d "$DIST_DIR/.release.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
ARCHIVE="$WORK_DIR/$ARCHIVE_NAME"

ditto -c -k --keepParent "$APP" "$ARCHIVE"
unzip -tq "$ARCHIVE"
ditto -x -k "$ARCHIVE" "$WORK_DIR"
EXTRACTED_APP="$WORK_DIR/TSUZURA.app"
test -f "$EXTRACTED_APP/Contents/Info.plist"
test -x "$EXTRACTED_APP/Contents/MacOS/TSUZURA"
test -f "$EXTRACTED_APP/Contents/Resources/tsuzura.icns"
test -f "$EXTRACTED_APP/Contents/Resources/Licenses/TSUZURA.txt"
test -f "$EXTRACTED_APP/Contents/Resources/Licenses/TOMLKit.txt"
test -f "$EXTRACTED_APP/Contents/Resources/Licenses/tomlplusplus.txt"
test -s "$EXTRACTED_APP/Contents/Resources/Licenses/markdown-it.txt"
test -s "$EXTRACTED_APP/Contents/Resources/Licenses/shiki.txt"
test -s "$EXTRACTED_APP/Contents/Resources/Licenses/model-view.txt"
test -s "$EXTRACTED_APP/Contents/Resources/Licenses/git-view.txt"
test -s "$EXTRACTED_APP/Contents/Resources/Licenses/git-logo.txt"
for file in markdown-it.min.js markdown-preview.js markdown-preview.css shiki.min.js markdown-mermaid.min.js git-graph.min.js git-graph.css git-diff.min.js git-diff.css \
  model-view.min.js git-logo.svg git-branch.svg \
  git-loading-back.webp git-loading-sparrow.webp git-loading-front.webp; do
  test -s "$EXTRACTED_APP/Contents/Resources/$file"
done
codesign --verify --deep --strict "$EXTRACTED_APP"

mv -f "$ARCHIVE" "$DIST_DIR/$ARCHIVE_NAME"
echo "Built and validated $DIST_DIR/$ARCHIVE_NAME (version $VERSION)"
