# ビルドと起動

macOS 26以降とSwift 6.2以降が必要です。

```sh
./scripts/make-app.sh debug
open .build/TSUZURA.app
```

## ライセンス

アプリバンドルの `Contents/Resources/Licenses/` に、[TSUZURA](../LICENSE)、TOMLKit、toml++、markdown-it、Shikiとその文法・テーマ・依存ライブラリ、Gitビューで使うVueとOcticonsのライセンス文を6ファイルにまとめて同梱します。
