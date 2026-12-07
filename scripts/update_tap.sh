#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="${1:-}"

if [[ "$VERSION" != "--verify" && ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
  echo "Usage: scripts/update_tap.sh <version> | --verify" >&2
  exit 1
fi

if [[ -z "${TAP_GITHUB_TOKEN:-}" ]]; then
  echo "TAP_GITHUB_TOKEN is required." >&2
  exit 1
fi

if [[ "$VERSION" != "--verify" ]]; then
  ARCHIVE="$ROOT_DIR/dist/TSUZURA-$VERSION.zip"
  SHA256=$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)
fi
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# トークンをクローン先の remote URL や git のコマンド引数に残さない。
TAP_AUTH_HEADER="Authorization: Basic $(printf 'x-access-token:%s' "$TAP_GITHUB_TOKEN" | base64)"
export TAP_AUTH_HEADER
TAP_GIT=(git --config-env=http.https://github.com/.extraheader=TAP_AUTH_HEADER)
"${TAP_GIT[@]}" clone https://github.com/tadashi-aikawa/homebrew-tap.git "$WORK_DIR/tap"
cd "$WORK_DIR/tap"

if [[ "$VERSION" == "--verify" ]]; then
  "${TAP_GIT[@]}" push --dry-run origin HEAD
  exit 0
fi

mkdir -p Casks
"$SCRIPT_DIR/render_cask.sh" "$VERSION" "$SHA256" >Casks/tsuzura.rb

git add Casks/tsuzura.rb
if git diff --cached --quiet; then
  echo "homebrew-tap already has tsuzura $VERSION ($SHA256)"
  exit 0
fi

git -c user.name='github-actions[bot]' \
  -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
  commit -m "tsuzura $VERSION"
"${TAP_GIT[@]}" push origin HEAD
echo "Updated homebrew-tap: tsuzura $VERSION ($SHA256)"
