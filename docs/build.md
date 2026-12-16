# ビルドと起動

macOS 26以降とSwift 6.2以降が必要です。

```sh
./scripts/make-app.sh debug
open .build/TSUZURA.app
```

## ライセンス

アプリバンドルの `Contents/Resources/Licenses/` に、[TSUZURA](../LICENSE)、TOMLKit、toml++、markdown-it、Shiki、Gitビューのライセンス文を6ファイルにまとめて同梱します。

- Shikiには文法・テーマ・依存ライブラリを含みます。
- GitビューにはVue、差分ライブラリ、Pele、Octicons、Material Icon Themeと依存ライブラリを含みます。MarkdownプレビューのPeleもここに含みます。
