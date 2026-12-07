#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-}"
SHA256="${2:-}"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ || ! "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  echo "Usage: scripts/render_cask.sh <version> <sha256>" >&2
  exit 1
fi

cat <<EOF
cask "tsuzura" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/tadashi-aikawa/tsuzura/releases/download/v#{version}/TSUZURA-#{version}.zip"
  name "TSUZURA"
  desc "Vimのキー操作でファイルを扱うmacOS用ファイルエクスプローラー"
  homepage "https://github.com/tadashi-aikawa/tsuzura"

  depends_on macos: :tahoe
  depends_on arch: :arm64

  app "TSUZURA.app"

  # 自己署名の未公証アプリのため、導入後に quarantine を外す。
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/TSUZURA.app"]
  end

  zap trash: "~/Library/Preferences/com.tadashi-aikawa.tsuzura.plist"

  caveats <<~EOS
    TSUZURA は自己署名の未公証アプリです。
    初回起動がブロックされた場合は、システム設定の「プライバシーとセキュリティ」で「このまま開く」を選んでください。
  EOS
end
EOF
